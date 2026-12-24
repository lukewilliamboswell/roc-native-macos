import AppKit

@MainActor
final class ToolbarKind: ElementHandler, ElementKind {
    /// The search field is a text control, which `TextFieldKind` makes.
    static let names = Array(ToolbarDelegate.elementNames).filter { $0 != ToolbarDelegate.searchName }

    func mount(_ n: Node) {
        guard let host else { return }
        host.controlWindow(of: n).toolbar.mount(n)
    }

    func shownNode(_ n: Node) -> Node? {
        return nil
    }

    func isPaintOnly(_ attr: String) -> Bool {
        true
    }

    func write(_ n: Node, _ name: String, _ value: String?, record: Bool) -> Bool {
        guard let host else { return false }
        if record { host.controlWindow(of: n).toolbar.mark(n) }
        return true
    }

    func unmount(_ n: Node, in window: WindowHost) {
        window.toolbar.forget(n)
    }
}
