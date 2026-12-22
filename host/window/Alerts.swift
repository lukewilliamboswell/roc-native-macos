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

    final class Presentation {
        let id: UInt64
        let node: Node
        fileprivate(set) var phase: Phase = .waiting
        fileprivate var buttons: [Node] = []
        fileprivate var answer: Node?
        fileprivate var critical = false
        var interruptsSheet: Bool { critical }
        fileprivate(set) var submissionOrder: UInt64 = 0
        var endSheet: (() -> Void)?
        var nativeAlert: NSAlert?
        var hasAppeared = false
        var keyEquivalents: [String] = []

        fileprivate init(id: UInt64, node: Node) {
            self.id = id
            self.node = node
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
        for entry in ordered {
            // Opening a sheet can synchronously run another batch. Check the
            // current identity before submitting anything from this snapshot.
            guard entry.phase == .waiting, entries[ObjectIdentifier(entry.node)] === entry else { continue }
            let buttons = entry.node.alertButtons
            entry.buttons = buttons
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
            entry.answer = entry.buttons[index]
        }
        entry.phase = .answering
        return true
    }

    func choose(_ entry: Presentation, button: Node) -> Bool {
        guard let index = entry.buttons.firstIndex(where: { $0 === button }) else { return false }
        return choose(entry.node, id: entry.id, index: index)
    }

    func dispatchAnswer(_ node: Node, id: UInt64) -> Node? {
        guard let entry = entries[ObjectIdentifier(node)], entry.id == id,
              entry.phase == .answering else { return nil }
        entry.phase = .answered
        let answer = entry.answer
        entry.answer = nil
        guard answer?.parent === node else { return nil }
        return answer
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
        #if HOST_TEST
        let native = Settings.current.alerts || didShowNativeAlert != nil
        #else
        let native = Settings.current.alerts
        #endif
        alerts.synchronize { entry, buttons in
            // Driven alerts suspend requests to the owning window for the
            // same interval as native alerts, through the last dismissal.
            if !alertFocusHeld {
                alertFocusHeld = true
                beginFocusSheet()
            }
            if native { showAlert(entry, buttons: buttons, host: host) }
        }
        for entry in alerts.ordered {
            guard let alert = entry.nativeAlert, !entry.hasAppeared else { continue }
            if alert.window === window.attachedSheet || alert.window.isVisible {
                entry.hasAppeared = true
            } else {
                // AppKit already owns the queued sheet. Its content can
                // still change until AppKit first shows it.
                let message = entry.node.alertMessage
                let detail = entry.node.attrs["detail"] ?? ""
                guard alert.messageText != message || alert.informativeText != detail else { continue }
                alert.messageText = message
                alert.informativeText = detail
                alert.layout()
                applyAlertKeys(entry, buttons: alert.buttons)
            }
        }
    }

    func restoreAlertFocus() {
        if alertFocusHeld, alerts.ordered.isEmpty, window.attachedSheet == nil {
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

    private static func nativeAlert(_ node: Node, buttons: [Node]) -> NSAlert {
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

    private func showAlert(_ entry: AlertPresentations.Presentation, buttons: [Node], host: Host) {
        let alert = Self.nativeAlert(entry.node, buttons: buttons)
        entry.nativeAlert = alert
        entry.keyEquivalents = buttons.enumerated().map { index, node in
            if node.attrs["role"] == "cancel" { return "\u{1b}" }
            return index == 0 ? "\r" : ""
        }
        entry.endSheet = { [weak self, alert] in self?.window.endSheet(alert.window) }
        alert.beginSheetModal(for: window) { [weak host, weak self, weak node = entry.node, id = entry.id] response in
            guard let host, let self, let node, !halted, !host.engine.dropped,
                  self.host === host else { return }
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard self.alerts.choose(node, id: id, index: index) else { return }
            // AppKit can complete a sheet during an apply or layout. Keep
            // the chosen identity until that turn is over, then check it again.
            host.post { [weak host, weak self, weak node] in
                guard let host, let self, let node else { return }
                self.dispatchAlert(node, id: id, host: host)
            }
        }
        if alert.window === window.attachedSheet || alert.window.isVisible { entry.hasAppeared = true }
        applyAlertKeys(entry, buttons: alert.buttons)
        #if HOST_TEST
        didShowNativeAlert?(alert)
        #endif
    }

    private func applyAlertKeys(_ entry: AlertPresentations.Presentation, buttons: [NSButton]) {
        for (button, equivalent) in zip(buttons, entry.keyEquivalents) where button.keyEquivalent != equivalent {
            button.keyEquivalent = equivalent
        }
    }

    func restoreAlertKeys() {
        guard let sheet = window.attachedSheet else { return }
        for entry in alerts.ordered {
            if let alert = entry.nativeAlert, alert.window === sheet {
                entry.hasAppeared = true
                applyAlertKeys(entry, buttons: alert.buttons)
                return
            }
        }
    }

    /// AppKit can reassign keys as it promotes a queued sheet. Restore
    /// their assignments before routing the next key on that sheet.
    func alertKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let sheet = event.window, sheet === window.attachedSheet else { return false }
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

    func dispatchAlert(_ node: Node, id: UInt64, host: Host) {
        if let button = alerts.dispatchAnswer(node, id: id) { host.dispatch("click", at: button) }
        // A dismissed sheet whose node survived the answer opens again,
        // including when an unavailable button produced no engine turn.
        if host.canTurn() {
            syncAlerts(using: host)
            restoreAlertFocus()
        }
    }
}
