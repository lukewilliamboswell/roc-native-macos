import AppKit

@MainActor
final class StatusItemKind: ElementHandler, ElementKind {
    static let names = ["ui-status-item"]

    func mount(_ n: Node) {
        guard let host else { return }
        host.statusItems.mount(n, of: host)
    }

    func shownNode(_ n: Node) -> Node? { nil }

    func isPaintOnly(_ attr: String) -> Bool { true }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        host?.statusItems.set(n, name, value)
        return true
    }

    func unmount(_ n: Node, in window: WindowHost) { host?.statusItems.remove(n) }

    /// A reload has no batch that removes the element.
    func detach(_ n: Node) { host?.statusItems.remove(n) }
}
