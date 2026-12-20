import AppKit

@MainActor
enum ListSelectionModelTests {
    static let model = "list_selection"
    static let cases = [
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
        Case("ListSelectionModelTests.appRefusesSelectTest") {
            try witness([("userSelect", 1)]) { run in
                try check(run.selected == 0 && run.events.map(\.node) == [101], "The refused selection changed the highlight.")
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
    ]

    private struct Row: Equatable {
        let key: Int
        var wants = false

        var observed: ItfValue { .record(["key": .int(key), "wants": .bool(wants)]) }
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
        var finished = true

        init(_ host: Host) throws {
            self.host = host
            host.apply([0] + AlertTests.elem("ui-list", 10, in: 0)
                       + AlertTests.attr("window-start", "0", at: 10)
                       + AlertTests.attr("view-rows", "0", at: 10) + Self.listen("deselect", 3, at: 10))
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
            }
            host.apply(batch)
            held = next
            finished = true
            // Observe after the batch's viewport report and any arriving select have run.
            try ServiceTableTests.wait { host.pending.posted == 0 }
        }

        func perform(_ action: String, _ value: Int, _ total: Int = 4) throws {
            AlertTests.events.removeAll()
            finished = false
            switch action {
            case "init": finished = true
            case "userSelect", "userSelectPlaceholder": box.select(row: value)
            case "userDeselect": box.deselectAll()
            case "userActivate": box.activate(row: value)
            case "engineSetSelected":
                for index in next.rows.indices { next.rows[index].wants = next.rows[index].key == value }
            case "engineInsertRow": next.rows.append(Row(key: value))
            case "engineRemoveRow": next.rows.removeAll { $0.key == value }
            case "engineWindow":
                next.start = value
                next.total = total
                next.rows = Array(next.rows.prefix(total - value))
            case "reload":
                next = held
                box.applyRowChange(.reloadAll, selecting: box.rowModel.selectedIndex)
            case "finish": try finish()
            default: throw ItfProblem("Unknown selection action \(action).")
            }
        }

        var observed: ItfValue {
            let selectedEvents = events.filter { $0.handler == 1 }
            let activatedEvents = events.filter { $0.handler == 2 }
            let deselections = events.filter { $0.handler == 3 }
            let eventCount = selectedEvents.count + activatedEvents.count + deselections.count
            let distinct = [selectedEvents, activatedEvents, deselections].filter { !$0.isEmpty }.count
            let nativeRows = box.rowModel.rows.map {
                Row(key: Int($0.id ?? 0) - 100, wants: box.selectionWord(for: $0) == "true")
            }
            let nativeHeld = Table(rows: nativeRows, start: box.rowModel.start, total: box.rowCount)
            let delivered = selectedEvents.first.map { Int($0.node) - 100 } ?? -1
            return .record([
                "held": nativeHeld.observed, "next": next.observed, "highlight": .int(selected),
                "pending": .int(box.rowModel.pendingRow ?? -1), "selected": .int(delivered),
                "activated": .int(activatedEvents.first.map { Int($0.node) - 100 } ?? -1),
                "deselected": .bool(!deselections.isEmpty), "quietEvents": .int(eventCount - distinct),
                "finished": .bool(finished), "stopped": .bool(false),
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

    private static func mouseClick(row index: Int, in run: Run) throws {
        let table = run.box.table
        let rect = table.rect(ofRow: index)
        let point = table.convert(NSPoint(x: table.rect(ofColumn: 0).midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: run.host.primaryWindow.window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 0
            ), "Could not make a native mouse event.")
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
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

    private static func deferredSelectedRowDump() throws {
        try AlertTests.withHost { host in
            let run = try Run(host)
            var template: [UInt8] = [1, 0]
            Wire.putStr(&template, "")
            Wire.putStr(&template, "ui-row")
            template += [0, 0, 0, 1, 2, 0, 0]
            Wire.putStr(&template, "")
            Wire.putStr(&template, "selected")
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
            host.apply(batch)

            let row = host.node(100)
            try check(run.selected == 79 && row.lazy != nil && row.view == nil,
                      "The selected row must be held off screen in its template.")
            var tree: [String] = []
            host.primaryWindow.tree(row, 0, &tree)
            try check(tree == ["(row :selected #t)"], "The deferred row dump lost the selection hole.")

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

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try AlertTests.withHost { host in
            let run = try Run(host)
            for index in trace.states.indices {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let state) = envelope["state"] else {
                    throw ItfProblem("Missing list selection state.")
                }
                let expected = ItfValue.record(state)
                do {
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                                   problem: "Swift stopped during \(step.action)", expected: expected.description,
                                                   observed: run.observed, stopped: true).description))
                    let value = step.picks["index"]?.int ?? step.picks["key"]?.int ?? step.picks["start"]?.int ?? 0
                    try run.perform(step.action, value, step.picks["total"]?.int ?? 4)
                    try check(run.observed == expected, "Selection differs after \(step.action).")
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                        expected: expected.description, observed: run.observed)
                }
            }
        }
        return trace.states.count - 1
    }
}
