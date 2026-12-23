import AppKit
import HostCore

@MainActor
final class ListKind: ElementHandler, ElementKind {
    // A `ui-list-question` is a viewless child. The engine replaces it when a
    // paged list answers another question or has a new version, which `RowModel.inserted` sees.
    static let names = ["ui-list", "ui-list-question"]

    func stackPlacement(_ n: Node) -> StackPlacement { .constraints }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        .viewport(of: n)
    }

    func make(_ n: Node) -> NSView? {
        guard let host, n.name == "ui-list" else { return nil }
        guard let box = host.makeListView() as? ListBox else { return nil }
        // A template can have its cloned rows before it has a view.
        if !n.children.isEmpty { box.rowModel.cleared() }
        return box
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "selection", "sort", "view-order", "selected-count", "gesture-answer": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let box = n.view as? ListBox else { return false }
        switch name {
        case "columns", "column-order", "remember", "style", "stripes", "section-headers":
            host.markChildren(n)
        case "opening-height":
            host.setSize(box, "opening-height", value.map { Host.points($0, name) }, priority: .init(box.settled ? 49 : 300))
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
        case "filter":
            box.showFilter(value ?? "")
            host.markChildren(n)
        case "view-order":
            // The engine's name for the order of all the rows. The list sends
            // it back with positions.
            box.rowModel.positionsChanged()
            host.markState(n)
        case "selected-count":
            let text = value ?? ""
            guard UInt32(text) != nil else { fatal("list selected-count \(text) is not a number of rows") }
            host.markState(n)
        case "gesture-answer":
            if let value { box.answer(value) }
            host.markState(n)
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
        box.rowModel.finish(n)
        box.showAnswer()
    }
}
