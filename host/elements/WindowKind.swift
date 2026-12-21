import AppKit

@MainActor
final class WindowKind: ElementHandler, ElementKind {
    static let names = ["ui-window"]

    func isPaintOnly(_ attr: String) -> Bool { attr == "background" }

    func mount(_ n: Node) {
        guard let host else { return }
        guard n.parent === host.root else { fatal("Ui.window must be the outermost element") }
        host.declaredWindowGeneration += 1
    }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }
}
