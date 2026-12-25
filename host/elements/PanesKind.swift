import AppKit
import HostCore

/// A window's panes have no place in its page: the window's own split view
/// controller shows them. Each pane passes its one child on to it.
@MainActor
final class PanesKind: ElementHandler, ElementKind {
    static let names = ["ui-panes", "ui-pane"]

    func mount(_ n: Node) {
        guard let host, n.name == "ui-panes" else { return }
        var owner = n.parent
        while let font = owner, font.name == "ui-font" { owner = font.parent }
        guard owner === host.root || owner?.name == "ui-window" else {
            fatal("Ui.panes must be the app's whole view or the one child of Ui.window")
        }
    }

    func make(_ n: Node) -> NSView? {
        host?.markChildren(n)
        return nil
    }

    func isPaintOnly(_ attr: String) -> Bool { attr == "background" }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard name == "background", let host else { return false }
        host.controlWindow(of: n).panes?.paint(n)
        return true
    }

    func shownNode(_ n: Node) -> Node? { nil }

    func refreshOwner(_ n: Node) -> RefreshOwner { .selfOnly }

    func refresh(_ n: Node) {
        guard let host, n.name == "ui-pane", n.parent != nil else { return }
        let children = n.children.compactMap(host.layoutChild)
        guard children.count == 1 else {
            fatal("Ui.panes: the \(n.attrs["role"] ?? "content") must hold one element, and has \(children.count). Put a conditional inside a Ui.box")
        }
        let window = host.controlWindow(of: n)
        window.work.arrange += 1
        window.panes?.hold(children[0].view, children[0].item, in: n)
    }
}
