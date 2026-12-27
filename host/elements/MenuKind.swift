import AppKit

@MainActor
final class MenuKind: ElementHandler, ElementKind {
    static let names = Array(Menus.elementNames)

    func mount(_ n: Node) {
        guard let host else { return }
        host.menuMirror.mount(n)
        if n.parent?.name == "ui-toolbar-menu" { host.controlWindow(of: n).toolbar.mark(n.parent) }
    }

    func shownNode(_ n: Node) -> Node? {
        return nil
    }

    func isPaintOnly(_ attr: String) -> Bool {
        true
    }

    func write(_ n: Node, _ name: String, _ value: String?, record: Bool) -> Bool {
        guard let host else { return false }
        if name == "checked", record, host.waits(n) { host.settling(n) }
        host.menuMirror.attribute(n, name)
        return true
    }

    func unmount(_ n: Node, in window: WindowHost) {
        guard let host else { return }
        host.menuMirror.forget(n)
    }
}
