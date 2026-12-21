import AppKit

@MainActor
final class SheetKind: ElementHandler, ElementKind {
    static let names = ["ui-sheet"]

    func isPaintOnly(_ attr: String) -> Bool { attr == "label" }

    var ownsSeparateWindow: Bool { true }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        n.sheetWindow === window ? .stack(of: n) : .branch(nil)
    }

    func mount(_ n: Node) {
        guard let host else { return }
        host.mountSheet(n)
    }

    func make(_ n: Node) -> NSView? {
        let stack = Stack()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    func shownNode(_ n: Node) -> Node? {
        return nil
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let stack = n.view as? NSStackView else { return false }
        switch name {
        case "spacing", "padding", "align", "distribution":
            host.configure(stack, n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let stack = n.view as? NSStackView { host.arrange(stack, n) }
    }
}
