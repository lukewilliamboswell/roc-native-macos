import AppKit

@MainActor
final class PopoverAnchorKind: ElementHandler, ElementKind {
    static let names = ["ui-popover-anchor"]

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }
}
