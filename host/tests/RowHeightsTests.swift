import AppKit
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum RowHeightsTests {
    private static let styles = ["large-title", "title1", "title2", "title3", "headline", "subheadline", "body", "callout", "footnote",
                                 "caption1", "caption2"]
    private static let columns = "many\nname\t150\t40\t400\tleading\tresizable\tunsortable\tName\n"
        + "city\t110\t40\t180\tleading\tresizable\tunsortable\tCity"

    /// A list or an outline of `count` rows with two texts each: 1000 and 2000
    /// more than the row's index.
    private static func rows(_ kind: String, _ count: UInt32, columns: String, style: (UInt32) -> String = { _ in "caption1" }) -> [UInt8] {
        var batch: [UInt8] = [0] + AlertTests.elem(kind, 10, in: 0) + AlertTests.attr("columns", columns, at: 10)
            + AlertTests.attr("height", "fixed:200", at: 10)
        for index in 0..<count {
            let row = 100 + index
            batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 10)
            if kind != "ui-list" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
            batch += AlertTests.elem("ui-text", 1000 + index, in: row) + AlertTests.attr("text-style", style(index), at: 1000 + index)
                + AlertTests.text("Élodie Fleury", 3000 + index, in: 1000 + index)
            if columns == Self.columns {
                batch += AlertTests.elem("ui-text", 2000 + index, in: row) + AlertTests.attr("text-style", "caption1", at: 2000 + index)
                    + AlertTests.text("Lisbon", 4000 + index, in: 2000 + index)
            }
        }
        return batch
    }

    private static func setText(_ value: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [12]
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func rowModel(_ host: Host) throws -> RowModel {
        try require(host.node(10).view as? RowContainer, "Missing rows.").rowModel
    }

    private static func table(_ host: Host) throws -> NSTableView {
        let view = host.node(10).view
        return try require((view as? ListBox)?.table ?? (view as? OutlineBox)?.table, "Missing the table.")
    }

    private static func settle(_ table: NSTableView) { table.window?.contentView?.layoutSubtreeIfNeeded() }

    /// Every text of the rows that AppKit made has the height that it needs.
    private static func fits(_ host: Host, _ table: NSTableView, _ what: String) throws {
        let shown = table.rows(in: table.visibleRect)
        try check(shown.length > 0, "\(what), no row is in sight.")
        for index in shown.location..<shown.location + shown.length {
            for id in [1000, 2000].map({ UInt32($0 + index) }) {
                guard let label = host.nodes[id]?.view as? Label, let item = host.node(id).item else { continue }
                let needs = item.measure(Double(label.frame.width)).height
                try check(Double(label.frame.height) >= needs,
                          "\(what), the text of row \(index) needs \(needs) points and has \(label.frame.height) in a row of \(table.rect(ofRow: index).height).")
            }
        }
    }

    private static func rowFollowsItsCells(_ kind: String, _ columns: String) throws {
        try AlertTests.withHost { host in
            host.apply(rows(kind, 40, columns: columns))
            let table = try table(host)
            settle(table)
            try fits(host, table, "At first")
            let low = table.rect(ofRow: 1).height
            host.apply([0] + AlertTests.attr("text-style", "large-title", at: 1001))
            settle(table)
            try fits(host, table, "With a larger font")
            let high = table.rect(ofRow: 1).height
            try check(high > low && table.rowView(atRow: 1, makeIfNecessary: false)?.frame.height == high, "The row stayed \(high) points high.")
            host.apply([0] + AlertTests.attr("text-style", "caption1", at: 1001))
            settle(table)
            try check(table.rect(ofRow: 1).height == low, "The row stayed \(table.rect(ofRow: 1).height) points high after its text became smaller.")
            // A text that wraps needs as many lines as fit its column.
            host.apply(commandBatch(AlertTests.attr("overflow", "wrap", at: 1002),
                                    setText(String(repeating: "Élodie Fleury ", count: 40), at: 3002)))
            settle(table)
            try fits(host, table, "With a text that wraps")
            let wrapped = table.rect(ofRow: 2).height
            try check(wrapped > 2 * low, "The wrapped text got \(wrapped) points.")
            let width = table.tableColumns[0].width
            table.tableColumns[0].width = width / 2
            settle(table)
            try fits(host, table, "In another column")
            try check(table.tableColumns[0].width == width || table.rect(ofRow: 2).height > wrapped,
                      "The narrower text got \(table.rect(ofRow: 2).height) points after \(wrapped).")
        }
    }

    private static func placeStaysInSight(_ kind: String) throws {
        try AlertTests.withHost { host in
            host.apply(rows(kind, 200, columns: "one") { styles[Int($0) % styles.count] })
            let table = try table(host), clip = try require(table.enclosingScrollView?.contentView, "Missing the clip.")
            settle(table)
            for row in [150, 40, 199] {
                table.scrollRowToVisible(row)
                settle(table)
                try fits(host, table, "At row \(row)")
                try check(table.visibleRect.insetBy(dx: 0, dy: -1).contains(table.rect(ofRow: row)), "Row \(row) is out of sight after a scroll to it.")
            }
            // The rows that come from above are measured then, and none in
            // sight moves by more than the scroll.
            table.scrollRowToVisible(100)
            settle(table)
            for step in 0..<30 {
                let top = table.rows(in: table.visibleRect).location, before = table.rect(ofRow: top).minY - clip.bounds.minY
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 30))
                table.enclosingScrollView?.reflectScrolledClipView(clip)
                settle(table)
                let moved = table.rect(ofRow: top).minY - clip.bounds.minY - before
                try check(abs(moved - 30) < 0.5, "In step \(step), row \(top) moved by \(moved) points and not by 30.")
            }
        }
    }

    /// The column became narrower while rows were out of sight. They come back with
    /// the height that they had, and need another one.
    private static func returningRowsMoveNothing(_ kind: String) throws {
        try AlertTests.withHost { host in
            var batch = rows(kind, 60, columns: "one") + AlertTests.attr("width", "fixed:500", at: 10)
            for index: UInt32 in 0..<60 {
                batch += AlertTests.attr("overflow", "wrap", at: 1000 + index)
                    + setText(String(repeating: "Élodie Fleury ", count: 8 + Int(index % 5)), at: 3000 + index)
            }
            host.apply(batch)
            let table = try table(host), clip = try require(table.enclosingScrollView?.contentView, "Missing the clip.")
            settle(table)
            for row in [15, 25, 40] {
                table.scrollRowToVisible(row)
                settle(table)
            }
            host.apply([0] + AlertTests.attr("width", "fixed:220", at: 10))
            settle(table)
            try fits(host, table, "In the narrower list")
            for step in 0..<40 {
                let top = table.rows(in: table.visibleRect).location, before = table.rect(ofRow: top).minY - clip.bounds.minY
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 20))
                table.enclosingScrollView?.reflectScrolledClipView(clip)
                settle(table)
                let moved = table.rect(ofRow: top).minY - clip.bounds.minY - before
                try check(abs(moved - 20) < 0.5, "In step \(step), row \(top) moved by \(moved) points and not by 20.")
                try fits(host, table, "In step \(step)")
            }
        }
    }

    /// A filter leaves other rows in a scrolled list and shows them from the top.
    /// No row that was in sight already is kept in place then.
    private static func filterShowsTheTop(_ kind: String) throws {
        try AlertTests.withHost { host in
            host.apply(rows(kind, 200, columns: "one") { styles[Int($0) % styles.count] })
            let table = try table(host), clip = try require(table.enclosingScrollView?.contentView, "Missing the clip.")
            settle(table)
            let top = clip.bounds.minY
            for (target, first) in [(120, 100), (60, 101)] as [(Int, UInt32)] {
                table.scrollRowToVisible(target)
                settle(table)
                try check(clip.bounds.minY > top, "The list did not scroll.")
                // Every other row above goes, and those in sight stay.
                var batch: [[UInt8]] = []
                for row: UInt32 in 0..<50 { batch.append(AlertTests.remove(first + 2 * row)) }
                if kind == "ui-list" { batch.append(AlertTests.attr("filter", "Row \(target)", at: 10)) }
                host.apply(commandBatch(batch.flatMap { $0 }))
                // An outline has no filter, so the test takes it to the top.
                if kind != "ui-list" {
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
                    table.enclosingScrollView?.reflectScrolledClipView(clip)
                }
                for _ in 0..<2 {
                    settle(table)
                    try check(clip.bounds.minY == top, "The list left its top for \(clip.bounds.minY).")
                }
            }
        }
    }

    private static func place(_ row: UInt32, before next: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [4]
        for id in [row, next] { Wire.putU32(&bytes, id) }
        return bytes
    }

    /// Rows come and go above those in sight, also while the mouse is down. The
    /// first row in sight stays where it is, and each keeps its height.
    private static func firstRowStays(windowed: Bool, held: Bool) throws {
        let changes: [(what: String, gone: Range<UInt32>, new: UInt32)] = [
            ("One row above went", 5..<6, 0), ("Many rows above went", 0..<70, 0), ("Three rows came", 0..<0, 3), ("Some came and went", 10..<40, 3),
        ]
        for change in changes {
            try AlertTests.withHost { host in
                let count: UInt32 = 200
                var batch = rows("ui-list", count, columns: "one") { styles[Int($0) % styles.count] }
                if windowed { batch += AlertTests.attr("window-start", "0", at: 10) + AlertTests.attr("view-rows", "\(count)", at: 10) }
                host.apply(batch)
                let table = try table(host), clip = try require(table.enclosingScrollView?.contentView, "Missing the clip.")
                let box = try require(host.node(10).view as? ListBox, "Missing the list.")
                settle(table)
                table.scrollRowToVisible(120)
                settle(table)
                let top = table.rows(in: table.visibleRect).location, label = try require(host.node(UInt32(1000 + top)).view, "Missing the row.")
                let before = table.rect(ofRow: top).minY - clip.bounds.minY
                var next: [UInt8] = []
                for row in change.gone { next += AlertTests.remove(100 + row) }
                for row in 0..<change.new {
                    next += AlertTests.elem("ui-row", 5000 + row, in: 10) + AlertTests.elem("ui-text", 6000 + row, in: 5000 + row)
                        + AlertTests.attr("text-style", "large-title", at: 6000 + row) + AlertTests.text("New", 7000 + row, in: 6000 + row)
                        + place(5000 + row, before: 100 + 80)
                }
                if windowed { next += AlertTests.attr("view-rows", "\(count + change.new - UInt32(change.gone.count))", at: 10) }
                var problems: [String] = []
                let run = {
                    host.apply(commandBatch(next))
                    settle(table)
                    let row = table.row(for: label), now = table.rect(ofRow: max(row, 0)).minY - clip.bounds.minY
                    if row != top + Int(change.new) - change.gone.count { problems.append("the first row in sight is at \(row)") }
                    if abs(now - before) >= 1 { problems.append("it moved from \(before) to \(now)") }
                    let shown = table.rows(in: table.visibleRect)
                    for row in shown.location..<shown.location + shown.length {
                        let has = table.rect(ofRow: row).height - table.intercellSpacing.height
                        if has != (table as? any RowTable)?.height(ofRow: row) { problems.append("row \(row) is \(has) points high") }
                    }
                }
                if held { box.whileTracking(from: top, run) } else { run() }
                try check(problems.isEmpty, "\(change.what), and \(problems.joined(separator: ", ")).")
            }
        }
    }

    /// A row is drawn as a header when AppKit gets it. Headers and rows come and
    /// go in a windowed list, and each is still drawn as what it is.
    private static func headersStayHeaders() throws {
        try AlertTests.withHost { host in
            let headers: Set<UInt32> = [100, 104, 108]
            var batch = rows("ui-list", 12, columns: "one") { _ in styles[0] }
            for id in headers { batch += AlertTests.attr("kind", "section", at: id) }
            host.apply(batch + AlertTests.attr("window-start", "0", at: 10) + AlertTests.attr("view-rows", "12", at: 10))
            let box = try require(host.node(10).view as? ListBox, "Missing the list.")
            settle(box.table)
            @MainActor func new(_ id: UInt32, _ kind: String, before next: UInt32) -> [UInt8] {
                AlertTests.elem("ui-row", id, in: 10) + AlertTests.attr("kind", kind, at: id) + AlertTests.elem("ui-text", id + 100, in: id)
                    + AlertTests.text("New", id + 200, in: id + 100) + place(id, before: next)
            }
            let changes: [(String, [UInt8], Int)] = [
                ("a row above", new(5000, "item", before: 100), 13),
                ("a header between", new(5001, "section", before: 106), 14),
                ("no header 104", AlertTests.remove(104), 13),
                ("a header in the place of a row", AlertTests.remove(101) + AlertTests.remove(102) + new(5002, "section", before: 103), 12),
                ("three changes at once", new(5003, "item", before: 5000) + new(5004, "section", before: 107) + AlertTests.remove(111), 13),
            ]
            for (what, change, total) in changes {
                host.apply(commandBatch(change, AlertTests.attr("view-rows", "\(total)", at: 10)))
                settle(box.table)
                for index in 0..<total {
                    let view = box.table.rowView(atRow: index, makeIfNecessary: true)
                    try check(view?.isGroupRowStyle == box.isSectionHeader(at: index), "After \(what), row \(index) is drawn as the wrong kind.")
                }
            }
        }
    }

    /// The first row in sight goes, and the next one takes its place. At the very
    /// top, a new first row is seen.
    private static func nextRowTakesThePlace(windowed: Bool) throws {
        try AlertTests.withHost { host in
            var batch = rows("ui-list", 100, columns: "one") { styles[Int($0) % styles.count] }
            if windowed { batch += AlertTests.attr("window-start", "0", at: 10) + AlertTests.attr("view-rows", "100", at: 10) }
            host.apply(batch)
            let table = try table(host), clip = try require(table.enclosingScrollView?.contentView, "Missing the clip.")
            settle(table)
            let start = clip.bounds.minY
            host.apply(commandBatch(AlertTests.elem("ui-row", 5000, in: 10), AlertTests.elem("ui-text", 6000, in: 5000), AlertTests.text("New", 7000, in: 6000),
                                    place(5000, before: 100), windowed ? AlertTests.attr("view-rows", "101", at: 10) : []))
            settle(table)
            let new = try require(host.node(6000).view, "The new row is not shown.")
            try check(clip.bounds.minY == start && table.row(for: new) == 0, "The list left its top for \(clip.bounds.minY).")
            table.scrollRowToVisible(60)
            settle(table)
            let top = table.rows(in: table.visibleRect).location, y = table.rect(ofRow: top).minY - clip.bounds.minY
            let next = try require(host.node(UInt32(1000 + top)).view, "Missing the next row.")
            host.apply(commandBatch(AlertTests.remove(UInt32(100 + top - 1)), windowed ? AlertTests.attr("view-rows", "100", at: 10) : []))
            settle(table)
            let now = table.rect(ofRow: top).minY - clip.bounds.minY
            try check(table.row(for: next) == top && abs(now - y) < 1, "The next row is at \(table.row(for: next)), \(now) and not \(top), \(y).")
        }
    }

    /// A list with columns knows which row each view stands for. AppKit can say later
    /// that the view of a row that went is gone, and the list lets go of the row in the
    /// turn that removes it.
    private static func rowThatWentIsFreed(windowed: Bool) throws {
        try AlertTests.withHost { host in
            let view = NSTableRowView()
            weak var gone: Node?
            try autoreleasepool {
                var batch = rows("ui-list", 40, columns: columns)
                if windowed { batch += AlertTests.attr("window-start", "0", at: 10) + AlertTests.attr("view-rows", "40", at: 10) }
                host.apply(batch)
                let box = try require(host.node(10).view as? ListBox, "Missing the list.")
                settle(box.table)
                box.tableView(box.table, didAdd: view, forRow: 1)
                gone = host.node(101)
                try check(box.anchoredNode(at: view, pointer: nil) === gone, "The view does not stand for its row.")
                host.apply(commandBatch(AlertTests.remove(101), windowed ? AlertTests.attr("view-rows", "39", at: 10) : []))
                try check(box.anchoredNode(at: view, pointer: nil) == nil, "The view still stands for a row that went.")
            }
            try check(gone == nil, "The list still holds a row that went.")
        }
    }

    /// Content that grows within its largest height gets a higher row, so nothing
    /// of it is cut off meanwhile.
    private static func growingContentIsNotCutOff() throws {
        WorkSentry.start()
        try AlertTests.withHost { host in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-list", 10, in: 0) + AlertTests.attr("height", "fixed:300", at: 10)
            for index: UInt32 in 0..<3 {
                batch += AlertTests.elem("ui-row", 100 + index, in: 10) + AlertTests.elem("ui-vstack", 400 + index, in: 100 + index)
                    + AlertTests.elem("ui-box", 200 + index, in: 400 + index)
                    + AlertTests.attr("height", "at-most:100", at: 200 + index) + AlertTests.elem("ui-box", 300 + index, in: 200 + index)
                    + AlertTests.attr("padding", "0 0 0 0", at: 200 + index) + AlertTests.attr("padding", "0 0 0 0", at: 300 + index)
                    + AlertTests.attr("width", "fixed:40", at: 300 + index) + AlertTests.attr("height", "fixed:20", at: 300 + index)
            }
            host.apply(batch)
            let table = try table(host)
            settle(table)
            let model = try rowModel(host)
            try check(model.toldRows.isEmpty, "The author was told of rows that have room.")
            let box = try require(host.node(201).view, "Missing the content.")
            let low = table.rect(ofRow: 1).height, content = box.frame.height
            host.apply([0] + AlertTests.attr("height", "fixed:60", at: 301))
            settle(table)
            try check(table.rect(ofRow: 1).height == low + 40, "The row is \(table.rect(ofRow: 1).height) points high after \(low).")
            try check(box.frame.height == content + 40, "The content is \(box.frame.height) points high after \(content).")
            try check(host.node(201).toldOverflow == (false, false) && model.toldRows.isEmpty, "The author was told that content is cut off: \(model.toldRows), \(String(describing: host.node(201).item?.overflow)).")
            host.apply([0] + AlertTests.attr("height", "fixed:160", at: 301))
            settle(table)
            try check(!model.toldRows.isEmpty, "The author was not told of content that is cut off.")
        }
    }

    /// The first row in sight grows by more than the room below the row that a
    /// person types in.
    private static func editedRowStaysInSight() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-list", 10, in: 0) + AlertTests.attr("height", "fixed:200", at: 10)
            for index: UInt32 in 0..<40 {
                batch += AlertTests.elem("ui-row", 100 + index, in: 10) + AlertTests.elem("ui-vstack", 200 + index, in: 100 + index)
                    + AlertTests.elem("ui-box", 300 + index, in: 200 + index) + AlertTests.attr("height", "fixed:4", at: 300 + index)
                    + AlertTests.elem("ui-editable-text", 1000 + index, in: 200 + index) + AlertTests.attr("value", "Name", at: 1000 + index)
            }
            host.apply(batch)
            host.primaryWindow.window.orderFrontRegardless()
            defer { host.primaryWindow.window.orderOut(nil) }
            let table = try table(host), clip = try require(table.enclosingScrollView?.contentView, "Missing the clip.")
            settle(table)
            for start in [0, 10] {
                if start > 0 {
                    clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: start).minY))
                    table.enclosingScrollView?.reflectScrolledClipView(clip)
                    settle(table)
                }
                let shown = table.rows(in: table.visibleRect), row = shown.location + shown.length - 2
                let field = try require(host.node(UInt32(1000 + row)).view as? EditableLabel, "Missing the text.")
                try check(host.primaryWindow.focus(host.node(UInt32(1000 + row))) && field.editor != nil, "The text did not open.")
                settle(table)
                let before = table.rect(ofRow: row).minY - clip.bounds.minY
                host.apply([0] + AlertTests.attr("height", "fixed:150", at: UInt32(300 + shown.location + 1)))
                settle(table)
                try check(field.editor != nil, "The edit ended when a row above grew.")
                let after = table.rect(ofRow: row).minY - clip.bounds.minY
                try check(abs(after - before) < 1, "The edited row moved from \(before) to \(after).")
                field.end()
            }
        }
    }

    /// A picture is lower beside a scroll bar. Rows that fit only then would show
    /// the bar and hide it without end.
    private static func barThatComesAndGoesSettles(_ kind: String) throws {
        try AlertTests.withHost { host in
            var batch: [UInt8] = [0] + AlertTests.elem(kind, 10, in: 0) + AlertTests.attr("height", "fixed:200", at: 10)
                + AlertTests.attr("width", "fixed:300", at: 10)
            for row: UInt32 in [100, 101] {
                batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 10)
                if kind != "ui-list" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                batch += AlertTests.elem("ui-box", row + 100, in: row) + AlertTests.attr("width", "fill", at: row + 100)
            }
            host.apply(batch)
            let table = try table(host), area = try require(table.enclosingScrollView, "Missing the scroll area.")
            area.scrollerStyle = .legacy
            settle(table)
            var ratio = 0.2, kept = 0
            let pictures = try [200, 201].map { try require(host.node($0).item, "Missing the picture.") }
            for picture in pictures {
                picture.wraps = true
                picture.content = .leaf { width in LayoutAnswer(width: width ?? 40, height: (width ?? 40) * ratio) }
            }
            while ratio < 0.5 {
                for top in LayoutItem.changed(pictures) { (top.root.region as? any LayoutRegion)?.layoutChanged(top.root) }
                /// AppKit's questions in each of six rounds.
                var asked: [Int64] = []
                for _ in 0..<6 {
                    let before = host.primaryWindow.work.rowHeight
                    settle(table)
                    area.tile()
                    asked.append(host.primaryWindow.work.rowHeight - before)
                }
                try check(asked[0] <= 40 && asked[2...].allSatisfy { $0 == 0 }, "At \(ratio), AppKit asked for \(asked) heights of two rows.")
                if !area.autohidesScrollers { kept += 1 }
                let bar = area.verticalScroller?.isHidden == false
                try check(bar || table.frame.height <= area.contentView.bounds.height, "At \(ratio), rows out of sight have no bar.")
                ratio += 0.005
            }
            try check(kept > 0, "No height made the bar come and go.")
        }
    }

    /// Only the rows that come in sight get views when a list is first shown, however
    /// high its rows are.
    private static func onlyRowsInSightGetViews(_ kind: String, windowed: Bool = false, heading: Bool = false, late: Bool = false, opening: Bool = false) throws {
        try AlertTests.withHost { host in
            let count: UInt32 = 100
            let list = AlertTests.elem(kind, 10, in: 0) + AlertTests.attr(opening ? "opening-height" : "height", opening ? "300" : "fixed:300", at: 10)
            var rows: [UInt8] = []
            for row in 100..<100 + count {
                rows += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 10)
                if kind != "ui-list" { rows += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                if heading, row == 100 { rows += AlertTests.attr("kind", "section", at: row) }
                let height = heading && row == 100 ? 10 : 50 + row % 3
                rows += AlertTests.elem("ui-box", row + 1000, in: row) + AlertTests.attr("height", "fixed:\(height)", at: row + 1000)
            }
            if windowed { rows += AlertTests.attr("window-start", "0", at: 10) + AlertTests.attr("view-rows", "5000", at: 10) }
            if late {
                // The empty list has been shown already.
                host.apply(commandBatch(list))
                settle(try table(host))
                host.apply(commandBatch(rows))
            } else { host.apply(commandBatch(list, rows)) }
            let table = try table(host)
            settle(table)
            let shown = table.rows(in: table.visibleRect)
            try check(shown.location == 0 && shown.length < 8, "The rows in sight are \(shown).")
            let made = (0..<count).filter { host.node(1100 + $0).view != nil }
            try check(made.count <= shown.length + 1, "\(made.count) rows have views and \(shown.length) are in sight.")
            for row in shown.location..<shown.length {
                let height = table.rect(ofRow: row).height - table.intercellSpacing.height
                try check(height == (table as? any RowTable)?.height(ofRow: row), "Row \(row) is \(height) points high.")
            }
            if windowed {
                let placeholder = table.rect(ofRow: 4000).height
                try check(placeholder >= 50, "A row that has not loaded is \(placeholder) points high.")
            }
        }
    }

    /// A list in a row of another list makes views for its rows in sight alone, and
    /// a row shows what the page put in it before that.
    private static func rowsOfAListInARowWait(_ kind: String) throws {
        try AlertTests.withHost { host in
            var batch = AlertTests.elem("ui-list", 10, in: 0) + AlertTests.attr("height", "fixed:300", at: 10)
            for row: UInt32 in 100..<110 {
                batch += AlertTests.elem("ui-row", row, in: 10)
                if row == 108 { continue }
                batch += AlertTests.elem("ui-box", row + 100, in: row) + AlertTests.attr("height", "fixed:100", at: row + 100)
            }
            batch += AlertTests.elem(kind, 20, in: 108) + AlertTests.attr("height", "fixed:200", at: 20)
            for row: UInt32 in 1000..<1050 {
                batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 20)
                if kind != "ui-list" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                batch += AlertTests.elem("ui-box", row + 1000, in: row) + AlertTests.attr("height", "fixed:30", at: row + 1000)
            }
            host.apply(commandBatch(batch))
            let outer = try table(host)
            settle(outer)
            try check(host.node(20).view == nil, "The list in a row out of sight has a view.")

            outer.scrollRowToVisible(8)
            settle(outer)
            let view = host.node(20).view
            let inner = try require((view as? ListBox)?.table ?? (view as? OutlineBox)?.table, "Missing the list in the row.")
            settle(inner)
            let made = (0..<50).filter { host.node(2000 + $0).view != nil }
            let shown = inner.rows(in: inner.visibleRect)
            try check(shown.length > 0 && made.count <= shown.length + 1, "\(made.count) rows have views and \(shown.length) are in sight.")

            host.apply(commandBatch(AlertTests.elem("ui-box", 3000, in: 1040) + AlertTests.attr("height", "fixed:20", at: 3000)))
            settle(inner)
            try check(host.node(3000).view == nil, "New content of a row out of sight has a view.")
            inner.scrollRowToVisible(40)
            settle(inner)
            for id: UInt32 in [2040, 3000] {
                try check(host.node(id).view?.window != nil, "Node \(id) of a row in sight has no view in the window.")
            }
        }
    }

    /// The first row is measured before AppKit lays out the table. A text that wraps
    /// has its lasting width by then, so the rows without cells are as high.
    private static func rowsWithoutCellsAreAsHigh(_ kind: String, bar: NSScroller.Style) throws {
        try AlertTests.withHost { host in
            let text = String(repeating: "Élodie Fleury ", count: 12)
            var rows: [UInt8] = []
            for row: UInt32 in 100..<160 {
                rows += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 10)
                if kind != "ui-list" { rows += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                rows += AlertTests.elem("ui-text", row + 1000, in: row) + AlertTests.attr("overflow", "wrap", at: row + 1000)
                rows += AlertTests.text(text, row + 2000, in: row + 1000)
            }
            if kind == "ui-list" { rows += AlertTests.attr("window-start", "0", at: 10) + AlertTests.attr("view-rows", "5000", at: 10) }
            let list = AlertTests.elem(kind, 10, in: 0) + AlertTests.attr("height", "fixed:300", at: 10) + AlertTests.attr("width", "fixed:260", at: 10)
            host.apply(commandBatch(list))
            let table = try table(host)
            table.enclosingScrollView?.scrollerStyle = bar
            host.apply(commandBatch(rows))
            settle(table)
            try fits(host, table, "At first")
            let first = table.rect(ofRow: 0).height, last = table.rect(ofRow: table.numberOfRows - 1).height
            try check(first > 60 && last == first, "The first row is \(first) points high, and one without cells \(last).")
        }
    }

    /// Until its cells are measured, a list takes its rows for as high as the first.
    /// The bar that comes for that goes again.
    private static func shortListHasNoBar(_ kind: String) throws {
        for count: UInt32 in [6, 8] {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem(kind, 10, in: 0) + AlertTests.attr("height", "fixed:200", at: 10))
                let table = try table(host), area = try require(table.enclosingScrollView, "Missing the scroll area.")
                area.scrollerStyle = .legacy
                var batch: [UInt8] = [0]
                for row in 100..<100 + count {
                    batch += AlertTests.elem(kind == "ui-list" ? "ui-row" : "ui-outline-row", row, in: 10)
                    if kind != "ui-list" { batch += AlertTests.attr("depth", "0", at: row) + AlertTests.attr("disclosure", "leaf", at: row) }
                    batch += AlertTests.elem("ui-box", row + 100, in: row) + AlertTests.attr("height", row == 100 ? "fixed:40" : "fixed:4", at: row + 100)
                }
                host.apply(batch)
                area.tile()
                for _ in 0..<3 { settle(table) }
                let last = table.rect(ofRow: Int(count) - 1).maxY
                try check(last < 190, "The rows need \(last) points.")
                try check(area.verticalScroller?.isHidden != false, "A bar stays beside \(count) rows that need \(last) points.")
            }
        }
    }

    /// Rows made from a template have no ids of their own.
    private static func cutRowsShareOneSentence() throws {
        try AlertTests.withHost { host in
            var template: [UInt8] = []
            func element(_ name: String, _ attrs: [(String, String)], children: UInt8) {
                template += [1, 0]
                Wire.putStr(&template, "")
                Wire.putStr(&template, name)
                template += [0, UInt8(attrs.count)]
                for (key, value) in attrs {
                    template.append(0)
                    for word in ["", key, value] { Wire.putStr(&template, word) }
                }
                template.append(children)
            }
            element("ui-row", [], children: 1)
            element("ui-text", [("height", "fixed:6")], children: 1)
            template.append(2)
            Wire.putStr(&template, "Name")
            template.append(0)
            var batch: [UInt8] = [0] + AlertTests.elem("ui-list", 10, in: 0) + AlertTests.attr("height", "fixed:200", at: 10) + [7]
            Wire.putU32(&batch, 1)
            Wire.putU32(&batch, UInt32(template.count))
            batch += template
            for id: UInt32 in 100..<400 {
                batch.append(1)
                for field in [id, 10, 0, 1] { Wire.putU32(&batch, field) }
            }
            host.apply(batch)
            /// Report again what the first layout has found.
            @MainActor func sentences() throws -> [String] {
                for row in host.node(10).children {
                    guard let text = row.children.first, let item = text.item, item.overflow != nil else { continue }
                    text.toldOverflow = (false, false)
                    Host.overflowed.append(Host.WeakItem(item: item))
                }
                try check(!Host.overflowed.isEmpty, "No text is cut off.")
                return host.overflowSentences()
            }
            let table = try table(host)
            settle(table)
            try rowModel(host).toldRows = []
            let first = try sentences()
            try check(first.count == 1 && first[0].hasPrefix("The content of ui-vstack/ui-list/ui-row/ui-text is cut off in ")
                      && first[0].contains(" rows of node 10: it needs ") && first[0].hasSuffix(" points of height and has 6."),
                      "The author was told \(first).")
            table.scrollRowToVisible(250)
            settle(table)
            let more = try sentences()
            try check(more.isEmpty, "A scroll told the author \(more) again.")
        }
    }

    /// Whether some of a text's marks are outside its own height, on a screen
    /// of each scale.
    private static func textIsWholeAtItsOwnHeight() throws {
        func ink(_ label: Label, _ size: NSSize, _ scale: CGFloat) throws -> Int {
            label.setFrameSize(size)
            let image = try require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), "No bitmap.")
            image.size = size
            label.cacheDisplay(in: label.bounds, to: image)
            let data = try require(image.bitmapData, "The bitmap has no data.")
            var sum = 0
            for index in stride(from: 3, to: image.bytesPerRow * image.pixelsHigh, by: 4) { sum += Int(data[index]) }
            return sum
        }
        try AlertTests.withHost { host in
            for scale in [1, 2] as [CGFloat] {
                let window = ScaledWindow(scale, width: 700, height: 400)
                for style in styles {
                    let label = Label(labelWithString: "Élodie Fleury gjpqy ÅÇ")
                    label.font = Host.font(["text-style": style], in: FontScope(outer: nil, word: "proportional"))
                    window.contentView?.addSubview(label)
                    let own = label.layoutAnswer(width: nil), width = CGFloat(own.width.rounded(.up))
                    let drawn = try ink(label, NSSize(width: width, height: CGFloat(own.height)), scale)
                    let whole = try ink(label, NSSize(width: width, height: CGFloat(own.height) + 20), scale)
                    // AppKit's own height can cut the faintest edge of a letter,
                    // which is less than one dark pixel in the whole text.
                    try check(whole - drawn < 255, "At \(own.height) points, \(style) shows \(drawn) of \(whole) at scale \(scale).")
                    label.removeFromSuperview()
                }
            }
        }
    }

    static let cases: [Case] = [
        Case("RowHeightsTests.rowFollowsItsCells") { try rowFollowsItsCells("ui-list", columns) },
        Case("RowHeightsTests.plainRowFollowsItsContent") { try rowFollowsItsCells("ui-list", "one") },
        Case("RowHeightsTests.outlineRowFollowsItsCells") { try rowFollowsItsCells("ui-outline", columns) },
        Case("RowHeightsTests.placeStaysInSight") { try placeStaysInSight("ui-list") },
        Case("RowHeightsTests.outlinePlaceStaysInSight") { try placeStaysInSight("ui-outline") },
        Case("RowHeightsTests.returningRowsMoveNothing") { try returningRowsMoveNothing("ui-list") },
        Case("RowHeightsTests.returningOutlineRowsMoveNothing") { try returningRowsMoveNothing("ui-outline") },
        Case("RowHeightsTests.filterShowsTheTop") { try filterShowsTheTop("ui-list") },
        Case("RowHeightsTests.outlineFilterShowsTheTop") { try filterShowsTheTop("ui-outline") },
        Case("RowHeightsTests.firstRowStays") { try firstRowStays(windowed: false, held: false) },
        Case("RowHeightsTests.firstRowStaysInAWindow") { try firstRowStays(windowed: true, held: false) },
        Case("RowHeightsTests.firstRowStaysInADrag") { try firstRowStays(windowed: false, held: true) },
        Case("RowHeightsTests.firstRowStaysInADragInAWindow") { try firstRowStays(windowed: true, held: true) },
        Case("RowHeightsTests.nextRowTakesThePlace") { try nextRowTakesThePlace(windowed: false) },
        Case("RowHeightsTests.nextRowTakesThePlaceInAWindow") { try nextRowTakesThePlace(windowed: true) },
        Case("RowHeightsTests.headersStayHeaders") { try headersStayHeaders() },
        Case("RowHeightsTests.rowThatWentIsFreed") { try rowThatWentIsFreed(windowed: false) },
        Case("RowHeightsTests.rowThatWentIsFreedInAWindow") { try rowThatWentIsFreed(windowed: true) },
        Case("RowHeightsTests.growingContentIsNotCutOff", process: .own) { try growingContentIsNotCutOff() },
        Case("RowHeightsTests.editedRowStaysInSight") { try editedRowStaysInSight() },
        Case("RowHeightsTests.barThatComesAndGoesSettles") { try barThatComesAndGoesSettles("ui-list") },
        Case("RowHeightsTests.outlineBarThatComesAndGoesSettles") { try barThatComesAndGoesSettles("ui-outline") },
        Case("RowHeightsTests.onlyRowsInSightGetViews") { try onlyRowsInSightGetViews("ui-list") },
        Case("RowHeightsTests.onlyRowsInSightGetViewsInAWindow") { try onlyRowsInSightGetViews("ui-list", windowed: true) },
        Case("RowHeightsTests.onlyRowsInSightGetViewsUnderAHeading") { try onlyRowsInSightGetViews("ui-list", windowed: true, heading: true) },
        Case("RowHeightsTests.onlyRowsInSightGetViewsInAListThatWasEmpty") { try onlyRowsInSightGetViews("ui-list", windowed: true, late: true) },
        Case("RowHeightsTests.onlyRowsInSightGetViewsAtAnOpeningHeight") { try onlyRowsInSightGetViews("ui-list", windowed: true, opening: true) },
        Case("RowHeightsTests.onlyRowsInSightGetViewsInAnOutline") { try onlyRowsInSightGetViews("ui-outline") },
        Case("RowHeightsTests.rowsOfAListInARowWait") { try rowsOfAListInARowWait("ui-list") },
        Case("RowHeightsTests.rowsOfAnOutlineInARowWait") { try rowsOfAListInARowWait("ui-outline") },
        Case("RowHeightsTests.rowsWithoutCellsAreAsHigh") { try rowsWithoutCellsAreAsHigh("ui-list", bar: .overlay) },
        Case("RowHeightsTests.rowsWithoutCellsAreAsHighBesideABar") { try rowsWithoutCellsAreAsHigh("ui-list", bar: .legacy) },
        Case("RowHeightsTests.outlineRowsWithoutCellsAreAsHigh") { try rowsWithoutCellsAreAsHigh("ui-outline", bar: .overlay) },
        Case("RowHeightsTests.shortListHasNoBar") { try shortListHasNoBar("ui-list") },
        Case("RowHeightsTests.shortOutlineHasNoBar") { try shortListHasNoBar("ui-outline") },
        Case("RowHeightsTests.cutRowsShareOneSentence") { try cutRowsShareOneSentence() },
        Case("RowHeightsTests.textIsWholeAtItsOwnHeight") { try textIsWholeAtItsOwnHeight() },
    ]
}
