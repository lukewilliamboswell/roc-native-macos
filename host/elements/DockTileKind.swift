import AppKit

@MainActor
final class DockTileKind: ElementHandler, ElementKind {
    static let names = ["ui-dock-tile"]

    func mount(_ n: Node) {
        guard let host else { return }
        host.dockTile.mount(n)
    }

    func shownNode(_ n: Node) -> Node? {
        return nil
    }

    func isPaintOnly(_ attr: String) -> Bool {
        true
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard host.dockTile.node === n else { return false }
        host.dockTile.setAttribute(name, value)
        return true
    }

    func unmount(_ n: Node, in window: WindowHost) {
        guard let host else { return }
        host.dockTile.unmount(n)
    }
}
