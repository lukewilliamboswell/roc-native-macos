import AppKit
import HostCore

/// An app's answer to a command of the Edit menu, or to Paste when files or pictures are
/// on the clipboard. It has no look.
@MainActor
final class EditCommandKind: ElementHandler, ElementKind {
    static let names = ["ui-edit-command", "ui-paste-files"]

    func mount(_ n: Node) {
        if n.name == "ui-paste-files", host?.grants.contains(.files) == false {
            fatal("Ui.paste_files needs Grants.files in the app's grants")
        }
        host?.editCommands.append(n)
    }

    func make(_ n: Node) -> NSView? {
        let view = NSView()
        view.isHidden = true
        return view
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        if name == "command", let value, EditCommand(rawValue: value) == nil || value == EditCommand.paste.rawValue {
            fatal("ui-edit-command: unknown command \(Host.quote(value))")
        }
        if name == "pictures", let value, value != "take" { fatal("ui-paste-files: unknown pictures \(Host.quote(value))") }
        return true
    }

    func isPaintOnly(_ attr: String) -> Bool { true }

    func unmount(_ n: Node, in window: WindowHost) {
        guard let host, let place = host.editCommands.lastIndex(where: { $0 === n }) else { return }
        host.editCommands.remove(at: place)
    }
}

/// The commands of the Edit menu that an app can answer.
enum EditCommand: String {
    case undo, redo, cut, copy, paste, delete

    init?(_ action: Selector?) {
        switch action {
        case #selector(EditAnswers.undo(_:)): self = .undo
        case #selector(EditAnswers.redo(_:)): self = .redo
        case #selector(EditAnswers.cut(_:)): self = .cut
        case #selector(EditAnswers.copy(_:)): self = .copy
        case #selector(EditAnswers.paste(_:)): self = .paste
        case #selector(EditAnswers.delete(_:)): self = .delete
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .undo: "Undo"
        case .redo: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .delete: "Delete"
        }
    }

    /// Whether an answer inside a pane is for that pane only. What a person takes
    /// back belongs to the whole window, and what they selected to one pane.
    var staysInPane: Bool {
        switch self {
        case .undo, .redo: false
        case .cut, .copy, .paste, .delete: true
        }
    }

    /// Whether a text keeps the command. It always keeps Cut, Copy and Delete, so
    /// that no row leaves or is copied because the text had no selection. `EditAnswers.taken` has the
    /// exceptions for a paste.
    @MainActor
    func belongs(to text: NSTextView) -> Bool {
        if text.hasMarkedText() { return true }
        switch self {
        case .cut, .copy, .delete: return true
        case .paste: return text.isEditable
        case .undo: return text.isEditable && text.undoManager?.canUndo == true
        case .redo: return text.isEditable && text.undoManager?.canRedo == true
        }
    }
}

/// The target of the Edit commands that the app answers in one window. AppKit's
/// own window would answer Undo for the texts in it.
@MainActor
final class EditAnswers: NSObject, NSMenuItemValidation {
    private weak var owner: WindowHost?

    init(owner: WindowHost) { self.owner = owner }

    /// What answers the item for what has the focus in `key`, a window of the
    /// app or a popover on one.
    static func find(for item: NSMenuItem, in key: NSWindow?, main: NSWindow?) -> EditAnswers? {
        guard item.target == nil, let command = EditCommand(item.action), let key else { return nil }
        let host = ((key as? HostWindow)?.windowHost ?? (main as? HostWindow)?.windowHost)?.host
        // The colour panel changes the page, so Undo there is the page's.
        // With a sheet in front, it is the sheet that has the colour well.
        let behindPanel = key is NSColorPanel && !command.staysInPane
        let owner = host?.window(for: key) ?? (behindPanel ? host?.window(for: main?.attachedSheet ?? main) : nil)
        if let owner, owner.editAnswers.waits(command, in: key) { return owner.editAnswers }
        guard let owner, !owner.editAnswers.isKept(command, in: key),
              owner.editAnswers.node(for: command, in: key) != nil else {
            // Not every view that takes the command next gives the item its title.
            if item.title != command.title { item.title = command.title }
            return nil
        }
        return owner.editAnswers
    }

