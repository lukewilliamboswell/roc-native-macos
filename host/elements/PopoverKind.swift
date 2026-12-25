import AppKit
import HostCore

@MainActor
final class PopoverKind: ElementHandler, ElementKind {
    static let names = ["ui-popover"]

    func isPaintOnly(_ attr: String) -> Bool { attr == "label" || attr == "presentation" || attr == "background" }

    var refreshesWithoutViewOnRealize: Bool { true }

    func refreshOwner(_ n: Node) -> RefreshOwner { .selfAndAncestor }

    func recycle(_ n: Node, in window: WindowHost) {
        window.forgetPopover(n)
    }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.popoverAnchor.flatMap(host.shownNode)
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        switch name {
        case "background": host.markChildren(n)
        case "presentation":
            switch value ?? "dismissed" {
            case "dismissed": break
            case "presented": host.markChildren(n)
            case let word: fatal("ui-popover: unknown presentation \(word)")
            }
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if n.parent != nil { host.controlWindow(of: n).mountPopover(n) }
        if let list = n.parent?.view as? RowContainer {
            list.refreshCell(n)
            host.markListSelection(above: n)
        }
    }

    func unmount(_ n: Node, in window: WindowHost) {
        window.forgetPopover(n)
    }
}
