import AppKit
import HostCore

@MainActor
final class FlowKind: ElementHandler, ElementKind {
    static let names = ["ui-wrap", "ui-grid"]

    func make(_ n: Node) -> NSView? {
        n.name == "ui-wrap" ? Flow(.wrap(.leading)) : Flow(.autoFill(220))
    }

    func layout(_ n: Node, _ item: LayoutItem) {
        if let flow = n.view as? Flow { host?.configure(flow, n) }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let flow = n.view as? Flow else { return false }
        switch name {
        case "spacing-x", "spacing-y", "padding",
             "align" where n.name == "ui-wrap",
             "line-align" where n.name == "ui-wrap",
             "columns" where n.name == "ui-grid":
            host.configure(flow, n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let flow = n.view as? Flow { host.arrange(flow, n) }
    }
}
