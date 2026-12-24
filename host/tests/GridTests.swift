import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum GridTests {
    static let cases: [Case] = [
        Case("GridTests.controlsKeepTheirShadows") {
            try check(!GridBox().clipsToBounds && !Stack(.vertical).clipsToBounds, "A container cuts off what a control draws outside its frame.")
        },
        Case("GridTests.mountedLayoutUsesNativeColumnsBaselinesAndSpans") {
            try withHost { host in
                let gridNode = add("ui-form-grid", 1, to: 0, in: host, attrs: [
                    "columns": "trailing leading center", "width": "fixed:320",
                    "row-spacing": "11", "column-spacing": "15", "baseline": "first-baseline",
                ])
                add("ui-form-row", 2, to: 1, in: host)
                let short = add("ui-text", 3, to: 2, in: host, text: "Name")
                let field = add("ui-text-field", 4, to: 2, in: host, attrs: ["width": "fixed:110"])
                add("ui-form-row", 5, to: 1, in: host)
                let long = add("ui-text", 6, to: 5, in: host, text: "Company name")
                add("ui-text-field", 7, to: 5, in: host, attrs: ["width": "fixed:110"])
                let third = add("ui-text", 8, to: 5, in: host, text: "Optional")
                add("ui-form-row", 9, to: 1, in: host)
                let separator = add("ui-divider", 10, to: 9, in: host)
                add("ui-form-row", 11, to: 1, in: host)
                add("ui-form-grid", 12, to: 0, in: host)
                host.sync()

                let grid = try require(gridNode.view as? GridBox, "Expected a mounted form grid.")
                let item = try require(gridNode.item, "Expected the grid's layout item.")
                let first = try require(short.view, "Expected the short label.")
                let second = try require(long.view, "Expected the long label.")
                let editor = try require(field.view, "Expected the field.")
                let line = try require(separator.view, "Expected the spanning divider.")
                let empty = try require(host.node(12).view as? GridBox, "Expected the empty grid.")
                grid.window?.contentView?.layoutSubtreeIfNeeded()
                try check(grid.window === host.primaryWindow.window && grid.numberOfRows == 4 && grid.columns.count == 3,
                          "The grid should mount three configured columns, one native row per element.")
                try check(item.grid?.columns == [.end, .start, .center] && item.grid?.baseline == .first &&
                          item.grid?.down == 11 && item.grid?.across == 15, "The grid should apply its configured placements and spacing.")
                try check(item.cell(2, 1) === third.view,
                          "A three-cell row should populate its third column.")
                let shortFrame = first.convert(first.bounds, to: grid)
                let longFrame = second.convert(second.bounds, to: grid)
                try check(abs(shortFrame.maxX - longFrame.maxX) < 0.5 && shortFrame.width < longFrame.width,
                          "Unequal label widths should share the same trailing edge: \(shortFrame) and \(longFrame).")
                try check(abs(baseline(of: first, in: grid) - baseline(of: editor, in: grid)) < 0.5,
                          "The first label and its editor should align on the first baseline.")
                try check(abs(grid.frame.width - 320) < 0.5 && abs(editor.frame.width - 110) < 0.5,
                          "The grid and field should honor their fixed widths.")
                try check(abs(line.frame.width - grid.frame.width) < 0.5, "The divider should span all columns.")
                try check(item.cell(0, 3) == nil && grid.numberOfRows == 4 && empty.numberOfRows == 0 && empty.frame.height == 0,
                          "Empty rows should keep their index, and a grid with no rows should have zero height.")

                host.setAttr(gridNode, "baseline", "last-baseline")
                host.sync()
                grid.window?.contentView?.layoutSubtreeIfNeeded()
                try check(item.grid?.baseline == .last, "A grid should support last-baseline alignment.")
                try check(abs(lastBaseline(of: first, in: grid) - lastBaseline(of: editor, in: grid)) < 0.5,
                          "The first label and its editor should align on the last baseline.")
                host.setAttr(gridNode, "baseline", "unaligned")
                host.sync()
                try check(item.grid?.baseline == LayoutGrid.Baseline.none, "A grid can turn baseline alignment off.")
            }
        },
        Case("GridTests.conditionalRowPreservesNeighborAndFieldEditor") {
            try withHost { host in
                add("ui-form-grid", 1, to: 0, in: host)
                add("ui-form-row", 2, to: 1, in: host)
                add("ui-text", 3, to: 2, in: host, text: "First")
                let first = add("ui-text-field", 4, to: 2, in: host)
                add("ui-form-row", 5, to: 1, in: host)
                add("ui-text", 6, to: 5, in: host, text: "Last")
                let last = add("ui-text-field", 7, to: 5, in: host, attrs: ["value": "Margaret"])
                host.sync()

                let grid = try require(host.node(1).view as? GridBox, "Expected a mounted grid.")
                let firstField = try require(first.view, "Expected the first field.")
                let field = try require(last.view as? NSTextField, "Expected the last field.")
                let window = host.primaryWindow
                let layout = try require(host.node(1).item, "Expected the grid's layout item.")
                try check(window.setFocus(field), "The last field should take focus through its normal responder.")
                let editor = try require(field.currentEditor() as? NSTextView, "Expected a live field editor.")
                let selection = NSRange(location: 2, length: 3)
                editor.setSelectedRange(selection)

                let middle = add("ui-form-row", 8, to: 1, before: 5, in: host)
                add("ui-text", 9, to: 8, in: host, text: "Optional")
                let optional = add("ui-text-field", 10, to: 8, in: host)
                host.sync()
                try check(layout.cell(1, 2) === field && grid.numberOfRows == 3, "Insert the middle row in document order.")
                let optionalField = try require(optional.view, "Expected the optional field.")
                try check(window.keyViewLoop() == [firstField, optionalField, field], "Tab order should follow the inserted row.")
                try check(window.window.firstResponder === editor && field.currentEditor() === editor && editor.selectedRange() == selection,
                          "Inserting a row must preserve the existing editor and selection.")

                host.remove(middle)
                host.setAttr(last, "value", "Margaret")
                host.sync()
                try check(layout.cell(1, 1) === field && grid.numberOfRows == 2, "Remove only the middle row.")
                try check(window.keyViewLoop() == [firstField, field], "Tab order should skip the removed row.")
                try check(window.window.firstResponder === editor && field.currentEditor() === editor && editor.selectedRange() == selection,
                          "Removing another row and echoing a value must preserve the editor and selection.")
            }
        },
        Case("GridTests.changingFocusedRowSpanRetainsFieldAndSelection") {
            // Accept the user's edit before changing the grid's shape.
            let accepted = [UInt8(0)] + AlertTests.attr("value", "Margaret draft", at: 3)
            try withHost(editReply: accepted) { host in
                let gridNode = add("ui-form-grid", 1, to: 0, in: host)
                add("ui-form-row", 2, to: 1, in: host)
                let entry = add("ui-text-field", 3, to: 2, in: host, attrs: ["value": "Margaret", "width": "fill"])
                let neighbor = add("ui-text-field", 4, to: 0, in: host)
                host.sync()

                let box = try require(gridNode.view as? GridBox, "Expected the grid container.")
                let field = try require(entry.view as? NSTextField, "Expected the spanning field.")
                let sibling = try require(neighbor.view, "Expected the next control outside the grid.")
                let window = host.primaryWindow
                let parent = sibling.superview
                try check(window.setFocus(field), "The spanning field should take focus.")
                let editor = try require(field.currentEditor() as? NSTextView, "Expected a live field editor.")
                entry.listeners["input"] = (1, 0, 0)
                editor.insertText(" draft", replacementRange: NSRange(location: 8, length: 0))
                try check(entry.attrs["value"] == "Margaret draft", "The grid fixture must accept the draft.")
                let selection = NSRange(location: 2, length: 3)
                editor.setSelectedRange(selection)

                let optional = add("ui-text-field", 5, to: 2, in: host)
                host.sync()
                let optionalField = try require(optional.view, "Expected the optional cell's view.")
                try check(gridNode.view === box && gridNode.item?.cell(1, 0) === optionalField,
                          "The optional cell should occupy the second column of the same grid container.")
                try check(window.keyViewLoop() == [field, optionalField, sibling], "Tab order should include the optional cell.")
                try check(entry.view === field && field.currentEditor() === editor && window.window.firstResponder === editor &&
                          editor.string == "Margaret draft" && editor.selectedRange() == selection,
                          "Adding a cell to the focused row must preserve the field, edit and selection.")

                host.remove(optional)
                host.sync()
                try check(gridNode.item?.grid?.cells.first?.spans == true && gridNode.item?.cell(0, 0) === field && window.keyViewLoop() == [field, sibling],
                          "Removing the optional cell should restore the span and its tab order.")
                try check(neighbor.view === sibling && sibling.superview === parent && field.currentEditor() === editor &&
                          window.window.firstResponder === editor && editor.string == "Margaret draft" && editor.selectedRange() == selection,
                          "Restoring the span must preserve the existing edit and the sibling outside the grid.")
            }
        },
        Case("GridTests.mergedRowsCanMoveDisappearAndFollowColumnCount") {
            try withHost { host in
                let gridNode = add("ui-form-grid", 1, to: 0, in: host, attrs: ["width": "fixed:320"])
                add("ui-form-row", 2, to: 1, in: host)
                add("ui-text", 3, to: 2, in: host, text: "Name")
                let entry = add("ui-text-field", 4, to: 2, in: host, attrs: ["value": "Margaret"])
                let dividerRow = add("ui-form-row", 5, to: 1, in: host)
                let divider = add("ui-divider", 6, to: 5, in: host)
                let secondDividerRow = add("ui-form-row", 7, to: 1, in: host)
                let secondDivider = add("ui-divider", 8, to: 7, in: host)
                host.sync()

                let box = try require(gridNode.view as? GridBox, "Expected the grid container.")
                let originalLine = try require(divider.view, "Expected the first divider.")
                let secondLine = try require(secondDivider.view, "Expected the second divider.")
                let field = try require(entry.view as? NSTextField, "Expected the field.")
                let window = host.primaryWindow
                try check(window.setFocus(field), "The field should take focus.")
                let editor = try require(field.currentEditor() as? NSTextView, "Expected a live field editor.")
                let selection = NSRange(location: 2, length: 3)
                editor.setSelectedRange(selection)

                let layout = try require(gridNode.item, "Expected the grid's layout item.")
                host.remove(divider)
                let replacement = add("ui-divider", 9, to: 5, in: host)
                host.sync()
                let line = try require(replacement.view, "Expected the replacement divider.")
                try check(layout.grid?.cells.contains { $0.row == 1 && $0.spans } == true && layout.cell(0, 1) === line && originalLine.window == nil,
                          "Replacing a cell in an unchanged span should update the grid in place.")
                try check(window.window.firstResponder === editor && editor.selectedRange() == selection,
                          "Replacing a divider should keep the neighboring field editor and selection.")

                host.insert(dividerRow, parent: 1, before: 2)
                host.sync()
                try check(gridNode.view === box && layout.cell(0, 0) === line,
                          "Reordering a divider across an unmerged row should keep the original grid mounted.")
                try check(window.window.firstResponder === editor && editor.selectedRange() == selection,
                          "Moving the unmerged row should keep its editing session.")

                host.insert(secondDividerRow, parent: 1, before: 5)
                host.sync()
                try check(layout.cell(0, 0) === secondLine && layout.cell(0, 1) === line && layout.cell(1, 2) === field,
                          "Both merged rows should take their new positions, retaining their views.")
                try check(window.window.firstResponder === editor && editor.selectedRange() == selection,
                          "Reordering merged rows should preserve the field editor and selection.")

                host.remove(dividerRow)
                host.sync()
                try check(box.numberOfRows == 2 && line.window == nil && secondLine.window === window.window,
                          "Only the removed divider should be absent.")
                try check(window.window.firstResponder === editor && editor.selectedRange() == selection,
                          "Removing a merged row should preserve the field editor and selection.")

                host.setAttr(gridNode, "columns", "trailing leading fill")
                host.sync()
                try check(layout.grid?.columns == [.end, .start, .fill] && layout.cell(1, 1) === field &&
                          abs(secondLine.frame.width - box.frame.width) < 0.5,
                          "Adding a column should update both the placement and the divider span.")
                try check(window.window.firstResponder === editor && editor.selectedRange() == selection,
                          "Adding a column should preserve the field editor and selection.")

                host.setAttr(gridNode, "columns", "leading trailing")
                host.sync()
                try check(gridNode.view === box && layout.grid?.columns == [.start, .end] &&
                          layout.cell(1, 1) === field &&
                          abs(secondLine.frame.width - box.frame.width) < 0.5,
                          "Removing a column should update the span while retaining the grid container and its field.")
                try check(window.keyViewLoop() == [field] && window.window.firstResponder === editor && editor.selectedRange() == selection,
                          "Removing a column should preserve keyboard order, the field editor and selection.")
            }
        },
        Case("GridTests.rejectsOverfullRow", fatalMessage: "ui-form-grid: row has 3 cells for 2 columns") {
            withHost { host in
                add("ui-form-grid", 1, to: 0, in: host)
                add("ui-form-row", 2, to: 1, in: host)
                for id: UInt32 in 3...5 { add("ui-text", id, to: 2, in: host) }
                host.sync()
            }
        },
        Case("GridTests.rejectsNonRowChild", fatalMessage: "ui-form-grid: expected a ui-form-row child, got ui-text") {
            withHost { host in
                add("ui-form-grid", 1, to: 0, in: host)
                add("ui-text", 2, to: 1, in: host)
                host.sync()
            }
        },
        Case("GridTests.rejectsEmptyColumns", fatalMessage: "ui-form-grid: columns must not be empty") {
            withHost { host in
                add("ui-form-grid", 1, to: 0, in: host, attrs: ["columns": ""])
                host.sync()
            }
        },
    ]

    private static func withHost(editReply: [UInt8] = [], _ body: (Host) throws -> Void) rethrows {
        var stub = HostSplitTests.mountStub()
        stub.event.cmds = .ownedBytes(editReply)
        stub.eventCall = { _, _, payload in payload.releaseBytes() }
        defer {
            stub.event.cmds.releaseBytes()
            stub.keys.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.start()
        try body(host)
    }

    @discardableResult
    private static func add(_ name: String, _ id: UInt32, to parent: UInt32, before: UInt32 = 0,
                            in host: Host, attrs: [String: String] = [:], text: String? = nil) -> Node {
        let node = Node(.element(name))
        node.id = id
        host.nodes[id] = node
        host.makeView(node)
        host.insert(node, parent: parent, before: before)
        for (key, value) in attrs { host.setAttr(node, key, value) }
        if let text {
            if name == "ui-text" { host.setAttr(node, "overflow", "truncate-tail") }
            let content = Node(.text)
            content.text = text
            node.append(content)
            host.markText(node)
        }
        return node
    }

    private static func lastBaseline(of view: NSView, in grid: NSView) -> CGFloat {
        let bottom = view.convert(view.bounds, to: grid)
        return grid.isFlipped ? bottom.maxY - view.lastBaselineOffsetFromBottom : bottom.minY + view.lastBaselineOffsetFromBottom
    }

    private static func baseline(of view: NSView, in grid: NSView) -> CGFloat {
        let top = view.isFlipped ? view.bounds.minY : view.bounds.maxY
        let offset = view.firstBaselineOffsetFromTop
        return view.convert(NSPoint(x: 0, y: view.isFlipped ? top + offset : top - offset), to: grid).y
    }
}
