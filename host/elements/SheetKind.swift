import AppKit
import HostCore

@MainActor
final class SheetKind: ElementHandler, ElementKind {
    static let names = ["ui-sheet"]

    func isPaintOnly(_ attr: String) -> Bool { attr == "label" }

    var ownsSeparateWindow: Bool { true }

    func layout(_ n: Node, _ item: LayoutItem) {
        if let host { item.content = .stack(host.stackRule(n, vertical: true)) }
    }

    func mount(_ n: Node) {
        guard let host else { return }
        host.mountSheet(n)
    }

    func make(_ n: Node) -> NSView? {
        Stack(.vertical)
    }

    func unmount(_ n: Node, in window: WindowHost) { host?.lostEditSheetLeaves(n) }

    func shownNode(_ n: Node) -> Node? {
        return nil
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let stack = n.view as? Stack else { return false }
        switch name {
        case "spacing", "padding", "align", "distribution":
            host.configure(stack, n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let stack = n.view as? Stack { host.arrange(stack, n) }
    }
}
