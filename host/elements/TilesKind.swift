import AppKit
import HostCore

@MainActor
final class TilesKind: ElementHandler, ElementKind {
    static let names = ["ui-tiles"]

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let box = TilesBox(host: host)
        // A template can have its cloned rows before it has a view.
        if !n.children.isEmpty { box.rowModel.cleared() }
        host.markChildren(n)
        return box
    }

    func layout(_ n: Node, _ item: LayoutItem) { host?.layoutViewport(n, item) }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "background", "tint", "selection-shape": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let box = n.view as? TilesBox else { return false }
        switch name {
        case "opening-height":
            box.openingHeight = value.map { Double(Host.points($0, name)) } ?? TilesBox.usualOpeningHeight
        case "window-start":
            // A windowed list (`Ui.table_list`) and where its window starts.
            let text = value ?? ""
            guard let at = UInt32(text) else { fatal("list window-start \(text) is not a row number") }
            box.rowModel.windowStart(Int(at), owner: n)
            host.markChildren(n)
        case "view-rows":
            // How many rows the windowed list's view keeps.
            let text = value ?? ""
            guard let count = UInt32(text) else { fatal("list view-rows \(text) is not a row count") }
            box.rowModel.viewRows(Int(count))
            host.markChildren(n)
        case "border":
            box.showBorder(value)
        case "background":
            box.showBackground(value)
        case "tint":
            box.tint = Host.tint(value)
        case "selection-shape":
            box.shape = SelectionShape(word: value)
        case "label":
            box.setLabel(value)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let box = n.view as? TilesBox else { return }
        box.configure(n)
        box.rowModel.finish(n)
    }
}
