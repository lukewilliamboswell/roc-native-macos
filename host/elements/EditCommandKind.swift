import AppKit
import HostCore

/// An app's answer to a command of the Edit menu. It has no look.
@MainActor
final class EditCommandKind: ElementHandler, ElementKind {
    static let names = ["ui-edit-command"]

    func mount(_ n: Node) { host?.editCommands.append(n) }

    func make(_ n: Node) -> NSView? {
        let view = NSView()
        view.isHidden = true
        return view
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        if name == "command", let value, EditCommand(rawValue: value) == nil {
            fatal("ui-edit-command: unknown command \(Host.quote(value))")
        }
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
    case undo, redo, delete

    init?(_ action: Selector?) {
        switch action {
        case #selector(EditAnswers.undo(_:)): self = .undo
        case #selector(EditAnswers.redo(_:)): self = .redo
        case #selector(EditAnswers.delete(_:)): self = .delete
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .undo: "Undo"
        case .redo: "Redo"
        case .delete: "Delete"
        }
    }

    /// Whether a text keeps the command. It always keeps Delete, so that no row
    /// leaves because the text had no selection.
    @MainActor
    func belongs(to text: NSTextView) -> Bool {
        if self == .delete || text.hasMarkedText() { return true }
        guard text.isEditable, let history = text.undoManager else { return false }
        return self == .undo ? history.canUndo : history.canRedo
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
        guard let owner = host?.window(for: key),
              (key.firstResponder as? NSTextView).map(command.belongs(to:)) != true,
              owner.editAnswers.node(for: command) != nil else {
            // Not every view that takes the command next gives the item its title.
            if item.title != command.title { item.title = command.title }
            return nil
        }
        return owner.editAnswers
    }

    /// The Delete key deletes rows, or acts on the window when nothing has the
    /// focus. On another control it does nothing, so nobody deletes by accident.
    func hearDelete(in window: NSWindow) -> Bool {
        guard takesDelete(window.firstResponder, in: window), available(.delete) != nil else { return false }
        run(.delete)
        return true
    }

    private func takesDelete(_ responder: NSResponder?, in window: NSWindow) -> Bool {
        guard let responder, responder !== window, responder !== window.contentView else { return true }
        var view = responder as? NSView
        while let current = view {
            if let node = owner?.host?.byView[ObjectIdentifier(current)] { return node.view is RowContainer }
            view = current.superview
        }
        return false
    }

    /// The answer that was mounted last is the one that counts.
    private func node(for command: EditCommand) -> Node? {
        guard let owner, let host = owner.host else { return nil }
        return host.editCommands.last { $0.attrs["command"] == command.rawValue && host.window(of: $0) === owner }
    }

    private func available(_ command: EditCommand) -> Node? {
        guard let owner, !owner.hasAttachedSheet, !owner.alertFocusHeld, let node = node(for: command),
              node.attrs["enabled"] != "false" else { return nil }
        return node
    }

    private func run(_ command: EditCommand) {
        guard let owner, let host = owner.host else { return }
        guard let node = available(command), let id = node.id, let listener = node.listeners["select"] else {
            return host.ignore("menu command", .unavailable, in: owner)
        }
        host.send(id, listener.handler, [], sheetID: owner.sheetID)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let command = EditCommand(item.action) else { return false }
        let title = node(for: command)?.attrs["title"] ?? command.title
        if item.title != title { item.title = title }
        return available(command) != nil
    }

    @objc func undo(_ sender: Any?) { run(.undo) }
    @objc func redo(_ sender: Any?) { run(.redo) }
    @objc func delete(_ sender: Any?) { run(.delete) }
}
