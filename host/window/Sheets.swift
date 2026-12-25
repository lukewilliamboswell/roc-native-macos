import AppKit
import HostCore

/// Opens the sheets and alerts of a window. One is attached and the others
/// wait in the order in which they came, but a critical alert goes on top.
@MainActor
protocol SheetPresenting: AnyObject {
    func attached(to owner: NSWindow) -> NSWindow?
    func begin(_ sheet: NSWindow, on owner: NSWindow, ended: @escaping () -> Void)
    func begin(_ alert: NSAlert, on owner: NSWindow, ended: @escaping (NSApplication.ModalResponse) -> Void)
    func end(_ sheet: NSWindow, on owner: NSWindow)
}

@MainActor
final class NativeSheets: SheetPresenting {
    func attached(to owner: NSWindow) -> NSWindow? { owner.attachedSheet }

    func begin(_ sheet: NSWindow, on owner: NSWindow, ended: @escaping () -> Void) {
        owner.beginSheet(sheet) { _ in ended() }
    }

    func begin(_ alert: NSAlert, on owner: NSWindow, ended: @escaping (NSApplication.ModalResponse) -> Void) {
        alert.beginSheetModal(for: owner, completionHandler: ended)
    }

    func end(_ sheet: NSWindow, on owner: NSWindow) { owner.endSheet(sheet) }
}

/// Ordinary alerts and form sheets share AppKit's native submission order.
/// A driven run uses this sequence to identify the same input target.
@MainActor
enum SheetSubmissionOrder {
    private static var sequence: UInt64 = 0

    static func next() -> UInt64 {
        sequence += 1
        return sequence
    }
}

/// The mounted sheets of one owner. Submitted sheets can be attached or
/// waiting in AppKit's FIFO. A driven run uses the same submission order.
@MainActor
final class SheetPresentations {
    final class Entry {
        let id: UInt64
        let node: Node
        let content: WindowHost
        fileprivate(set) var submitted = false
        fileprivate(set) var submissionOrder: UInt64 = 0
        fileprivate var label: String?
        var end: (() -> Void)?

        fileprivate init(id: UInt64, node: Node, content: WindowHost) {
            self.id = id
            self.node = node
            self.content = content
        }
    }

    private static var nextID: UInt64 = 0
    private(set) var ordered: [Entry] = []
    var drivenSheet: Entry? { ordered.first { $0.submitted } }

    func mount(_ node: Node, content: WindowHost) -> Entry {
        Self.nextID += 1
        let entry = Entry(id: Self.nextID, node: node, content: content)
        ordered.append(entry)
        return entry
    }

    func entry(id: UInt64) -> Entry? { ordered.first { $0.id == id } }

    func synchronize(where canOpen: (Entry) -> Bool = { _ in true }, submit: (Entry) -> Void) {
        for entry in ordered where !entry.submitted && canOpen(entry) && self.entry(id: entry.id) === entry {
            entry.submitted = true
            entry.submissionOrder = SheetSubmissionOrder.next()
            submit(entry)
        }
    }

    func completed(_ id: UInt64) -> Bool {
        guard let entry = entry(id: id), entry.submitted else { return false }
        entry.submitted = false
        entry.end = nil
        return true
    }

    func unmount(_ entries: [Entry], deferTeardown: (Entry, @escaping () -> Void) -> Bool,
                 discardNodes: () -> Void, retiringWorkIn steps: SpecSteps? = nil) {
        // Retire all affected identities before invoking any native callbacks.
        ordered.removeAll { active in entries.contains { $0 === active } }
        var immediate: [Entry] = []
        for entry in entries.reversed() {
            if deferTeardown(entry, {
                Self.endPresentation(entry)
                entry.content.close(retiringWorkIn: steps)
            }) { continue }
            Self.endPresentation(entry)
            immediate.append(entry)
        }
        discardNodes()
        for entry in immediate { entry.content.close(retiringWorkIn: steps) }
    }

    private static func endPresentation(_ entry: Entry) {
        let end = entry.end
        entry.end = nil
        end?()
    }
}

