import AppKit
import HostCore

extension Node {
    var alertMessage: String {
        guard let first = children.first, case .text = first.kind else { return "" }
        return first.text
    }

    var alertButtons: [Node] { children.filter { $0.name == "ui-alert-button" } }
}

/// One window's mounted alerts. AppKit owns the native sheet queue.
/// "Submitted" spans both an attached sheet and sheets queued by AppKit.
@MainActor
final class AlertPresentations {
    enum Phase { case waiting, submitted, answering, answered }

    /// What tells a person which question an alert asks, and what each button
    /// does. The detail is not part of it: a time that runs down there would
    /// make every answer an answer to something else.
    struct Reading: Equatable {
        struct Button: Hashable {
            let title: String, role: String

            @MainActor init(_ button: Node) {
                title = button.textContent
                role = button.attrs["role"] ?? "normal"
            }
        }
        fileprivate(set) var message: String
        let buttons: [Button]

        @MainActor init(_ alert: Node) {
            message = alert.alertMessage
            buttons = alert.alertButtons.map(Button.init)
        }

        static func == (one: Reading, other: Reading) -> Bool {
            one.message == other.message && one.offersTheSame(as: other)
        }

        /// The order of the buttons says nothing about what they do.
        func offersTheSame(as other: Reading) -> Bool {
            buttons.count == other.buttons.count && Set(buttons) == Set(other.buttons)
        }
    }

    final class Presentation {
        let id: UInt64
        let node: Node
        fileprivate(set) var phase: Phase = .waiting
        fileprivate var buttons: [WeakNode] = []
        fileprivate var answer: Int?
        /// What the sheet shows, until a person answers it.
        fileprivate(set) var reading: Reading
        fileprivate var critical = false
        var interruptsSheet: Bool { critical }
        fileprivate(set) var submissionOrder: UInt64 = 0
        var endSheet: (() -> Void)?
        var nativeAlert: NSAlert?
        var keyEquivalents: [String] = []

        @MainActor fileprivate init(id: UInt64, node: Node) {
            self.id = id
            self.node = node
            reading = Reading(node)
        }
    }

    private static var nextID: UInt64 = 0
    private var entries: [ObjectIdentifier: Presentation] = [:]
    var ordered: [Presentation] { entries.values.sorted { $0.id < $1.id } }

    /// AppKit presents a critical alert over the current sheet. The spec
    /// driver needs the same input target without opening a sheet.
    var drivenAlert: Presentation? {
        let submitted = ordered.filter { $0.phase == .submitted }
        return submitted.last { $0.critical } ?? submitted.first
    }

    @discardableResult func mount(_ node: Node) -> Presentation {
        let key = ObjectIdentifier(node)
        precondition(entries[key] == nil)
        Self.nextID += 1
        let entry = Presentation(id: Self.nextID, node: node)
        entries[key] = entry
        return entry
    }

    func synchronize(submit: (Presentation, [Node]) -> Void) {
        for entry in ordered where entry.phase == .answered {
            entries.removeValue(forKey: ObjectIdentifier(entry.node))
            mount(entry.node)
        }
        // AppKit cannot take a button out of a sheet, so it opens again.
        for entry in ordered where entry.phase == .submitted && !Reading(entry.node).offersTheSame(as: entry.reading) {
            unmount(entry.node)
            mount(entry.node)
        }
        for entry in ordered {
            // Opening a sheet can synchronously run another batch. Check the
            // current identity before submitting anything from this snapshot.
            guard entry.phase == .waiting, entries[ObjectIdentifier(entry.node)] === entry else { continue }
            let buttons = entry.node.alertButtons
            entry.buttons = buttons.map(WeakNode.init)
            entry.reading = Reading(entry.node)
            entry.critical = entry.node.attrs["style"] == "critical"
            entry.phase = .submitted
            entry.submissionOrder = SheetSubmissionOrder.next()
            submit(entry, buttons)
        }
    }

    func choose(_ node: Node, id: UInt64, index: Int?) -> Bool {
        guard let entry = entries[ObjectIdentifier(node)], entry.id == id,
              entry.phase == .submitted else { return false }
        entry.endSheet = nil
        entry.nativeAlert = nil
        if let index, entry.buttons.indices.contains(index) {
            entry.answer = index
        }
        entry.phase = .answering
        return true
    }