    /// Whether the text with the focus keeps the command.
    private func isKept(_ command: EditCommand, in key: NSWindow) -> Bool {
        guard let text = key.firstResponder as? NSTextView, command.belongs(to: text) else { return false }
        return command != .paste || text.hasMarkedText() || available(.paste, in: key) == nil
    }

    /// The Delete key deletes rows, or acts on the window when nothing has the
    /// focus. On another control it does nothing, so nobody deletes by accident.
    func hearDelete(in window: NSWindow) -> Bool {
        guard takesDelete(in: window), available(.delete, in: window) != nil else { return false }
        run(.delete, in: window)
        return true
    }

    private func takesDelete(in window: NSWindow) -> Bool {
        !hasFocus(in: window) || focusedNode(in: window)?.view is RowContainer
    }

    private func hasFocus(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        return responder !== window && responder !== window.contentView
    }

    /// The element that has the focus, or that holds the view with the focus.
    private func focusedNode(in window: NSWindow) -> Node? {
        guard hasFocus(in: window) else { return nil }
        var view = window.firstResponder as? NSView
        while let current = view {
            if let node = owner?.host?.byView[ObjectIdentifier(current)] { return node }
            view = current.superview
        }
        return nil
    }

    /// The window that has the keys, if it is the owner's or a popover on that.
    private var keyWindow: NSWindow? {
        guard let owner else { return nil }
        return NSApp.keyWindow.flatMap { owner.host?.window(for: $0) === owner ? $0 : nil } ?? owner.window
    }

    /// The popover whose content an element is in. A popover's anchor is on the page.
    private static func popover(around node: Node) -> Node? {
        var inner = node, place = node.parent
        while let current = place {
            if current.name == "ui-popover", inner.name != "ui-popover-anchor" { return current }
            (inner, place) = (current, current.parent)
        }
        return nil
    }

    /// The pane or the side of a split around an element, on the page or in the
    /// popover that the element is in.
    private static func pane(around node: Node) -> Node? {
        var inner = node, place = node.parent
        while let current = place {
            if current.name == "ui-popover", inner.name != "ui-popover-anchor" { return nil }
            if current.name == "ui-pane" { return current }
            if current.name == "ui-split" { return inner }
            (inner, place) = (current, current.parent)
        }
        return nil
    }

    private static func answers(_ node: Node, _ command: EditCommand) -> Bool {
        command == .paste ? node.name == "ui-paste-files" : node.attrs["command"] == command.rawValue
    }

    /// Of several answers in one place, the one that was mounted last counts. The pane
    /// with the focus comes first, then what is outside all panes. Without a focus the answer
    /// of a pane counts only if no other pane has one, because nobody said which is meant.
    private func node(for command: EditCommand, in window: NSWindow?) -> Node? {
        guard let owner, let host = owner.host else { return nil }
        var mounted = host.editCommands.filter { Self.answers($0, command) && host.window(of: $0) === owner }
        guard command.staysInPane, let window else { return mounted.last }
        // The page behind a popover is not what the person looks at, nor the other way round.
        let popover = owner.popovers.first { $0.nativeWindow === window }?.node
        mounted = mounted.filter { Self.popover(around: $0) === popover }
        var focus = focusedNode(in: window)
        while let pane = focus.flatMap(Self.pane) {
            if let answer = mounted.last(where: { Self.pane(around: $0) === pane }) { return answer }
            // A side of a split is around itself, so go on from the split.
            focus = pane.parent?.name == "ui-split" ? pane.parent : pane
        }
        if let answer = mounted.last(where: { Self.pane(around: $0) == nil }) { return answer }
        guard !hasFocus(in: window), let last = mounted.last, let pane = Self.pane(around: last) else { return nil }
        return mounted.allSatisfy { Self.pane(around: $0) === pane } ? last : nil
    }

