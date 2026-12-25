import AppKit
import HostCore

@MainActor
final class OutlineKind: ElementHandler, ElementKind {
    static let names = ["ui-outline"]

    func takesFont(_ n: Node) -> Bool { n.name == "ui-outline" }

    func applyFont(_ n: Node) {
        if let box = n.view as? OutlineBox { host?.applyHeadFont(box.table, n) }
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let box = OutlineBox(host: host)
        // A template can have its cloned rows before it has a view.
        if !n.children.isEmpty { box.rowModel.cleared() }
        host.markChildren(n)
        return box
    }

    func layout(_ n: Node, _ item: LayoutItem) { host?.layoutViewport(n, item) }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "background": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let box = n.view as? OutlineBox else { return false }
        switch name {
        case "columns", "style", "stripes", "grid", "grid-tint", "min-row-height", "tint", "selection-shape":
            host.markChildren(n)
        case "opening-height":
            box.openingHeight = value.map { Double(Host.points($0, name)) } ?? OutlineBox.usualOpeningHeight
        case "border":
            box.showBorder(value)
        case "background":
            box.showBackground(value)
        case "label":
            let label = value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            box.table.setAccessibilityLabel(label)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) { (n.view as? OutlineBox)?.letGo() }

    func refresh(_ n: Node) {
        guard let box = n.view as? OutlineBox else { return }
        box.configure(n)
        box.rowModel.finish(n)
    }
}