    /// The page can have changed between the click and its turn. If it asks
    /// something else now, the answer is to another question, and the alert asks
    /// again. If it only replaced the elements, the answer goes to the one
    /// button that reads the same.
    private static func current(_ entry: Presentation, _ index: Int) -> Node? {
        guard Reading(entry.node) == entry.reading else { return nil }
        let wanted = entry.reading.buttons[index]
        if let shown = entry.buttons[index].node, shown.parent === entry.node, Reading.Button(shown) == wanted { return shown }
        let same = entry.node.alertButtons.filter { Reading.Button($0) == wanted }
        return same.count == 1 ? same[0] : nil
    }

    func refreshMessage(_ entry: Presentation) {
        entry.reading.message = entry.node.alertMessage
    }

    /// The button that a person chose, or that the alert no longer has it.
    func answer(_ node: Node, id: UInt64) -> (chosen: Bool, button: Node?) {
        guard let entry = entries[ObjectIdentifier(node)], entry.id == id, entry.phase == .answering,
              let answer = entry.answer else { return (false, nil) }
        return (true, Self.current(entry, answer))
    }

    func choose(_ entry: Presentation, button: Node) -> Bool {
        // A spec names a button that the app has now, and a person sees one
        // that the sheet appeared with.
        guard let index = entry.buttons.firstIndex(where: { $0.node === button })
            ?? entry.reading.buttons.firstIndex(where: { $0.title == button.textContent }) else { return false }
        return choose(entry.node, id: entry.id, index: index)
    }

    /// The answer has had its turn. The alert can ask again.
    func finishAnswer(_ node: Node, id: UInt64) {
        guard let entry = entries[ObjectIdentifier(node)], entry.id == id, entry.phase == .answering else { return }
        entry.phase = .answered
    }

    func unmount(_ node: Node) {
        let entry = entries.removeValue(forKey: ObjectIdentifier(node))
        entry?.endSheet?()
    }

    func retire() {
        // Retire every entry before cancelling callbacks. Remove the tail
        // of AppKit's queue first so teardown does not reveal another sheet.
        let old = ordered
        entries.removeAll()
        for entry in old.reversed() { entry.endSheet?() }
    }
}

@MainActor
extension WindowHost {
    func syncAlerts(using host: Host) {
        for entry in alerts.ordered { Self.validateAlert(entry.node) }
        if !alerts.ordered.isEmpty, isUnseen {
            waitForTabToAsk()
        } else {
            alerts.synchronize { entry, buttons in
                // Driven alerts suspend requests to the owning window for the
                // same interval as native alerts, through the last dismissal.
                if !alertFocusHeld {
                    alertFocusHeld = true
                    beginFocusSheet()
                }
                if let sheetPresenter { showAlert(entry, buttons: buttons, host: host, with: sheetPresenter) }
            }
        }
        // A sheet follows the page while it waits behind another and while it
        // is up.
        for entry in alerts.ordered where entry.phase == .submitted {
            alerts.refreshMessage(entry)
            guard let alert = entry.nativeAlert else { continue }
            let message = entry.node.alertMessage, detail = entry.node.attrs["detail"] ?? ""
            guard alert.messageText != message || alert.informativeText != detail else { continue }
            alert.messageText = message
            alert.informativeText = detail
            alert.layout()
            applyAlertKeys(entry, buttons: alert.buttons)
        }
    }

    func restoreAlertFocus() {
        if alertFocusHeld, alerts.ordered.isEmpty, attachedSheet == nil {
            alertFocusHeld = false
            endFocusSheet()
        }
    }

    static func accessibleAlert(_ node: Node) -> Result<String, AccessibilityProbe.Failure>? {
        let root: Node
        if node.name == "ui-alert" {
            root = node
        } else if node.name == "ui-alert-button", let parent = node.parent {
            root = parent
        } else {
            return nil
        }
        // Ask AppKit about a detached control in driven mode. The real page
        // stays viewless and its window never opens the sheet for a spec.
        let buttons = root.alertButtons
        let alert = nativeAlert(root, buttons: buttons)
        if root === node { return AccessibilityProbe.element(alert.window) }
        guard let index = buttons.firstIndex(where: { $0 === node }) else { return .failure(.ignored) }
        return AccessibilityProbe.element(alert.buttons[index])
    }

    /// Whether AppKit refuses a quit while the alert is up. An alert decides that
    /// from its style and buttons when it is laid out, so it need not open.
    var drivenAlertRefusesQuit: Bool {
        guard let node = drivenAlert?.node else { return false }
        let alert = Self.nativeAlert(node, buttons: node.alertButtons)
        alert.layout()
        return alert.window.preventsApplicationTerminationWhenModal
    }

