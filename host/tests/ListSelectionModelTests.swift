import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum ListSelectionModelTests {
    static let model = "list_selection"
    static let cases: [Case] = [
        Case("ListSelectionModelTests.selectThenFilterTest") {
            try witness([("userSelect", 1), ("engineSetSelected", 1), ("finish", 0),
                         ("engineRemoveRow", 1), ("engineInsertRow", 2), ("finish", 0)]) { run in
                try check(run.selected == -1 && run.events.isEmpty, "A filter selected the replacement row.")
            }
        },
        Case("ListSelectionModelTests.selectPlaceholderThenWindowTest") {
            try witness([("userSelectPlaceholder", 2), ("engineWindow", 2), ("engineRemoveRow", 0),
                         ("engineRemoveRow", 1), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
                try check(run.selected == -1 && run.events.map(\.node) == [102] && run.box.rowModel.pendingRow == nil,
                          "The placeholder did not deliver once when its held row arrived.")
            }
        },
        Case("ListSelectionModelTests.commandClickPlaceholder") { try commandClickPlaceholder() },
        Case("ListSelectionModelTests.appRefusesSelectTest") {
            try witness([("userSelect", 1)]) { run in
                try check(run.selected == 0 && run.changes.map(\.node) == [101] && run.words == ["replaced"],
                          "A refused single selection changed the highlight or lost its replacement payload.")
                try run.perform("userDeselect", 0)
                try check(run.selected == 0 && run.events.map(\.handler) == [3], "Refused deselection changed the highlight.")
                try run.perform("userActivate", 0)
                try check(run.selected == 0 && run.events.map(\.handler) == [2], "Activation changed selection or failed to deliver.")
            }
        },
        Case("ListSelectionModelTests.deleteSelectedRowTest") {
            try witness([("engineRemoveRow", 0), ("finish", 0)]) { run in
                try check(run.selected == -1 && run.events.isEmpty, "Deleting the selected row selected its former neighbor.")
            }
        },
        Case("ListSelectionModelTests.nativeMouseDeselect") {
            try witness([(String, Int)]()) { run in
                let table = run.box.table
                let row = table.rect(ofRow: 0)
                let clicks: [(NSPoint, NSEvent.ModifierFlags)] = [
                    (NSPoint(x: row.midX, y: row.midY), .command),
                    (NSPoint(x: row.midX, y: table.rect(ofRow: table.numberOfRows - 1).maxY + 2), []),
                ]
                for (point, flags) in clicks {
                    AlertTests.events.removeAll()
                    let event = try require(NSEvent.mouseEvent(
                        with: .leftMouseDown, location: table.convert(point, to: nil), modifierFlags: flags,
                        timestamp: 0, windowNumber: run.host.primaryWindow.window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 0
                    ), "Could not make a native click.")
                    table.mouseDown(with: event)
                    try check(run.selected == 0 && run.events.map(\.handler) == [3],
                              "The native mouse gesture did not request deselection quietly.")
                }
            }
        },
        Case("ListSelectionModelTests.reselectCancelsPendingPlaceholder") { try reselectCancelsPendingPlaceholder() },
        Case("ListSelectionModelTests.nativeSelectionExposesAXRow") { try nativeSelectionExposesAXRow() },
        Case("ListSelectionModelTests.deferredWrappedRow") { try deferredSelectedRowDump(wrapped: true) },
        Case("ListSelectionModelTests.deferredSelectedRowDump") { try deferredSelectedRowDump() },
        Case("ListSelectionModelTests.enterPrefersHandledNativeActivation") { try enterPrefersHandledNativeActivation() },
        Case("ListSelectionModelTests.shrinkDropsPlaceholder") {
            try witness([("userSelectPlaceholder", 3, 4), ("engineWindow", 0, 2), ("finish", 0, 4)]) { run in
                try check(run.selected == 0 && run.events.isEmpty && run.box.rowModel.pendingRow == nil,
                          "A shrink retained or dispatched an obsolete selection intent.")
            }
        },
        Case("ListSelectionModelTests.twoSelectedRows", fatalMessage: "ui-list 10: more than one row is selected") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selected", "true", at: 101))
            }
        },
        Case("ListSelectionModelTests.invalidSelectedWord", fatalMessage: "ui-row: selected must be true or false, got yes") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selected", "yes", at: 101))
            }
        },
        Case("ListSelectionModelTests.seededWalk") { try seededWalk() },
        Case("ListSelectionModelTests.shiftPastWindowTest") { try shiftPastWindow() },
        Case("ListSelectionModelTests.rangeByPositionIsOneEvent") { try rangeByPositionIsOneEvent() },
        Case("ListSelectionModelTests.nativeSelectionByPosition") { try nativeSelectionByPosition() },
        Case("ListSelectionModelTests.anchorOutlivesItsPage") { try anchorOutlivesItsPage() },
        Case("ListSelectionModelTests.waitingClickEndsWithItsQuestion") { try waitingClickEndsWithItsQuestion() },
        Case("ListSelectionModelTests.longListsMeasureOnlyVisibleRows") { try longListsMeasureOnlyVisibleRows() },
        Case("ListSelectionModelTests.newFilterStartsAtTheTop") { try newFilterStartsAtTheTop() },
        Case("ListSelectionModelTests.commandClickRemovesTest") { try commandClickRemoves() },
        Case("ListSelectionModelTests.selectAllIgnoredTest") { try selectAllThroughResponder() },
        Case("ListSelectionModelTests.anchorScrolledAwayTest") { try anchorScrolledAway() },
        Case("ListSelectionModelTests.reverseShiftClampedTest") { try reverseShiftClamped() },
        Case("ListSelectionModelTests.rangeSkipsUnselectableRows") { try rangeSkipsUnselectableRows() },
        Case("ListSelectionModelTests.keyboardReversesOverExistingSelection") { try keyboardReversesOverExistingSelection() },
        Case("ListSelectionModelTests.keyboardWindowEdge") { try keyboardWindowEdge() },
        Case("ListSelectionModelTests.keyboardAfterUnselectableEndpoint") { try keyboardAfterUnselectableEndpoint() },
        Case("ListSelectionModelTests.keyboardAfterMouseRange") { try keyboardAfterMouseRange() },
        Case("ListSelectionModelTests.keyboardRange") { try keyboardRange() },
        Case("ListSelectionModelTests.multiSeededWalk") { try multiSeededWalk() },
        Case("ListSelectionModelTests.doubleClickAfterRemoval") { try doubleClickAfterRemoval() },
        Case("ListSelectionModelTests.placeholderIsAField") { try placeholderIsAField() },
        Case("ListSelectionModelTests.interruptedSelectionBatch") { try interruptedSelectionBatch() },
        Case("ListSelectionModelTests.invalidMode", fatalMessage: "ui-list: selection must be one or many, got both") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selection", "both", at: 10))
            }
        },
    ] + sectionCases

    private static let sectionCases: [Case] = [
        Case("ListSelectionModelTests.selectedRowBecomesSectionTest") { try selectedRowBecomesSection() },
        Case("ListSelectionModelTests.sectionPolicy") {
            for windowed in [false, true] {
                for policy in ["auto", "floating", "scrolling"] {
                    try AlertTests.withHost { host in
                        var batch: [UInt8] = [0]
                        batch += AlertTests.elem("ui-list", 10, in: 0)
                        if windowed {
                            batch += AlertTests.attr("window-start", "0", at: 10)
                            batch += AlertTests.attr("view-rows", "0", at: 10)
                        }
                        batch += AlertTests.attr("section-headers", policy, at: 10)
                        host.apply(batch)
                        let box = try require(host.node(10).view as? ListBox, "The policy fixture needs a list.")
                        let floats = policy == "floating" || (policy == "auto" && !windowed)
                        try check(box.table.floatsGroupRows == floats,
                                  "Section policy \(policy) was ignored (windowed = \(windowed)).")
                    }
                }
            }
        },
        Case("ListSelectionModelTests.headerLeavesWindowTest") { try headerLeavesWindow() },
        Case("ListSelectionModelTests.sectionSkipsRange") {
            try witness([("engineMany", 0), ("engineSetKind", 1), ("engineToggleSelected", 1),
                         ("engineInsertRow", 2), ("finish", 0), ("userSelect", 0), ("userShiftClick", 2)]) { run in
                try check(run.changes.map(\.node) == [102] && run.words == ["added"] && Array(run.box.selectedRows) == [0],
                          "A section header entered the Shift-click range.")
            }
        },
        Case("ListSelectionModelTests.placeholderArrivesAsSection") {
            try witness([("userSelectPlaceholder", 2), ("engineInsertRow", 2), ("engineSetKind", 2), ("finish", 0)]) { run in
                try check(run.events.isEmpty && run.selected == 0 && run.box.rowModel.pendingRow == nil,
                          "A placeholder that became a section header delivered selection.")
            }
        },
        Case("ListSelectionModelTests.invalidKind", fatalMessage: "ui-row: kind must be item or section, got other") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("kind", "other", at: 100))
            }
        },
    ]

    private struct Row: Equatable {
        let key: Int
        var wants = false
        var section = false

        var observed: ItfValue {
            .record(["key": .int(key), "wants": .bool(wants), "kind": .text(section ? "section" : "item")])
        }
    }

    private struct Table {
        var rows: [Row] = []
        var start = 0
        var total = 0

        var observed: ItfValue {
            .record(["rows": .list(rows.map(\.observed)), "start": .int(start), "total": .int(total)])
        }
    }

    @MainActor
    private final class Run {
        let host: Host
        let box: ListBox
        var held = Table()
        var next = Table()
        var selected: Int { box.table.selectedRowIndexes.first ?? -1 }
        var events: [QueuedEvent] { AlertTests.events }
        var changes: [QueuedEvent] { events.filter { $0.handler == 1 } }
        var words: [String] { changes.map { String(decoding: $0.payload, as: UTF8.self) } }
        /// The payloads the list received for gestures over several rows.
        var ranges: [String] {
            events.filter { $0.handler == 6 }.map { String(decoding: $0.payload, as: UTF8.self) }
        }
        var finished = true
        let sectionHeaders: String

        init(_ host: Host, sectionHeaders: String = "auto") throws {
            self.host = host
            self.sectionHeaders = sectionHeaders
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", 10, in: 0)
            batch += AlertTests.attr("window-start", "0", at: 10)
            batch += AlertTests.attr("view-rows", "0", at: 10)
            batch += AlertTests.attr("section-headers", sectionHeaders, at: 10)
            batch += Self.listen("deselect", 3, at: 10)
            host.apply(batch)
            box = try require(host.node(10).view as? ListBox, "No native list for model replay.")
        }

        static func listen(_ type: String, _ handler: UInt32, at id: UInt32,
                           kind: UInt8 = 0, policies: UInt32 = 0) -> [UInt8] {
            var bytes: [UInt8] = [11]
            Wire.putU32(&bytes, id)
            Wire.putU32(&bytes, handler)
            Wire.putStr(&bytes, type)
            bytes.append(kind)
            Wire.putU32(&bytes, policies)
            return bytes
        }

        private func id(_ key: Int) -> UInt32 { UInt32(key + 100) }

        /// Rows are in sight only once the list has a height.
        func giveHeight() {
            host.apply([0] + AlertTests.attr("height", "fixed:200", at: 10))
            box.window?.layoutIfNeeded()
        }

        func finish() throws {
            var batch: [UInt8] = [0]
            batch += AlertTests.attr("window-start", String(next.start), at: 10)
            batch += AlertTests.attr("view-rows", String(next.total), at: 10)
            for row in held.rows where !next.rows.contains(where: { $0.key == row.key }) {
                batch += AlertTests.remove(id(row.key))
            }
            // An ID removed and reinserted before finish can have moved to the end.
            let oldOrder = held.rows.filter { old in next.rows.contains(where: { $0.key == old.key }) }.map(\.key)
            let newOrder = next.rows.filter { row in held.rows.contains(where: { $0.key == row.key }) }.map(\.key)
            let shouldRebuild = oldOrder != newOrder || Array(next.rows.prefix(newOrder.count)).map(\.key) != newOrder
            if shouldRebuild {
                for key in oldOrder { batch += AlertTests.remove(id(key)) }
            }
            for row in next.rows {
                let node = id(row.key)
                if shouldRebuild || !oldOrder.contains(row.key) {
                    batch += AlertTests.elem("ui-row", node, in: 10)
                    batch += Self.listen("select", 1, at: node) + Self.listen("activate", 2, at: node)
                }
                batch += AlertTests.attr("selected", row.wants ? "true" : "false", at: node)
                batch += AlertTests.attr("kind", row.section ? "section" : "item", at: node)
            }
            host.apply(batch)
            held = next
            finished = true
            // Observe after the batch's viewport report and any arriving select have run.
            try MainLoop.wait { host.pending.posted == 0 }
        }

        func perform(_ action: String, _ value: Int, _ total: Int = 4) throws {
            AlertTests.events.removeAll()
            finished = false
            switch action {
            case "init": finished = true
            case "userSelect", "userSelectPlaceholder": box.select(row: value)
            case "engineMany":
                host.apply([0] + AlertTests.attr("selection", "many", at: 10) + Self.listen("window", 4, at: 10))
            case "engineTakesRanges":
                host.apply([0] + AlertTests.attr("selection", "many", at: 10) + Self.listen("select-range", 6, at: 10))
            case "engineHandlesSelectAll":
                host.apply([0] + Self.listen("select-all", 5, at: 10))
            case "userCommandClick": box.select(row: value, gesture: .command)
            case "userShiftClick": box.select(row: value, gesture: .shift)
            case "userSelectAll": box.table.selectAll(nil)
            case "rangeAsksWindow":
                if let range = box.rowModel.pendingRangeBounds {
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(box.rowModel.asked == RowWindow(start: range.lowerBound, count: range.count),
                              "The native list did not ask for the range window.")
                } else {
                    throw ItfProblem("No pending range to request.")
                }
            case "userDeselect": box.deselectAll()
            case "userActivate": box.activate(row: value)
            case "engineSetSelected":
                for index in next.rows.indices { next.rows[index].wants = next.rows[index].key == value }
            case "engineToggleSelected":
                if let row = next.rows.firstIndex(where: { $0.key == value }) { next.rows[row].wants.toggle() }
            case "engineSetKind":
                if let row = next.rows.firstIndex(where: { $0.key == value }) { next.rows[row].section.toggle() }
            case "scroll":
                box.scroll(toRow: value)
                box.table.layoutSubtreeIfNeeded()
            case "windowDropsRows":
                next.start += 1
                next.rows.removeFirst()
            case "engineInsertRow": next.rows.append(Row(key: value))
            case "engineRemoveRow": next.rows.removeAll { $0.key == value }
            case "engineWindow":
                next.start = value
                next.total = total
                next.rows = Array(next.rows.prefix(total - value))
            case "reload":
                next = held
                box.applyRowChange(.reloadAll, selecting: box.rowModel.selectedIndexes)
            case "finish": try finish()
            default: throw ItfProblem("Unknown selection action \(action).")
            }
        }

        var observed: ItfValue {
            let selectedEvents = changes.filter { $0.payload == Array("replaced".utf8) }
            let activatedEvents = events.filter { $0.handler == 2 }
            let deselections = events.filter { $0.handler == 3 }
            let eventCount = selectedEvents.count + activatedEvents.count + deselections.count
            let distinct = [selectedEvents, activatedEvents, deselections].filter { !$0.isEmpty }.count
            let nativeRows = box.rowModel.rows.map {
                Row(key: Int($0.id ?? 0) - 100, wants: box.selectionWord(for: $0) == "true", section: box.isSectionHeader($0))
            }
            let nativeHeld = Table(rows: nativeRows, start: box.rowModel.start, total: box.rowCount)
            let delivered = selectedEvents.first.map { Int($0.node) - 100 } ?? -1
            let nativeHighlights = box.selectedRows.map(ItfValue.int)
            let nativeChanges: [ItfValue] = changes.map {
                .record(["key": .int(Int($0.node) - 100), "kind": .text(String(decoding: $0.payload, as: UTF8.self))])
            }
            return .record([
                "held": nativeHeld.observed, "next": next.observed, "highlight": .int(box.selectedRows.last ?? -1),
                "mode": .text(box.allowsMultipleSelection ? "many" : "one"),
                "highlights": .list(nativeHighlights), "anchor": .int(box.rowModel.anchorRow ?? -1),
                "changes": .list(nativeChanges),
                "selectAllSent": .bool(events.contains { $0.handler == 5 }),
                "pending": .int(box.rowModel.pendingRow ?? -1), "selected": .int(delivered),
                "activated": .int(activatedEvents.first.map { Int($0.node) - 100 } ?? -1),
                "deselected": .bool(!deselections.isEmpty), "quietEvents": .int(eventCount - distinct),
                "finished": .bool(finished), "stopped": .bool(false),
                "floating": .int(box.floatingSectionIndex ?? -1),
                "floatsPolicy": .text(sectionHeaders),
                "selectWasHeld": .bool(delivered == -1 || nativeRows.contains { $0.key == delivered }),
            ])
        }
    }

    private static func witness(
        _ actions: [(String, Int)], _ verify: (Run) throws -> Void
    ) throws {
        try witness(actions.map { ($0.0, $0.1, 4) }, deferredWindow: true, verify)
    }

    private static func witness(
        _ actions: [(String, Int, Int)], deferredWindow: Bool = true, _ verify: (Run) throws -> Void
    ) throws {
        try AlertTests.withHost(deferredWindow: deferredWindow, nativeKeys: true) { host in
            let run = try Run(host)
            try run.perform("engineWindow", 0)
            try run.perform("engineInsertRow", 0)
            try run.perform("engineInsertRow", 1)
            try run.perform("engineSetSelected", 0)
            try run.perform("finish", 0)
            try check(run.selected == 0 && run.events.isEmpty, "Mount did not display selection quietly.")
            for (action, value, total) in actions { try run.perform(action, value, total) }
            try verify(run)
        }
    }

    private static func selectedRowBecomesSection() throws {
        try witness([("engineMany", 0), ("userSelect", 0), ("engineSetKind", 0), ("finish", 0)]) { run in
            try check(run.selected == -1 && run.box.rowModel.anchorRow == nil && run.events.isEmpty,
                      "Turning the selected row into a section did not silently clear its highlight and anchor.")
            let table = run.box.table
            try check(table.rowView(atRow: 0, makeIfNecessary: true)?.isGroupRowStyle == true
                      && !run.box.tableView(table, shouldSelectRow: 0),
                      "AppKit did not redraw the changed row as a section.")
            try run.perform("userSelect", 0)
            try check(run.events.isEmpty, "Selecting a section produced an event.")
            try run.perform("userActivate", 0)
            try check(run.events.isEmpty, "Activating a section produced an event.")
            try run.perform("engineSetKind", 0)
            try run.perform("finish", 0)
            try check(table.rowView(atRow: 0, makeIfNecessary: true)?.isGroupRowStyle == false
                      && run.selected == 0 && run.events.isEmpty,
                      "Returning to an item did not quietly restore app-owned selection.")
        }
        // Keep one selected item and one header that still asks for selection in One mode.
        try witness([("engineSetKind", 0), ("engineSetSelected", 1), ("finish", 0)]) { run in
            run.host.apply([0] + AlertTests.attr("selected", "true", at: 100))
            try check(run.selected == 1 && run.events.isEmpty, "A section affected the single-selection limit.")
        }
    }

    private static func headerLeavesWindow() throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            let run = try Run(host, sectionHeaders: "floating")
            try run.perform("engineWindow", 0, 96)
            try run.perform("engineInsertRow", 0)
            try run.perform("engineSetKind", 0)
            try run.perform("engineInsertRow", 1)
            try run.perform("finish", 0)
            host.apply([0] + AlertTests.elem("ui-text", 200, in: 100) + AlertTests.text("L", 201, in: 200))
            try run.perform("scroll", 12)
            try check(run.box.floatingSectionIndex == 0 && !run.box.visibleRowRange().contains(0),
                      "AppKit did not float the held section header above its original position.")
            var tree: [String] = []
            host.primaryWindow.tree(host.node(10), 0, &tree)
            try check(tree.first?.contains(" :floating \"L\"") == true, "The list dump lost the native floating header.")
            try run.perform("windowDropsRows", 0)
            try run.perform("finish", 0)
            var nativeFloating = false
            run.box.table.enumerateAvailableRowViews { view, _ in
                if view.isFloating { nativeFloating = true }
            }
            try check(!nativeFloating && run.box.floatingSectionIndex == nil && !run.box.isSectionHeader(at: 0)
                      && run.events.isEmpty, "A header continued to float after the engine replaced it with a placeholder.")
            try run.perform("scroll", 0)
            try check(run.box.table.view(atColumn: 0, row: 0, makeIfNecessary: true)?.identifier == ListBox.placeholderID,
                      "AppKit reused the departed header in the placeholder row.")
        }
    }

    private static func mouseClick(row index: Int, in run: Run, flags: NSEvent.ModifierFlags = []) throws {
        let table = run.box.table
        let rect = table.rect(ofRow: index)
        let point = table.convert(NSPoint(x: table.rect(ofColumn: 0).midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: flags, timestamp: 0,
                windowNumber: run.host.primaryWindow.window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0
            ), "Could not make a native mouse event.")
        }
        if flags.isEmpty { NSApp.postEvent(try event(.leftMouseUp), atStart: true) }
        table.mouseDown(with: try event(.leftMouseDown))
    }

    private static func reselectCancelsPendingPlaceholder() throws {
        for native in [false, true] {
            try witness([("userSelectPlaceholder", 2)]) { run in
                try check(run.box.rowModel.pendingRow == 2 && run.selected == 0,
                          "The placeholder must be pending while the app's highlight stays put.")
                if native { try mouseClick(row: 0, in: run) }
                else { try run.perform("userSelect", 0) }
                try check(run.box.rowModel.pendingRow == nil && run.events.isEmpty,
                          "Reselecting the highlight must cancel the pending request without another event.")
                try run.perform("engineInsertRow", 2)
                try run.perform("finish", 0)
                try check(run.selected == 0 && run.events.isEmpty,
                          "Loading the placeholder replaced or dispatched a cancelled selection.")
            }
        }
    }

    private static func nativeSelectionExposesAXRow() throws {
        try witness([(String, Int)]()) { run in
            let table = run.box.table
            // AppKit can return its private row objects through the AX array.
            // Read the NSArray without Swift's typed NSAccessibilityRow bridge.
            let selected = table.perform(NSSelectorFromString("accessibilitySelectedRows"))?.takeUnretainedValue() as? NSArray
            try check(selected?.count == 1 && run.selected == 0, "AppKit must expose one selected AX row.")
            let action = try require(table.doubleAction, "The table must have a native double action.")
            try check(table.clickedRow == -1, "A table with no click has no clicked row.")
            try check(table.sendAction(action, to: table.target) && run.events.isEmpty,
                      "The native double action must leave an empty click without activation.")
        }
    }

    private static func deferredSelectedRowDump(wrapped: Bool = false) throws {
        try AlertTests.withHost { host in
            let run = try Run(host)
            var template: [UInt8] = [1, 0]
            if wrapped {
                Wire.putStr(&template, "")
                Wire.putStr(&template, "ui-tooltip")
                template += [0, 0, 1, 1, 0]
            }
            Wire.putStr(&template, "")
            Wire.putStr(&template, "ui-row")
            let attributeHole: [UInt8] = wrapped ? [2, 1, 1, 0, 0] : [2, 0, 0]
            template += [0, 0, 0, 2] + attributeHole
            Wire.putStr(&template, "")
            Wire.putStr(&template, "selected")
            template += attributeHole
            Wire.putStr(&template, "")
            Wire.putStr(&template, "kind")
            var batch: [UInt8] = [0, 7]
            Wire.putU32(&batch, 1)
            Wire.putU32(&batch, UInt32(template.count))
            batch += template
            batch += AlertTests.attr("window-start", "79", at: 10)
            batch += AlertTests.attr("view-rows", "100", at: 10)
            batch.append(1)
            for field: UInt32 in [100, 10, 0, 1] { Wire.putU32(&batch, field) }
            batch.append(1)
            Wire.putStr(&batch, "true")
            batch.append(1)
            Wire.putStr(&batch, "item")
            host.apply(batch)

            let row = host.node(100)
            try check(run.selected == 79 && row.lazy != nil && row.view == nil,
                      "The selected row must be held off screen in its template.")
            if wrapped {
                for (index, word, selected) in [(1, "section", -1), (1, "item", 79), (0, "false", -1), (0, "true", 79)] {
                    var patch: [UInt8] = [0, 3]
                    Wire.putU32(&patch, 100)
                    patch += [UInt8(index), 1]
                    Wire.putStr(&patch, word)
                    host.apply(patch)
                    try check(run.selected == selected && row.lazy != nil && row.view == nil && run.events.isEmpty,
                              "A wrapped row state patch must update selection without realizing the row or sending an event.")
                }
                return
            }
            var tree: [String] = []
            host.primaryWindow.tree(row, 0, &tree)
            try check(tree == ["(row :selected #t)"], "The deferred row dump lost the selection hole.")

            @MainActor
            func setKind(_ word: String) {
                var patch: [UInt8] = [0, 3]
                Wire.putU32(&patch, 100)
                patch += [1, 1]
                Wire.putStr(&patch, word)
                host.apply(patch)
            }

            setKind("section")
            tree.removeAll()
            host.primaryWindow.tree(row, 0, &tree)
            try check(run.selected == -1 && row.lazy != nil && row.view == nil && run.events.isEmpty
                      && tree == ["(row :section #t)"],
                      "Changing the deferred kind did not clear selection and update the dump without realizing the row.")
            setKind("item")
            try check(run.selected == 79 && row.lazy != nil, "Restoring a deferred item lost its app-owned selection.")

            let made = host.primaryWindow.work.rowMaterialize
            let missing = host.locate([LocPart(kind: "list-row", text: "No such row")])
            try check(missing.nodes.isEmpty && row.lazy != nil && host.primaryWindow.work.rowMaterialize == made,
                      "A spec made rows that its step does not name.")
            let located = host.locate([LocPart(kind: "list-row#", text: "80")])
            try check(located.nodes.first === row && row.lazy == nil && row.view == nil,
                      "The spec locator should materialize the row without realizing it.")
            tree.removeAll()
            host.primaryWindow.tree(row, 0, &tree)
            try check(tree == ["(row :selected #t)"], "The materialized row dump lost its selected attribute.")
        }
    }

    private static func enterPrefersHandledNativeActivation() throws {
        try witness([(String, Int, Int)](), deferredWindow: false) { run in
            let shortcut: UInt32 = 20
            run.host.apply([0] + AlertTests.elem("ui-shortcut", shortcut, in: 0)
                           + AlertTests.attr("keymap-down", "pa-----5:Enter", at: shortcut)
                           + Run.listen("keydown", 4, at: shortcut, kind: 4, policies: 16))
            let owner = run.host.primaryWindow
            let window = owner.window
            try check(window.makeFirstResponder(run.box.table), "Could not focus the native table.")
            try check(window.firstResponder === run.box.table, "The table did not become the first responder.")

            @MainActor
            func press(_ code: UInt16, expectedHandler: UInt32) throws {
                AlertTests.events.removeAll()
                let characters = code == 36 ? "\r" : "\u{3}"
                let event = try require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                ), "Could not make a native Enter event.")
                if run.host.key(event) != nil { window.sendEvent(event) }
                try check(run.events.map(\.handler) == [expectedHandler],
                          "Enter went to the wrong handler.")
            }

            for code: UInt16 in [36, 76] { try press(code, expectedHandler: 2) }
            run.host.node(100).listeners["activate"] = nil
            for code: UInt16 in [36, 76] { try press(code, expectedHandler: 4) }
        }
    }

    private static func seededWalk() throws {
        try witness([(String, Int)]()) { run in
            var seed: UInt64 = 1
            var current = 0
            for _ in 0..<120 {
                seed = seed &* 6364136223846793005 &+ 1
                let candidate = Int(seed >> 32) % 2
                try run.perform("userSelect", candidate)
                try check(run.selected == current && run.events.count == (candidate == current ? 0 : 1),
                          "Selection changed before the app answered or echoed.")
                if seed.isMultiple(of: 3) { continue }
                try run.perform("engineSetSelected", candidate)
                try run.perform("finish", 0)
                current = candidate
                try check(run.selected == current && run.events.isEmpty, "The engine answer echoed or failed to display.")
            }
        }
    }

    private static func commandClickPlaceholder() throws {
        // The placeholder itself cannot tell whether the app has selected
        // this key. Decide which change to request from the arriving row.
        for selected in [false, true] {
            try witness([("engineMany", 0), ("userCommandClick", 2)]) { run in
                try check(run.changes.isEmpty && run.box.rowModel.pendingRow == 2,
                          "Command-click guessed the selection of a missing row.")
                try run.perform("engineInsertRow", 2)
                if selected { try run.perform("engineToggleSelected", 2) }
                try run.perform("finish", 0)
                try check(run.changes.map(\.node) == [102] && run.words == [selected ? "removed" : "added"],
                          "Command-click did not toggle the arriving row's selection.")
                try check(run.box.rowModel.anchorRow == 2 && run.box.selectedRows.contains(2) == selected,
                          "The deferred Command-click moved the highlight or lost the anchor.")
            }
        }
        try witness([("engineMany", 0), ("userCommandClick", 2), ("engineInsertRow", 2),
                     ("engineSetSelected", 2), ("finish", 0)]) { run in
            try check(run.events.filter { $0.handler != 4 }.map(\.handler) == [3] && run.selected == 2,
                      "Command-click on the only arriving highlight did not request deselection.")
        }
    }

    /// Canary: a range by position costs one event and asks for no rows, at any size.
    private static func rangeByPositionIsOneEvent() throws {
        for last in [1_000, 30_000, 900_000] {
            try witness([("engineMany", 0, 1_000_000), ("engineTakesRanges", 0, 1_000_000), ("engineWindow", 0, 1_000_000),
                         ("finish", 0, 1_000_000), ("userSelect", 0, 1_000_000)]) { run in
                try run.perform("userShiftClick", last, 1_000_000)
                try check(run.events.filter { $0.handler != 4 }.map(\.handler) == [6]
                          && run.ranges == ["1000000\nadded 1 \(last)"],
                          "Selecting \(last) rows took more than one event.")
                try check(run.box.rowModel.pendingRangeBounds == nil, "Selecting \(last) rows asked the engine to draw them.")
            }
        }
    }

    /// Accessibility and drags hand the list a whole new set of rows.
    private static func nativeSelectionByPosition() throws {
        try witness([("engineMany", 0), ("engineTakesRanges", 0), ("engineInsertRow", 2), ("engineInsertRow", 3),
                     ("engineToggleSelected", 1), ("finish", 0)]) { run in
            run.box.table.selectRowIndexes([0, 2, 3], byExtendingSelection: false)
            try check(run.ranges == ["4\nadded 2 2\nremoved 1 1"] && run.changes.isEmpty,
                      "A native change of several rows was not a single event.")
            try check(Array(run.box.selectedRows) == [0, 1], "The list displayed the change before the app accepted it.")
        }
    }

    /// Scrolling away takes the clicked row's page. Its place still anchors a
    /// range until the positions mean other rows.
    private static func anchorOutlivesItsPage() throws {
        let away: [(String, Int, Int)] = [("engineMany", 0, 5_000), ("engineTakesRanges", 0, 5_000),
                                          ("engineWindow", 0, 5_000), ("finish", 0, 5_000), ("userSelect", 1, 5_000),
                                          ("engineRemoveRow", 0, 5_000), ("engineRemoveRow", 1, 5_000),
                                          ("engineWindow", 2_000, 5_000), ("engineInsertRow", 2, 5_000),
                                          ("finish", 0, 5_000)]
        try witness(away) { run in
            try run.perform("userShiftClick", 3_000, 5_000)
            try check(run.ranges == ["5000\nadded 1 3000"], "The range lost the end that scrolled away.")
        }
        // The row comes back as a new node, in the same place.
        try witness(away + [("engineRemoveRow", 2, 5_000), ("engineWindow", 1, 5_000), ("engineInsertRow", 1, 5_000),
                            ("finish", 0, 5_000)]) { run in
            try run.perform("userShiftClick", 3_000, 5_000)
            try check(run.ranges == ["5000\nadded 1 3000"], "The range lost an end that came back.")
        }
        let changes: [(String, [UInt8])] = [
            ("question", AlertTests.elem("ui-list-question", 90, in: 10)),
            ("filter", AlertTests.attr("filter", "a", at: 10)),
            ("total", AlertTests.attr("view-rows", "5001", at: 10)),
        ]
        for (name, change) in changes {
            try witness(away) { run in
                run.host.apply([0] + AlertTests.attr("filter", "", at: 10))
                run.host.apply([0] + change)
                try check(run.box.rowModel.anchorRow == nil, "A new \(name) kept an anchor to another row.")
                try run.perform("userShiftClick", 3_000, 5_000)
                try check(run.ranges.isEmpty, "A new \(name) selected a range from another row.")
            }
        }
    }

    /// A click on a row that has yet to load names a position. A new question
    /// or filter puts another row there.
    private static func waitingClickEndsWithItsQuestion() throws {
        for change in [AlertTests.elem("ui-list-question", 90, in: 10), AlertTests.attr("filter", "a", at: 10)] {
            try witness([("engineWindow", 0, 1_000), ("finish", 0, 1_000)]) { run in
                run.host.apply([0] + AlertTests.attr("filter", "", at: 10))
                try run.perform("userSelectPlaceholder", 500, 1_000)
                try check(run.box.rowModel.pendingRow == 500, "The click did not wait for its row.")
                run.host.apply([0] + change)
                try check(run.box.rowModel.pendingRow == nil, "The click outlived the rows it was made in.")
            }
        }
    }

    /// Canary: automatic row heights must not visit the rows out of sight.
    private static func longListsMeasureOnlyVisibleRows() throws {
        for total in [1_000, 30_000, 1_000_000] {
            try witness([("engineWindow", 0, total), ("finish", 0, total)]) { run in
                try check(!run.box.responds(to: #selector(NSTableViewDelegate.tableView(_:heightOfRow:))),
                          "A height for every row is a pass over the list.")
                run.giveHeight()
                try run.perform("scroll", total - 1)
                try check(run.box.rowViewRequests < 400, "\(total) rows asked for \(run.box.rowViewRequests) row views.")
                let row = run.box.visibleRowRange().lowerBound
                let view = run.box.table.view(atColumn: 0, row: row, makeIfNecessary: true)
                try check(view?.accessibilityLabel() == "Loading", "A row that has yet to load has no accessibility label.")
            }
        }
    }

    private static func newFilterStartsAtTheTop() throws {
        try witness([("engineWindow", 0, 1_000), ("finish", 0, 1_000)]) { run in
            @MainActor func first() -> Int { run.box.table.rows(in: run.box.table.visibleRect).location }
            run.host.apply([0] + AlertTests.attr("filter", "", at: 10))
            run.giveHeight()
            try run.perform("scroll", 900)
            // Rows change height when they load, so compare the row at the top.
            @MainActor func place() -> [CGFloat] {
                [CGFloat(first()), run.box.contentView.bounds.minY - run.box.table.rect(ofRow: first()).minY]
            }
            let before = place()
            try check(before[0] == 900, "The list did not scroll.")
            run.host.apply([0] + AlertTests.attr("filter", "", at: 10) + AlertTests.attr("view-rows", "999", at: 10))
            try check(place() == before, "A change without a new search scrolled from \(before) to \(place()).")
            run.host.apply([0] + AlertTests.elem("ui-list-question", 90, in: 10))
            try check(place() == before, "A new question or version scrolled from \(before) to \(place()) without a new filter.")
            // The user is typing elsewhere, with a row selected.
            run.host.apply([0] + AlertTests.attr("selected", "false", at: 100) + AlertTests.attr("selected", "true", at: 101))
            let window = run.host.primaryWindow.window
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
            window.contentView?.addSubview(field)
            defer { field.removeFromSuperview() }
            try check(window.makeFirstResponder(field), "Could not focus the search field.")
            let responder = window.firstResponder
            AlertTests.events.removeAll()
            run.host.apply([0] + AlertTests.attr("filter", "a", at: 10) + AlertTests.attr("view-rows", "950", at: 10))
            try check(first() == 0, "A new filter did not start at the top.")
            try check(window.firstResponder === responder, "Going to the top took the keyboard focus.")
            try check(Array(run.box.selectedRows) == [1] && run.events.allSatisfy { $0.handler == 4 },
                      "Going to the top changed the selection.")
        }
    }

    private static func shiftPastWindow() throws {
        try witness([("engineMany", 0), ("userSelect", 0), ("userShiftClick", 2), ("rangeAsksWindow", 0)]) { run in
            try check(run.box.rowModel.pendingRangeBounds == 0...2 && run.changes.isEmpty,
                      "The range ran before its requested window arrived.")
            // A newer click invalidates the already requested window.
            try run.perform("userShiftClick", 3)
            try check(run.box.rowModel.pendingRangeBounds == 0...3, "The first range was not superseded.")
            try run.perform("engineInsertRow", 2)
            try run.perform("finish", 0)
            try check(run.changes.isEmpty, "The old window delivered the superseded range.")
            try run.perform("engineInsertRow", 3)
            try run.perform("finish", 0)
            try check(run.changes.map(\.node) == [101, 102, 103] && run.words == ["added", "added", "added"],
                      "The complete range did not add only the rows the app did not already select.")
            try check(run.selected == 0 && run.box.rowModel.pendingRangeBounds == nil,
                      "The list displayed the range before the app accepted it.")
        }
    }

    private static func commandClickRemoves() throws {
        try witness([("engineMany", 0), ("engineToggleSelected", 1), ("finish", 0)]) { run in
            try mouseClick(row: 0, in: run, flags: .command)
            try check(run.changes.map(\.node) == [100] && run.words == ["removed"] && Array(run.box.selectedRows) == [0, 1],
                      "Native Command-click removed more than one row or mutated the app's highlight.")
            try run.perform("engineToggleSelected", 0)
            try run.perform("finish", 0)
            try check(Array(run.box.selectedRows) == [1], "The list did not display the app's removal.")
            try mouseClick(row: 0, in: run, flags: .command)
            try check(run.changes.map(\.node) == [100] && run.words == ["added"],
                      "Native Command-click emitted a replacement instead of an addition.")
        }
    }

    private static func selectAllThroughResponder() throws {
        try witness([("engineMany", 0, 4)], deferredWindow: false) { run in
            let window = run.host.primaryWindow.window
            try check(window.makeFirstResponder(run.box.table), "Could not focus the native table.")
            let action = #selector(NSText.selectAll(_:))
            let item = NSMenuItem(title: "Select All", action: action, keyEquivalent: "a")
            try check(!run.box.table.validateUserInterfaceItem(item), "Ignored Select All was enabled in Edit.")
            try check(window.firstResponder?.tryToPerform(action, with: item) == true,
                      "Select All did not travel through the native responder.")
            try check(run.events.isEmpty && Array(run.box.selectedRows) == [0], "Ignored Select All changed the selection.")
            try run.perform("engineHandlesSelectAll", 0)
            try run.perform("engineWindow", 0, 0)
            try run.perform("finish", 0)
            try check(run.box.table.validateUserInterfaceItem(item), "Edit disabled Select All for the empty list.")
            try check(window.firstResponder?.tryToPerform(action, with: item) == true,
                      "Select All did not reach the empty list responder.")
            try check(run.events.map(\.handler) == [5] && run.box.selectedRows.isEmpty,
                      "The empty list did not emit exactly one Select All event.")
        }
    }

    private static func anchorScrolledAway() throws {
        try witness([("engineMany", 0), ("userSelect", 0), ("windowDropsRows", 0), ("finish", 0)]) { run in
            try check(run.box.rowModel.anchorRow == nil && run.box.selectedRows.isEmpty,
                      "An off-window row kept its native anchor or highlight.")
            try mouseClick(row: 1, in: run, flags: .shift)
            try check(run.changes.map(\.node) == [101] && run.words == ["replaced"],
                      "Native Shift-click used a stale anchor instead of replacing.")
            try run.perform("engineWindow", 0)
            run.next.rows = [Row(key: 0, wants: true), Row(key: 1)]
            try run.perform("finish", 0)
            try check(Array(run.box.selectedRows) == [0], "An incoming window lost the app's stored selection.")
        }
    }

    private static func reverseShiftClamped() throws {
        try AlertTests.withHost { host in
            let run = try Run(host)
            try run.perform("engineMany", 0)
            try run.perform("engineWindow", 20_000, 30_000)
            try run.perform("engineInsertRow", 0)
            try run.perform("finish", 0)
            try run.perform("userSelect", 20_000)
            try run.perform("userShiftClick", 1)
            try check(run.box.rowModel.pendingRangeBounds == 1...10_000, "The reverse range was not capped at the clicked end.")
            try run.perform("rangeAsksWindow", 0)
        }
    }

    private static func rangeSkipsUnselectableRows() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("finish", 0), ("userSelect", 0)]) { run in
            run.host.node(101).listeners["select"] = nil
            try run.perform("userShiftClick", 2)
            try check(run.changes.map(\.node) == [102] && run.words == ["added"],
                      "Shift-click offered selection to a nonselectable row inside its range.")
            run.host.node(100).listeners["select"] = nil
            try run.perform("userShiftClick", 2)
            try check(run.changes.map(\.node) == [102] && run.words == ["replaced"],
                      "A row that lost its select listener remained the range anchor.")
        }
    }

    private static func keyboardReversesOverExistingSelection() throws {
        try witness([("engineMany", 0, 4), ("engineInsertRow", 2, 4), ("finish", 0, 4)],
                    deferredWindow: false) { run in
            try mouseClick(row: 2, in: run, flags: .command)
            try run.perform("engineToggleSelected", 2)
            try run.perform("finish", 0)
            _ = run.host.press("shift+ArrowUp")
            try check(run.words == ["added"], "The first key did not add row 1.")
            try run.perform("engineToggleSelected", 1)
            try run.perform("finish", 0)
            _ = run.host.press("shift+ArrowUp")
            _ = run.host.press("shift+ArrowDown")
            try check(run.changes.isEmpty, "Reversing the range removed a pre-existing highlight.")
            _ = run.host.press("shift+ArrowDown")
            try check(run.changes.map(\.node) == [101] && run.words == ["removed"],
                      "Reversing the range did not remove its own addition.")
        }
    }

    private static func keyboardWindowEdge() throws {
        try witness([("engineMany", 0, 4), ("engineSetSelected", 1, 4), ("finish", 0, 4)],
                    deferredWindow: false) { run in
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus windowed rows.")
            _ = run.host.press("shift+ArrowDown")
            try check(run.box.rowModel.pendingRangeBounds == 1...2, "The requested window lost the anchor.")
            try run.perform("rangeAsksWindow", 0)
            try run.perform("engineWindow", 1)
            try run.perform("engineRemoveRow", 0)
            try run.perform("engineInsertRow", 2)
            try run.perform("finish", 0)
            try check(run.changes.map(\.node) == [102] && run.words == ["added"], "The arrived row was not added.")
            try run.perform("engineToggleSelected", 2)
            try run.perform("finish", 0)
            _ = run.host.press("shift+ArrowUp")
            try check(run.changes.map(\.node) == [102] && run.words == ["removed"],
                      "Reversing the key at a window edge did not release the added row.")
        }
    }

    private static func keyboardAfterUnselectableEndpoint() throws {
        try witness([("engineMany", 0, 4), ("userSelect", 0, 4), ("userShiftClick", 2, 4)],
                    deferredWindow: false) { run in
            // The last placeholder resolves to a heading without a select handler.
            run.host.apply([0] + AlertTests.elem("ui-row", 102, in: 10))
            try MainLoop.wait { run.host.pending.posted == 0 }
            try check(run.changes.map(\.node) == [101] && run.words == ["added"],
                      "A deferred range did not stop at the last selectable row.")
            run.host.apply([0] + AlertTests.attr("selected", "true", at: 101))
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the table.")
            AlertTests.events.removeAll()
            _ = run.host.press("shift+Space")
            try check(run.changes.map(\.node) == [101] && run.words == ["removed"],
                      "An unselectable endpoint took the keyboard lead from the preceding row.")
        }
    }

    private static func keyboardAfterMouseRange() throws {
        try witness([("engineMany", 0, 4), ("engineInsertRow", 2, 4), ("finish", 0, 4)],
                    deferredWindow: false) { run in
            try run.perform("userSelect", 0)
            try mouseClick(row: 2, in: run, flags: .shift)
            try run.perform("engineToggleSelected", 1)
            try run.perform("engineToggleSelected", 2)
            try run.perform("finish", 0)
            _ = run.host.press("shift+Space")
            try check(run.changes.map(\.node) == [102] && run.words == ["removed"],
                      "Shift-Space toggled the anchor instead of the mouse endpoint.")
        }
    }

    private static func keyboardRange() throws {
        try witness([("engineMany", 0, 4), ("engineInsertRow", 2, 4), ("engineInsertRow", 3, 4),
                     ("finish", 0, 4)], deferredWindow: false) { run in
            let window = run.host.primaryWindow.window
            try check(window.makeFirstResponder(run.box.table), "Could not focus the multi-select list.")
            run.host.node(101).listeners["select"] = nil

            @MainActor
            func press(_ chord: String, _ index: Int, _ word: String) throws {
                AlertTests.events.removeAll()
                if case .failed(let message) = run.host.press(chord) { throw ItfProblem(message) }
                try check(run.changes.map(\.node) == [UInt32(100 + index)] && run.words == [word],
                          "The keyboard lead sent the wrong delta for \(chord).")
                try check(run.box.selectedRows.contains(index) == (word == "removed"),
                          "The key changed the app's highlight before the engine replied.")
                try run.perform("engineToggleSelected", index)
                try run.perform("finish", 0)
            }
            try press("shift+ArrowDown", 2, "added")
            try press("shift+ArrowDown", 3, "added")
            try press("shift+ArrowUp", 3, "removed")
            try press("shift+Space", 2, "removed")
            try press("shift+ArrowDown", 3, "added")
            try check(Array(run.box.selectedRows) == [0, 3], "The keyboard could not select disjoint rows.")
        }
    }

    private static func multiSeededWalk() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            var seed: UInt64 = 11
            var anchor: Int?
            var held: Set<Int> = [0]
            for _ in 0..<120 {
                seed = seed &* 6364136223846793005 &+ 1
                let index = Int(seed >> 32) % 4
                let known = held
                let previousAnchor = anchor
                let action = ["userSelect", "userCommandClick", "userShiftClick"][Int(seed % 3)]
                try run.perform(action, index)
                switch action {
                case "userCommandClick":
                    anchor = index
                    if held.contains(index) { held.remove(index) } else { held.insert(index) }
                case "userShiftClick" where anchor != nil:
                    let start = anchor ?? index
                    held.formUnion(min(start, index)...max(start, index))
                default:
                    anchor = index
                    held = [index]
                }
                let replaced = action == "userSelect" || (action == "userShiftClick" && previousAnchor == nil)
                let expected = replaced ? ["replaced"] : held.isEmpty ? []
                    : known.subtracting(held).sorted().map { _ in "removed" }
                      + held.subtracting(known).sorted().map { _ in "added" }
                try check(run.words == expected && Set(run.box.selectedRows) == known,
                          "Unexpected diff or optimistic highlight during seeded selection.")
                if held.isEmpty { try check(run.events.map(\.handler) == [3], "Empty selection did not send deselect.") }
                if seed.isMultiple(of: 7) { held = known; continue }
                for index in run.next.rows.indices { run.next.rows[index].wants = held.contains(index) }
                try run.perform("finish", 0)
                try check(Set(run.box.selectedRows) == held && run.changes.isEmpty, "Applying the diff echoed a turn.")
            }
        }
    }

    private static var removedRowReply: RocList?

    /// Selection on the second row removes a row in the same turn.
    private static func withRemoval(_ removed: UInt32, selected: Int, _ verify: (Run) throws -> Void) throws {
        let reply = RocList.ownedBytes([0] + AlertTests.remove(removed))
        removedRowReply = reply
        defer {
            removedRowReply = nil
            reply.releaseBytes()
        }
        var stub = HostSplitTests.mountStub()
        stub.eventCommands = { node, handler, _, out in
            if node == 101 && handler == 1 {
                MainActor.assumeIsolated { out.pointee = ListSelectionModelTests.removedRowReply ?? RocList() }
            }
        }
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                AlertTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        let host = HostSplitTests.makeHost(deferredWindow: false)
        defer {
            host.stop()
            stub.keys.releaseBytes()
            AlertTests.events.removeAll()
        }
        host.start()
        let run = try Run(host)
        try run.perform("engineMany", 0)
        try run.perform("engineWindow", 0)
        for index in 0..<4 { try run.perform("engineInsertRow", index) }
        try run.perform("engineSetSelected", selected)
        try run.perform("finish", 0)
        AlertTests.events.removeAll()
        try verify(run)
    }

    private static func interruptedSelectionBatch() throws {
        try withRemoval(102, selected: 0) { run in
            try run.perform("userSelect", 0)
            try run.perform("userShiftClick", 3)
            try check(run.changes.map(\.node) == [101, 103] && run.words == ["added", "added"],
                      "A removed row received a stale selection or interrupted the remaining live row.")
        }
    }

    private static func doubleClickAfterRemoval() throws {
        for removed: UInt32 in [101, 100] {
            try withRemoval(removed, selected: 1) { run in
                let table = run.box.table
                let point = NSPoint(x: table.rect(ofColumn: 0).midX, y: table.rect(ofRow: 1).midY)
                let event = try require(NSEvent.mouseEvent(
                    with: .leftMouseDown, location: table.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: run.host.primaryWindow.window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 2, pressure: 0
                ), "Could not make a double-click.")
                table.mouseDown(with: event)
                let activated = run.events.filter { $0.handler == 2 }.map(\.node)
                try check(run.changes.map(\.node) == [101] && run.words == ["replaced"],
                          "The double-click did not enter the selection handler.")
                try check(activated == (removed == 101 ? [] : [101]),
                          "Activation followed the old position instead of the double-clicked row.")
            }
        }
    }

    private static func placeholderIsAField() throws {
        try witness([("engineMany", 0), ("userCommandClick", 2)]) { run in
            // A caret field listens to a different event with the same name.
            run.host.apply([0] + AlertTests.elem("ui-text-field", 102, in: 10)
                           + Run.listen("select", 9, at: 102))
            try MainLoop.wait { run.host.pending.posted == 0 }
            try check(run.box.rowModel.pendingRow == nil && run.box.rowModel.node(at: 2)?.id == 102,
                      "The pending intent did not resolve when the field arrived.")
            try check(!run.events.contains { $0.handler == 9 } && run.box.rowModel.anchorRow == nil,
                      "A field's text selection handler received a row selection.")
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try AlertTests.withHost { host in
            let run = try Run(host)
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let state) = envelope["state"] else {
                    throw ItfProblem("Missing list selection state.")
                }
                // The model also keeps the user's proposal to check the emitted diff.
                let expected = ItfValue.record(state.filter { ![
                    "pendingRange", "rangeAsked", "proposed", "replacement", "handlesSelectAll", "scrollRow",
                ].contains($0.key) })
                do {
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                                   problem: "Swift stopped during \(step.action)", expected: expected.description,
                                                   observed: run.observed, stopped: true).description))
                    let value = step.picks["index"]?.int ?? step.picks["key"]?.int ?? step.picks["start"]?.int ?? 0
                    try run.perform(step.action, value, step.picks["total"]?.int ?? 4)
                    try check(run.observed == expected, "Selection differs after \(step.action).")
                    if case .record(let range) = state["pendingRange"],
                       let low = range["low"]?.int, let high = range["high"]?.int {
                        let bounds = low == -1 ? nil : low...high
                        try check(run.box.rowModel.pendingRangeBounds == bounds, "Pending range differs after \(step.action).")
                    }
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                        expected: expected.description, observed: run.observed)
                }
            }
        }
        return trace.states.count - 1
    }
}
