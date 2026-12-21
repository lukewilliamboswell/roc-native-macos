import AppKit

@MainActor
final class OutlineKind: ElementHandler, ElementKind {
    static let names = ["ui-outline"]

    func stackPlacement(_ n: Node) -> StackPlacement { .constraints }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        .viewport(of: n)
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let box = OutlineBox(host: host)
        // A template can have its cloned rows before it has a view.
        if !n.children.isEmpty { box.rowModel.cleared() }
        host.markChildren(n)
        return box
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let box = n.view as? OutlineBox else { return false }
        switch name {
        case "columns", "style":
            host.markChildren(n)
        case "opening-height":
            host.setSize(box, "opening-height", value.map { Host.points($0, name) }, priority: .init(box.settled ? 49 : 300))
        case "label":
            let label = value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            box.table.setAccessibilityLabel(label)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let box = n.view as? OutlineBox else { return }
        box.configure(n)
        box.rowModel.finish(n)
    }
}