extension Host {
    func mountSheet(_ node: Node) {
        let owner = controlWindow(of: node)
        guard owner.sheetOwner == nil else { fatal("Ui.sheet cannot contain another Ui.sheet") }
        let content = LayoutCounts.opening {
            let native = HostWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            native.isReleasedWhenClosed = false
            // AppKit then asks the app about a quit, and `WindowLifecycle.quit` decides.
            native.preventsApplicationTerminationWhenModal = false
            native.appearance = owner.window.appearance
            return WindowHost(native, probes: probes)
        }
        content.sheetOwner = owner
        if owner.appearance.fill != nil { content.updateFill() }
        node.sheetWindow = content
        let entry = owner.sheets.mount(node, content: content)
        LayoutCounts.charging(content) { attach(content, root: node) }
        content.sheetID = entry.id
        guard let native = content.window as? HostWindow else { fatal("A sheet has a HostWindow") }
        native.sheetCancel = { [weak self, weak owner, weak native, id = entry.id] in
            guard let self, let owner, let native,
                  owner.window.attachedSheet === native || owner.drivenSheet?.content.window === native else { return }
            cancelSheet(id, on: owner)
        }
    }

    private func attach(_ content: WindowHost, root node: Node) {
        makeView(node)
        guard let stack = node.view as? Stack else { fatal("Ui.sheet requires a content stack") }
        content.attach(self, root: node, stack: stack)
    }

    func cancelSheet(_ id: UInt64, on owner: WindowHost) {
        guard let entry = owner.sheets.entry(id: id), entry.submitted,
              let listener = entry.node.listeners["cancel"], let node = route(entry.node) else { return }
        send(node, listener.handler, [], sheetID: id)
    }

    func unmountSheets(_ entries: [SheetPresentations.Entry], from owner: WindowHost, discardNodes: () -> Void = {}) {
        let field = editingTokenField
        let fieldOwner = field.flatMap { window(for: $0.window) }
        for entry in entries.reversed() {
            fileService?.cancelWork(in: entry.content)
            quickLook?.close(in: entry.content)
            entry.content.retirePopovers()
            entry.content.alerts.retire()
        }
        owner.sheets.unmount(entries, deferTeardown: { entry, teardown in
            if fileService?.panels.holds(entry.content, teardown) == true { return true }
            // Ending the sheet releases its field editor, including an editor
            // in a popover owned by the sheet. AppKit is still using that editor.
            guard let field, entry.content === fieldOwner else { return false }
            return deferTokenDetach(in: field, teardown)
        }, discardNodes: discardNodes, retiringWorkIn: specSteps)
    }
}

extension WindowHost {
    var drivenAlert: AlertPresentations.Presentation? {
        guard let alert = alerts.drivenAlert else { return nil }
        if let sheet = sheets.drivenSheet, !alert.interruptsSheet, sheet.submissionOrder < alert.submissionOrder {
            return nil
        }
        return alert
    }

    var drivenSheet: SheetPresentations.Entry? {
        drivenAlert == nil ? sheets.drivenSheet : nil
    }

    func syncSheets(using host: Host) {
        for entry in sheets.ordered {
            let children = entry.node.children.compactMap(host.shownView)
            guard children.count <= 1 else { fatal("Ui.sheet requires at most one view-bearing child") }
            let label = entry.node.attrs["label"] ?? ""
            if entry.label != label {
                entry.label = label
                entry.content.window.setAccessibilityLabel(label)
            }
        }
        let unseen = isUnseen
        if unseen, !sheets.ordered.isEmpty { waitForTabToAsk() }
        sheets.synchronize(where: { !unseen || $0.content.standsAlone }) { entry in
            beginFocusSheet()
            // A token editor can defer native close past page teardown.
            // Detach already released the old page's focus holds. Never
            // spend a replacement page's hold when that close runs.
            let releaseFocus = { [weak self, weak host] in
                guard let self, let host, self.host === host else { return }
                self.endFocusSheet()
            }
            guard let sheetPresenter else {
                entry.end = releaseFocus
                return
            }
            let native = entry.content.window
            guard !entry.content.standsAlone else {
                entry.end = { [weak native] in
                    native?.orderOut(nil)
                    releaseFocus()
                }
                native.title = entry.label ?? ""
                native.center()
                native.makeKeyAndOrderFront(nil)
                return
            }
            host.comeForward()
            entry.end = { [weak self, weak native] in
                guard let self, let native else { return }
                sheetPresenter.end(native, on: window)
                native.orderOut(nil)
                releaseFocus()
            }
            sheetPresenter.begin(native, on: window) { [weak host, weak self, id = entry.id] in
                guard let host, let self, sheets.completed(id) else { return }
                releaseFocus()
                host.post { [weak host] in host?.sync() }
            }
        }
    }
}