    private static func validateAlert(_ node: Node) {
        let buttons = node.alertButtons
        guard (1...3).contains(buttons.count) else {
            fatal("ui-alert: expected 1 to 3 button children, got \(buttons.count)")
        }
        var cancels = 0
        for button in buttons {
            switch button.attrs["role"] ?? "normal" {
            case "normal", "destructive": break
            case "cancel": cancels += 1
            case let role: fatal("ui-alert-button: unknown role \(role)")
            }
        }
        guard cancels <= 1 else { fatal("ui-alert: expected at most one cancel button") }
        switch node.attrs["style"] ?? "informational" {
        case "informational", "warning", "critical": break
        case let style: fatal("ui-alert: unknown style \(style)")
        }
    }

    static func nativeAlert(_ node: Node, buttons: [Node]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = node.alertMessage
        alert.informativeText = node.attrs["detail"] ?? ""
        switch node.attrs["style"] {
        case "warning": alert.alertStyle = .warning
        case "critical": alert.alertStyle = .critical
        default: alert.alertStyle = .informational
        }
        for node in buttons {
            alert.addButton(withTitle: node.textContent).hasDestructiveAction = node.attrs["role"] == "destructive"
        }
        return alert
    }

    static func alertKeys(_ buttons: [Node]) -> [String] {
        buttons.enumerated().map { index, node in
            if node.attrs["role"] == "cancel" { return "\u{1b}" }
            return index == 0 ? "\r" : ""
        }
    }

    private func showAlert(_ entry: AlertPresentations.Presentation, buttons: [Node], host: Host, with presenter: any SheetPresenting) {
        let alert = Self.nativeAlert(entry.node, buttons: buttons)
        host.comeForward()
        entry.nativeAlert = alert
        entry.keyEquivalents = Self.alertKeys(buttons)
        entry.endSheet = { [weak self, alert] in
            guard let self else { return }
            presenter.end(alert.window, on: window)
        }
        presenter.begin(alert, on: window) { [weak host, weak self, weak node = entry.node, id = entry.id] response in
            guard let host, let self, let node, !halted, !host.engine.dropped,
                  self.host === host else { return }
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard self.alerts.choose(node, id: id, index: index) else { return }
            // AppKit can complete a sheet during an apply or layout. The
            // answer takes its place in the queue now and runs after that.
            host.commitDrafts()
            host.afterInput(at: node) { [weak host, weak self, weak node] in
                guard let host, let self, let node else { return }
                self.answerAlert(node, id: id, host: host)
                self.closeAlert(node, id: id, host: host)
            }
        }
        applyAlertKeys(entry, buttons: alert.buttons)
    }

    private func applyAlertKeys(_ entry: AlertPresentations.Presentation, buttons: [NSButton]) {
        for (button, equivalent) in zip(buttons, entry.keyEquivalents) where button.keyEquivalent != equivalent {
            button.keyEquivalent = equivalent
        }
    }

    func restoreAlertKeys() {
        guard let sheet = attachedSheet else { return }
        for entry in alerts.ordered {
            if let alert = entry.nativeAlert, alert.window === sheet {
                applyAlertKeys(entry, buttons: alert.buttons)
                return
            }
        }
    }

    /// AppKit can reassign keys as it promotes a queued sheet. Restore
    /// their assignments before routing the next key on that sheet.
    func alertKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let sheet = event.window, sheet === attachedSheet else { return false }
        for entry in alerts.ordered {
            guard let alert = entry.nativeAlert, alert.window === sheet else { continue }
            let buttons = alert.buttons
            applyAlertKeys(entry, buttons: buttons)
            // NSButton has one key equivalent. For a default that is also
            // Cancel, route Return here and leave Escape to AppKit.
            if entry.keyEquivalents.first == "\u{1b}", event.charactersIgnoringModifiers == "\r",
               event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
               let button = buttons.first {
                button.performClick(nil)
                return true
            }
            return false
        }
        return false
    }

    func answerAlert(_ node: Node, id: UInt64, host: Host) {
        let (chosen, button) = alerts.answer(node, id: id)
        if let button {
            host.dispatch("click", at: button)
        } else if chosen {
            host.ignore("click", .questionChanged, in: self)
        }
    }

    func closeAlert(_ node: Node, id: UInt64, host: Host) {
        alerts.finishAnswer(node, id: id)
        // A dismissed sheet whose node survived the answer opens again,
        // including when an unavailable button produced no engine turn.
        if host.canTurn(), !host.lifecycle.leaving {
            syncAlerts(using: host)
            restoreAlertFocus()
        }
    }
}
