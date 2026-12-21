import AppKit

@MainActor
final class HoverKind: ElementHandler, ElementKind {
    static let names = ["ui-hover"]

    func refreshOwner(_ n: Node) -> RefreshOwner {
        n.parent?.view is RowContainer ? .selfAndAncestor : .ancestor
    }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let list = n.parent?.view as? RowContainer {
            list.refreshCell(n)
            host.markListSelection(above: n)
        }
    }
}
