import AppKit

@MainActor
final class TooltipKind: ElementHandler, ElementKind {
    static let names = ["ui-tooltip"]

    var refreshesWithoutViewOnRealize: Bool { true }

    func refreshOwner(_ n: Node) -> RefreshOwner { .selfAndAncestor }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "text": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard name == "text" else { return false }
        host.refreshTooltip(n)
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        host.refreshTooltip(n)
        if let list = n.parent?.view as? RowContainer {
            list.refreshCell(n)
            host.markListSelection(above: n)
        }
    }

    func detach(_ n: Node) {
        guard let host else { return }
        host.forgetTooltip(n)
    }
}
