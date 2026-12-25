import AppKit
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum ColumnWidthsTests {
    private static let kinds = ["ui-list", "ui-outline"]

    static let cases: [Case] = [
        Case("ColumnWidthsTests.sharesRoomWithinLimits") {
            typealias Limits = (least: CGFloat, most: CGFloat)
            let any = CGFloat.greatestFiniteMagnitude
            let rows: [(CGFloat, [Limits], [CGFloat])] = [
                (300, [(40, any)], [300]),
                (301, [(40, any), (40, any)], [150, 151]),
                (100, [(40, any), (40, any), (40, any)], [40, 40, 40]),
                (-20, [(40, any)], [40]),
                (300, [(200, any), (40, any), (40, any)], [200, 50, 50]),
                (300, [(40, 60), (40, any), (40, any)], [60, 120, 120]),
                (300, [(180, any), (40, 60), (40, any)], [180, 60, 60]),
                (300, [(40, 50), (40, 50)], [50, 50]),
            ]
            for (room, limits, want) in rows {
                let got = ColumnWidths.shares(of: room, among: limits)
                try check(got == want, "\(room) points among \(limits) gave \(got) and not \(want).")
            }
            let thirds = ColumnWidths.shares(of: 1000, among: Array(repeating: (40, any), count: 7))
            try check(thirds.reduce(0, +) == 1000 && thirds.allSatisfy { $0 == 142 || $0 == 143 }, "Seven columns got \(thirds).")
        },
        Case("ColumnWidthsTests.fillsInEveryStyle") {
            for kind in kinds {
                for style in ["automatic", "inset", "full-width", "plain", "source-list"] { try fills(kind, style) }
            }
        },
        Case("ColumnWidthsTests.cellsMoveWithTheirColumns") { for kind in kinds { try cellsMoveWithTheirColumns(kind) } },
        Case("ColumnWidthsTests.draggedColumnKeepsItsWidth") { for kind in kinds { try draggedColumnKeepsItsWidth(kind) } },
        Case("ColumnWidthsTests.onlyChosenWidthsAreKept") { try onlyChosenWidthsAreKept() },
        Case("ColumnWidthsTests.aResizeAsksForNoRowOutOfSight") { for kind in kinds { try aResizeAsksForNoRowOutOfSight(kind) } },
    ]

    /// The columns `a` and `c` fill and `b` is 80 points wide.
    private static func mount(_ host: Host, _ kind: String, style: String = "inset", rows: UInt32 = 3, id: UInt32 = 10, name: String? = nil) {
        let columns = "many\na\tfill\t60\tunbounded\tleading\tresizable\tunsortable\tA\n"
            + "b\t80\t40\tunbounded\ttrailing\tresizable\tunsortable\tB\n"
            + "c\tfill\t100\tunbounded\tleading\tresizable\tunsortable\tC"
        var batch: [UInt8] = [0] + AlertTests.elem(kind, id, in: 0)
        for (attr, word) in [("columns", columns), ("style", style), ("height", "fixed:200"), ("width", "fixed:500")] {
            batch += AlertTests.attr(attr, word, at: id)
        }
        if let name { batch += AlertTests.attr("remember", "remember:\(name)", at: id) + AlertTests.attr("column-order", "reorderable", at: id) }
        for index in 0..<rows {
            let row = id * 100 + index * 10
            batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: id)
            if kind != "ui-list" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
            for cell in 1...3 as ClosedRange<UInt32> {
                batch += AlertTests.elem("ui-text", row + cell, in: row)
                batch += AlertTests.text("The oaks beside the old mill", row + cell + 5, in: row + cell)
            }
        }
        host.apply(batch)
    }

    private static func table(_ host: Host, _ id: UInt32 = 10) throws -> NSTableView {
        let view = host.node(id).view
        let table = try require((view as? ListBox)?.table ?? (view as? OutlineBox)?.table, "Missing the table.")
        table.window?.contentView?.layoutSubtreeIfNeeded()
        return table
    }

    private static func widths(_ table: NSTableView) -> [CGFloat] { table.tableColumns.map(\.width) }

    private static func setWidth(_ host: Host, _ points: Int) throws {
        host.apply([0] + AlertTests.attr("width", "fixed:\(points)", at: 10))
        _ = try table(host)
    }

    private static func fills(_ kind: String, _ style: String) throws {
        try AlertTests.withHost { host in
            mount(host, kind, style: style)
            let table = try table(host), area = try require(table.enclosingScrollView, "Missing the scroll area.")
            area.scrollerStyle = .legacy
            for width in [500, 421, 640] {
                try setWidth(host, width)
                let shown = widths(table), clip = area.contentView.bounds.width
                try check(shown[1] == 80 && abs(shown[0] - shown[2]) <= 1, "\(kind) \(style) at \(width) has the widths \(shown).")
                try check(table.frame.width == clip && table.rect(ofColumn: 2).maxX + table.rect(ofColumn: 0).minX == clip,
                          "\(kind) \(style) at \(width): the columns go from \(table.rect(ofColumn: 0).minX) to \(table.rect(ofColumn: 2).maxX) in a table of \(table.frame.width) in \(clip).")
                try check(area.horizontalScroller?.isHidden != false, "\(kind) \(style) at \(width) has a scroll bar for columns that fit.")
            }
            try setWidth(host, 200)
            try check(widths(table) == [60, 80, 100] && table.frame.width > area.contentView.bounds.width,
                      "\(kind) \(style): a narrow table has the widths \(widths(table)).")
        }
    }

    /// AppKit animates the cells of a table in a window of the user's, and a cell on its way
    /// is out of sight or over another.
    private static func cellsMoveWithTheirColumns(_ kind: String) throws {
        try AlertTests.withHost(nativeKeys: true) { host in
            mount(host, kind)
            let table = try table(host)
            for width in [295, 640, 400] {
                try setWidth(host, width)
                let row = try require(table.rowView(atRow: 0, makeIfNecessary: false), "Missing a row.")
                try check(row.frame.width == table.frame.width, "\(kind) at \(width): a row of \(row.frame.width) in a table of \(table.frame.width).")
                for column in 0..<3 {
                    let cell = try require(table.view(atColumn: column, row: 0, makeIfNecessary: false), "Missing a cell.")
                    let shown = table.convert(cell.bounds, from: cell), wanted = table.rect(ofColumn: column)
                    try check(shown.minX >= wanted.minX && shown.maxX <= wanted.maxX && shown.width > 0,
                              "\(kind) at \(width): a cell of column \(column) is at \(shown), and the column at \(wanted).")
                }
            }
        }
    }

    /// Drags the right edge of a column by its header, as AppKit tracks it.
    private static func drag(_ table: NSTableView, edgeOf column: Int, by points: CGFloat) throws {
        let header = try require(table.headerView, "Missing the header."), window = try require(table.window, "Missing the window.")
        let edge = header.headerRect(ofColumn: column)
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: header.convert(NSPoint(x: x, y: edge.midY), to: nil), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1), "Could not create a drag.")
        }
        for (type, x) in [(NSEvent.EventType.leftMouseDragged, edge.maxX + points / 2), (.leftMouseDragged, edge.maxX + points), (.leftMouseUp, edge.maxX + points)] {
            NSApp.postEvent(try event(type, x), atStart: false)
        }
        header.mouseDown(with: try event(.leftMouseDown, edge.maxX - 1))
        table.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private static func draggedColumnKeepsItsWidth(_ kind: String) throws {
        try AlertTests.withHost { host in
            mount(host, kind)
            let table = try table(host), clip = try require(table.enclosingScrollView, "Missing the scroll area.").contentView
            let before = widths(table)
            try drag(table, edgeOf: 0, by: 40)
            let after = widths(table)
            try check(abs(after[0] - before[0] - 40) <= 2 && after[1] == 80, "\(kind): a drag by 40 points made \(before) into \(after).")
            try check(table.frame.width == clip.bounds.width && after[2] < before[2], "\(kind): the other column did not take the rest: \(after).")
            try setWidth(host, 600)
            try check(widths(table)[0] == after[0] && widths(table)[2] == after[2] + 100,
                      "\(kind): a list of \(clip.bounds.width) made \(after) into \(widths(table)) in a table of \(table.frame.width), pulled \(table.headerView?.resizedColumn ?? -9).")
            // The width of `b` is the app's, and the person can change it too.
            try drag(table, edgeOf: 1, by: -20)
            try check(abs(widths(table)[1] - 60) <= 2 && table.frame.width == clip.bounds.width, "\(kind): the widths are \(widths(table)).")
        }
    }

    private static func onlyChosenWidthsAreKept() throws {
        try AlertTests.withHost { host in
            let name = "roc-column-widths-test-\(UUID())", key = LocalStorage.listColumnsPrefix + name
            mount(host, "ui-list", name: name)
            let first = try table(host)
            try setWidth(host, 560)
            try check(LocalStorage.current.get(key) == nil, "A new size of the window saved the columns.")
            first.moveColumn(2, toColumn: 0)
            try check(LocalStorage.current.get(key) == "c\tunchosen\na\tunchosen\nb\tunchosen", "Saved \(LocalStorage.current.get(key) ?? "nothing").")
            first.tableColumns[1].width = 90
            try check(LocalStorage.current.get(key) == "c\tunchosen\na\t90.0\nb\tunchosen", "Saved \(LocalStorage.current.get(key) ?? "nothing").")
            host.apply([0] + AlertTests.remove(10))
            mount(host, "ui-list", id: 20, name: name)
            let again = try table(host, 20)
            let clip = try require(again.enclosingScrollView, "Missing the scroll area.").contentView
            try check(again.tableColumns.map(\.identifier.rawValue) == ["c", "a", "b"] && widths(again)[1...] == [90, 80]
                      && widths(again)[0] > 200 && again.frame.width == clip.bounds.width, "The next launch has the widths \(widths(again)).")
        }
    }

    private static func aResizeAsksForNoRowOutOfSight(_ kind: String) throws {
        try AlertTests.withHost { host in
            mount(host, kind, rows: 400)
            let table = try table(host)
            for width in [560, 430] {
                let before = host.primaryWindow.work
                try setWidth(host, width)
                let asked = host.primaryWindow.work.rowHeight - before.rowHeight
                try check(asked <= 60, "\(kind): a new width asked for the heights of \(asked) of \(table.numberOfRows) rows.")
            }
        }
    }
}
