import AppKit
import HostCore

@MainActor
final class ListKind: ElementHandler, ElementKind {
    // A `ui-list-question` is a viewless child. The engine replaces it when a
    // paged list answers another question or has a new version, which `RowModel.inserted` sees.
    static let names = ["ui-list", "ui-list-question"]

    func takesFont(_ n: Node) -> Bool { n.name == "ui-list" }

    func applyFont(_ n: Node) {
        if let box = n.view as? ListBox { host?.applyHeadFont(box.table, n) }
    }

    func make(_ n: Node) -> NSView? {
        guard let host, n.name == "ui-list" else { return nil }
        guard let box = host.makeListView() as? ListBox else { return nil }
        // A template can have its cloned rows before it has a view.
        if !n.children.isEmpty { box.rowModel.cleared() }
        return box
    }

    func layout(_ n: Node, _ item: LayoutItem) { host?.layoutViewport(n, item) }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "selection", "sort", "view-order", "gesture-answer", "moves", "drag-out", "background": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let box = n.view as? ListBox else { return false }
        switch name {
        case "columns", "column-order", "remember", "style", "stripes", "section-headers", "grid", "grid-tint", "min-row-height", "tint", "selection-shape":
            host.markChildren(n)
        case "opening-height":
            box.openingHeight = value.map { Double(Host.points($0, name)) } ?? ListBox.usualOpeningHeight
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
        case "filter":
            box.showFilter(value ?? "")
            host.markChildren(n)
        case "view-order":
            // The engine's name for the order of all the rows. The list sends
            // it back with positions.
            box.rowModel.positionsChanged()
            host.markState(n)
        case "gesture-answer":
            if let value { box.answer(value) }
            host.markState(n)
        case "moves":
            box.takesDrags(value != nil)
        case "drag-out":
            box.givesFile(value)
        case "label":
            box.setTableLabel(Host.controlLabel(value))
        case "selection":
            box.configureSelection(value ?? "one")
            host.markState(n)
        case "sort":
            box.applySort(n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let box = n.view as? ListBox else { return }
        box.configure(n)
        box.offersRowsMenu()
        box.rowModel.finish(n)
        box.showAnswer()
    }
}