    /// Whether the command is for the texts, and their next step is in a disabled one.
    private func waits(_ command: EditCommand, in window: NSWindow?) -> Bool {
        guard let window, let history = window.firstResponder?.undoManager, TextStep.waits(command, in: history) else { return false }
        return (window.firstResponder as? NSTextView).map(command.belongs(to:)) == true || node(for: command, in: window) == nil
    }

    private func isHeldBack(_ command: EditCommand, in window: NSWindow?) -> Bool {
        waits(command, in: window) || owner.map { $0.hasAttachedSheet || $0.alertFocusHeld } ?? true
    }

    private func available(_ command: EditCommand, in window: NSWindow?) -> Node? {
        guard let owner, !isHeldBack(command, in: window), let node = node(for: command, in: window),
              node.attrs["enabled"] != "false" else { return nil }
        // Asked last, because an app that takes no files need not know what was copied.
        guard command == .paste else { return node }
        return owner.host.flatMap { taken(by: node, from: $0.clipboard, in: window) } == nil ? nil : node
    }

    private enum Taken { case files, pictures }

    /// What the app gets of a paste, or nil when it gets nothing. This is the one place with the order:
    /// files, then plain text for the text with the focus, then pictures. A plain text would only get the names of
    /// the files. Spreadsheets put a picture beside the text, and a text can't take one.
    private func taken(by node: Node, from clipboard: Clipboard, in window: NSWindow?, files: Bool = true) -> Taken? {
        if clipboard.hasFiles, files { return .files }
        guard node.attrs["pictures"] == "take" else { return nil }
        let keepsText = (window?.firstResponder as? NSTextView).map(EditCommand.paste.belongs(to:)) == true
        return !(keepsText && clipboard.board.hasText) && clipboard.board.hasPictures ? .pictures : nil
    }

    private func run(_ command: EditCommand, in window: NSWindow? = nil) {
        guard let owner, let host = owner.host else { return }
        if command == .paste { return paste(in: window ?? keyWindow, of: owner, host) }
        guard let node = available(command, in: window ?? keyWindow) else { return host.ignore("menu command", .unavailable, in: owner) }
        guard let id = node.id, let listener = node.listeners["select"] else { return host.ignore("menu command", .unavailable, in: owner) }
        host.send(id, listener.handler, [], sheetID: owner.sheetID)
    }

    /// Another app can copy something after the menu asked who takes the paste. So this looks again, and
    /// what is there now goes to whoever takes that.
    private func paste(in window: NSWindow?, of owner: WindowHost, _ host: Host) {
        guard !isHeldBack(.paste, in: window) else { return host.ignore("menu command", .unavailable, in: owner) }
        let board = host.clipboard.board
        if let node = node(for: .paste, in: window), taken(by: node, from: host.clipboard, in: window, files: board.hasFileAddress) != nil {
            return host.deliverFiles(from: board, type: "paste", at: node, host.clipboard.pastedAccess().give)
        }
        // The app gets nothing, so the text gets what it takes of this.
        if let text = window?.firstResponder as? NSTextView, EditCommand.paste.belongs(to: text) { return text.paste(nil) }
        host.ignore("menu command", .unavailable, in: owner)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let command = EditCommand(item.action) else { return false }
        let title = waits(command, in: keyWindow) ? command.title : node(for: command, in: keyWindow)?.attrs["title"] ?? command.title
        if item.title != title { item.title = title }
        return available(command, in: keyWindow) != nil
    }

    @objc func undo(_ sender: Any?) { run(.undo) }
    @objc func redo(_ sender: Any?) { run(.redo) }
    @objc func cut(_ sender: Any?) { run(.cut) }
    // NSObject has a `copy()` of its own, which this doesn't replace.
    @objc func copy(_ sender: Any?) { run(.copy) }
    @objc func paste(_ sender: Any?) { run(.paste) }
    @objc func delete(_ sender: Any?) { run(.delete) }
}
