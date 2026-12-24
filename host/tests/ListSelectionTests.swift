import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum ListSelectionTests {
    static let cases: [Case] = [
        Case("ListSelectionTests.selectThenFilterTest") {
            try witness([("userSelect", 1), ("engineSetSelected", 1), ("finish", 0),
                         ("engineRemoveRow", 1), ("engineInsertRow", 2), ("finish", 0)]) { run in
                try check(run.selected == -1 && run.events.isEmpty, "A filter selected the replacement row.")
            }
        },
        Case("ListSelectionTests.selectPlaceholderThenWindowTest") {
            try witness([("userSelectPlaceholder", 2), ("engineWindow", 2), ("engineRemoveRow", 0),
                         ("engineRemoveRow", 1), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
                try check(run.selected == -1 && run.events.map(\.node) == [102] && run.box.rowModel.pendingRow == nil,
                          "The placeholder did not deliver once when its held row arrived.")
            }
        },
        Case("ListSelectionTests.appRefusesSelectTest") {
            try witness([("userSelect", 1)]) { run in
                try check(run.selected == 0 && run.changes.map(\.node) == [101],
                          "A refused selection changed the highlight.")
                try run.perform("userDeselect", 0)
                try check(run.selected == 0 && run.events.map(\.handler) == [3], "Refused deselection changed the highlight.")
                try run.perform("userActivate", 0)
                try check(run.selected == 0 && run.events.map(\.handler) == [2], "Activation changed selection or failed to deliver.")
            }
        },
        Case("ListSelectionTests.deleteSelectedRowTest") {
            try witness([("engineRemoveRow", 0), ("finish", 0)]) { run in
                try check(run.selected == -1 && run.events.isEmpty, "Deleting the selected row selected its former neighbor.")
            }
        },
        Case("ListSelectionTests.nativeMouseDeselect") {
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
        Case("ListSelectionTests.clickStaysBehindWaitingClick") { try clickStaysBehindWaitingClick() },
        Case("ListSelectionTests.everyWaitEnds") { try everyWaitEnds() },
        Case("ListSelectionTests.slowLoadKeepsItsClick") { try slowLoadKeepsItsClick() },
        Case("ListSelectionTests.otherRequestsHoldNothing") { try otherRequestsHoldNothing() },
        Case("ListSelectionTests.leavingKeysEndTheWait") { try leavingKeysEndTheWait() },
        Case("ListSelectionTests.menuOfAnotherTextActsThere", process: .own) { try menuOfAnotherTextActsThere() },
        Case("ListSelectionTests.menuCommandsFollowTheKeys", process: .own) { try menuCommandsFollowTheKeys() },
        Case("ListSelectionTests.menuKeyFollowsAWaitingClick", process: .own) { try menuKeyFollowsAWaitingClick() },
        Case("ListSelectionTests.everyArrowCounts") { try everyArrowCounts() },
        Case("ListSelectionTests.typingFollowsAWaitingClick") { try typingFollowsAWaitingClick() },
        Case("ListSelectionTests.tokensFollowAWaitingClick") { try tokensFollowAWaitingClick() },
        Case("ListSelectionTests.nativeSelectionExposesAXRow") { try nativeSelectionExposesAXRow() },
        Case("ListSelectionTests.deferredWrappedRow") { try deferredSelectedRowDump(wrapped: true) },
        Case("ListSelectionTests.deferredSelectedRowDump") { try deferredSelectedRowDump() },
        Case("ListSelectionTests.enterPrefersHandledNativeActivation") { try enterPrefersHandledNativeActivation() },
        Case("ListSelectionTests.shrinkDropsPlaceholder") {
            try witness([("userSelectPlaceholder", 3, 4), ("engineWindow", 0, 2), ("finish", 0, 4)]) { run in
                try check(run.selected == 0 && run.events.isEmpty && run.box.rowModel.pendingRow == nil,
                          "A shrink retained or dispatched an obsolete selection intent.")
            }
        },
        Case("ListSelectionTests.twoSelectedRows", fatalMessage: "ui-list 10: more than one row is selected") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selected", "true", at: 101))
            }
        },
        Case("ListSelectionTests.invalidSelectedWord", fatalMessage: "ui-row: selected must be true or false, got yes") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selected", "yes", at: 101))
            }
        },
        Case("ListSelectionTests.seededWalk") { try seededWalk() },
        Case("ListSelectionTests.waitingClickEndsWithItsQuestion") { try waitingClickEndsWithItsQuestion() },
        Case("ListSelectionTests.longListsMeasureOnlyVisibleRows") { try longListsMeasureOnlyVisibleRows() },
        Case("ListSelectionTests.rowViewsAreUsedAgain") { try rowViewsAreUsedAgain() },
        Case("ListSelectionTests.newFilterStartsAtTheTop") { try newFilterStartsAtTheTop() },
        Case("ListSelectionTests.selectionMeasuresNothing") { try selectionMeasuresNothing() },
        Case("ListSelectionTests.typingSelectsALoadedRow") { try typingSelectsALoadedRow() },
        Case("ListSelectionTests.dragOutlivesItsList") { try dragOutlivesItsList() },
        Case("ListSelectionTests.dragEndsOutside") { try dragEndsOutside() },
        Case("ListSelectionTests.dragSelectsOneRow") { try dragSelectsOneRow() },
        Case("ListSelectionTests.clickBelowClearsEverything") { try clickBelowClearsEverything() },
        Case("ListSelectionTests.doubleClickAfterRemoval") { try doubleClickAfterRemoval() },
        Case("ListSelectionTests.placeholderIsAField") { try placeholderIsAField() },
        Case("ListSelectionTests.invalidMode", fatalMessage: "ui-list: selection must be none, one or many, got both") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selection", "both", at: 10))
            }
        },
    ] + sectionCases

    private static let sectionCases: [Case] = [
        Case("ListSelectionTests.selectedRowBecomesSectionTest") { try selectedRowBecomesSection() },
        Case("ListSelectionTests.sectionPolicy") {
            try AlertTests.withHost { host in
                var id: UInt32 = 10
                for windowed in [false, true] {
                    for policy in ["auto", "floating", "scrolling"] {
                        var batch: [UInt8] = [0]
                        batch += AlertTests.elem("ui-list", id, in: 0)
                        if windowed {
                            batch += AlertTests.attr("window-start", "0", at: id)
                            batch += AlertTests.attr("view-rows", "0", at: id)
                        }
                        batch += AlertTests.attr("section-headers", policy, at: id)
                        host.apply(batch)
                        let box = try require(host.node(id).view as? ListBox, "The policy fixture needs a list.")
                        id += 1
                        let floats = policy == "floating" || (policy == "auto" && !windowed)
                        try check(box.table.floatsGroupRows == floats,
                                  "Section policy \(policy) was ignored (windowed = \(windowed)).")
                    }
                }
            }
        },
        Case("ListSelectionTests.headerLeavesWindowTest") { try headerLeavesWindow() },
        Case("ListSelectionTests.placeholderArrivesAsSection") {
            try witness([("userSelectPlaceholder", 2), ("engineInsertRow", 2), ("engineSetKind", 2), ("finish", 0)]) { run in
                try check(run.events.isEmpty && run.selected == 0 && run.box.rowModel.pendingRow == nil,
                          "A placeholder that became a section header delivered selection.")
            }
        },
        Case("ListSelectionTests.invalidKind", fatalMessage: "ui-row: kind must be item or section, got other") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("kind", "other", at: 100))
            }
        },
    ]

    private struct Row: Equatable {
        let key: Int
        var wants = false
        var section = false
    }

    private struct Table {
        var rows: [Row] = []
        var start = 0
        var total = 0
        var order = 1
    }

    @MainActor
    private final class Run {
        let host: Host
        let box: ListBox
        /// The job that has the rows. Without one no row would be on its way.
        let job: ServiceRequest
        var held = Table()
        var next = Table()
        var selected: Int { box.table.selectedRowIndexes.first ?? -1 }
        var events: [QueuedEvent] { AlertTests.events }
        var changes: [QueuedEvent] { events.filter { $0.handler == 1 } }
        /// What the list sent as gestures.
        var gestures: [String] {
            events.filter { $0.handler == 6 }.map { String(decoding: $0.payload, as: UTF8.self) }
        }

        init(_ host: Host, sectionHeaders: String = "auto") throws {
            self.host = host
            host.requests.begin(1, kind: 0, handler: nil, allowsUpdates: false)
            job = host.requests.open(since: 0)[0]
            host.loads[10] = [job]
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", 10, in: 0)
            batch += AlertTests.attr("window-start", "0", at: 10)
            batch += AlertTests.attr("view-rows", "0", at: 10)
            batch += AlertTests.attr("view-order", "1", at: 10)
            batch += AlertTests.attr("section-headers", sectionHeaders, at: 10)
            batch += Self.listen("deselect", 3, at: 10)
            host.apply(batch)
            box = try require(host.node(10).view as? ListBox, "No native list for model replay.")
        }

        private static func move(_ id: UInt32) -> [UInt8] {
            var bytes: [UInt8] = [4]
            Wire.putU32(&bytes, id)
            Wire.putU32(&bytes, 0)
            return bytes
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

        /// Apply the next table. A caller already inside the run loop's work must not settle.
        func finish(settle: Bool = true) throws {
            var batch: [UInt8] = [0]
            batch += AlertTests.attr("window-start", String(next.start), at: 10)
            batch += AlertTests.attr("view-rows", String(next.total), at: 10)
            if next.order != held.order { batch += AlertTests.attr("view-order", String(next.order), at: 10) }
            for row in held.rows where !next.rows.contains(where: { $0.key == row.key }) {
                batch += AlertTests.remove(id(row.key))
            }
            // An ID removed and reinserted before finish can have moved to the end.
            let oldOrder = held.rows.filter { old in next.rows.contains(where: { $0.key == old.key }) }.map(\.key)
            let newOrder = next.rows.filter { row in held.rows.contains(where: { $0.key == row.key }) }.map(\.key)
            let reordered = next.order != held.order
            let shouldRebuild = !reordered
                && (oldOrder != newOrder || Array(next.rows.prefix(newOrder.count)).map(\.key) != newOrder)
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
            if reordered {
                // The engine moves the rows it keeps. Send each to the end in turn.
                for row in next.rows { batch += Self.move(id(row.key)) }
            }
            host.apply(batch)
            held = next
            // Observe after the batch's viewport report and any arriving select have run.
            if settle { try MainLoop.wait { host.pending.posted == 0 } }
        }

        /// The selection of an app that answers each gesture in its turn. An
        /// app without one ignores gestures.
        var app: Int? {
            didSet { AlertTests.answer = app == nil ? nil : { [unowned self] event in self.answered(event) } }
        }

        private func answered(_ event: QueuedEvent) -> [UInt8] {
            guard event.handler == 1, let place = held.rows.firstIndex(where: { id($0.key) == event.node }) else { return [] }
            app = held.start + place
            for index in next.rows.indices { next.rows[index].wants = next.rows[index].key == held.rows[place].key }
            for index in held.rows.indices { held.rows[index].wants = index == place }
            return held.rows.reduce([0]) { $0 + AlertTests.attr("selected", $1.wants ? "true" : "false", at: id($1.key)) }
        }

        func press(_ chord: String) throws {
            if case .failed(let message) = host.press(chord) { throw ItfProblem(message) }
        }

        func perform(_ action: String, _ value: Int, _ total: Int = 4) throws {
            AlertTests.events.removeAll()
            switch action {
            // From here on the app does what each gesture asks.
            case "appObeys": app = selected
            case "userSelect", "userSelectPlaceholder": box.select(row: value)
            // A list for several rows, as `table_list` makes it.
            case "engineGestures":
                host.apply(commandBatch(AlertTests.attr("selection", "many", at: 10), Self.listen("gesture", 6, at: 10)))
            case "userDeselect": box.deselectAll()
            case "userActivate": box.activate(row: value)
            case "engineSetSelected":
                for index in next.rows.indices { next.rows[index].wants = next.rows[index].key == value }
            case "engineReorders":
                next.order += 1
                next.rows.reverse()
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
            // The list shows rows from the start, and AppKit releases a row view
            // only when a pool ends, as one does at each pass of the main loop.
            let run = try autoreleasepool {
                let run = try Run(host)
                try run.perform("engineWindow", 0)
                try run.perform("engineInsertRow", 0)
                try run.perform("engineInsertRow", 1)
                try run.perform("engineSetSelected", 0)
                try run.perform("finish", 0)
                try check(run.selected == 0 && run.events.isEmpty, "Mount did not display selection quietly.")
                for (action, value, total) in actions { try run.perform(action, value, total) }
                return run
            }
            try verify(run)
        }
    }

    private static func selectedRowBecomesSection() throws {
        try witness([("engineSetKind", 0), ("finish", 0)]) { run in
            try check(run.selected == -1 && run.events.isEmpty,
                      "Turning the selected row into a section did not silently clear its highlight.")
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
        // A header can still ask for selection beside the one selected item.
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
        if flags.intersection([.shift, .command]).isEmpty { NSApp.postEvent(try event(.leftMouseUp), atStart: true) }
        table.mouseDown(with: try event(.leftMouseDown))
    }

    /// Input that comes before the row of a click is heard after it, whether
    /// AppKit follows the mouse or the click changes nothing on the screen.
    private static func clickStaysBehindWaitingClick() throws {
        for native in [false, true] {
            try witness([("appObeys", 0)]) { run in
                // AppKit follows no press in a titled window that is not key.
                run.host.primaryWindow.window.styleMask = [.borderless]
                run.giveHeight()
                try run.perform("userSelectPlaceholder", 2)
                try check(run.box.rowModel.pendingRow == 2 && run.selected == 0,
                          "The placeholder must be pending while the app's highlight stays put.")
                if native { try mouseClick(row: 0, in: run) } else { try run.perform("userSelect", 0) }
                try check(run.box.rowModel.pendingRow == 2, "\(native): a click ended one that waits, and \(run.host.primaryWindow.work.inputIgnored) were ignored.")
                try check(run.changes.isEmpty, "A click overtook one that waits: \(run.changes.map(\.node)).")
                try run.perform("engineInsertRow", 2)
                try run.perform("finish", 0)
                try check(run.changes.map(\.node) == [102, 100],
                          "\(native): the app heard \(run.changes.map(\.node)), not both clicks in order.")
            }
        }
    }

    private static let button: UInt32 = 200, field: UInt32 = 210

    /// Click a row that is not here and then a button. Whatever becomes of the
    /// row, the app hears the button after it.
    private static func whileRowLoads(_ wanted: [UInt32], ignored: Int, _ problem: String,
                                      _ end: (Run) throws -> Void) throws {
        try witness([(String, Int)]()) { run in
            run.host.apply([0] + AlertTests.elem("ui-button", button, in: 0) + AlertTests.text("Done", button + 1, in: button)
                           + Run.listen("click", 7, at: button))
            let before = run.host.primaryWindow.work.inputIgnored
            try run.perform("userSelectPlaceholder", 2)
            try require(run.host.node(button).view as? NSButton, "Missing button.").performClick(nil)
            try MainLoop.wait { run.host.pending.posted == 0 }
            @MainActor func heard() -> [UInt32] { run.events.map(\.node) }
            try check(heard().isEmpty && run.box.rowModel.pendingRow == 2, "The click did not wait for its row, or the button overtook it.")
            try end(run)
            try MainLoop.wait { run.host.pending.posted == 0 && !heard().isEmpty }
            let counted = run.host.primaryWindow.work.inputIgnored - before
            try check(heard() == wanted && counted == ignored,
                      "\(problem) The app heard \(heard()), and \(counted) left a trace.")
            try check(run.host.turnQueue.queued.isEmpty, "Input was left in the queue.")
        }
    }

    private static func everyWaitEnds() throws {
        try whileRowLoads([102, button], ignored: 0, "The row came.") { run in
            try run.perform("engineInsertRow", 2)
            try run.perform("finish", 0)
        }
        try whileRowLoads([button], ignored: 1, "The row is a heading.") { run in
            try run.perform("engineInsertRow", 2)
            try run.perform("engineSetKind", 2)
            try run.perform("finish", 0)
        }
        try whileRowLoads([button], ignored: 1, "The job failed.") { run in
            // Other work goes on, such as the clock of a player.
            run.host.requests.begin(2, kind: 0, handler: nil, allowsUpdates: true, watches: true)
            run.host.requests.finish(run.job)
            run.host.post {}
        }
        try whileRowLoads([button], ignored: 1, "Another question was asked.") { run in
            try run.perform("engineReorders", 0)
            try run.perform("finish", 0)
        }
        try whileRowLoads([button], ignored: 1, "The list left the page.") { run in
            run.host.apply([0] + AlertTests.remove(10))
        }
        try whileRowLoads([button], ignored: 1, "The person quit.") { run in
            try check(run.host.shouldTerminate(keyWindow: nil) == .terminateNow, "A row that loads kept the app from quitting.")
        }
        try whileRowLoads([button], ignored: 1, "The person closed the window.") { run in
            try check(run.host.shouldClose(run.host.primaryWindow.window), "A row that loads kept the window open.")
        }
    }

    /// The rows can come from a later request than the one that the list began:
    /// its answer starts another, or the app asks again and drops it. The click
    /// waits for that one too, and no longer.
    private static func slowLoadKeepsItsClick() throws {
        for replaced in [false, true] {
            for comes in [true, false] {
                try AlertTests.withHost(services: .builtIn, nativeKeys: true) { host in
                    let run = try Run(host)
                    try run.perform("engineWindow", 0)
                    try run.perform("engineInsertRow", 0)
                    try run.perform("engineInsertRow", 1)
                    try run.perform("finish", 0)
                    host.requests.finish(run.job)
                    host.loads[10] = nil
                    host.apply([0] + Run.listen("window", 4, at: 10) + AlertTests.attr("view-order", "1", at: 10))
                    @MainActor func load(_ id: UInt64, after ms: UInt32) -> [UInt8] {
                        var body: [UInt8] = []
                        Wire.putU32(&body, ms)
                        return ServiceTableTests.effect(id, kind: 3, body: body)
                    }
                    AlertTests.answer = { event in
                        switch event.handler {
                        case 4: return [0] + (replaced ? load(31, after: 60_000) + load(40, after: 1) : load(31, after: 1))
                        case 31, 40:
                            host.requests.begin(50, kind: 0, handler: nil, allowsUpdates: false)
                            return event.handler == 40 ? [0] + ServiceTableTests.cancel(31) : []
                        default: return []
                        }
                    }
                    try run.perform("userSelectPlaceholder", 2)
                    let what = replaced ? "replaces" : "follows"
                    try MainLoop.wait { host.requests[50] != nil && host.pending.posted == 0 }
                    try check(run.box.rowModel.pendingRow == 2, "The click did not wait for the load that \(what) the first.")
                    guard comes else {
                        host.answer(try require(host.requests[50]?.request, "No request."), tag: 0, [], last: true)
                        try MainLoop.wait { run.box.rowModel.pendingRow == nil }
                        try check(run.host.primaryWindow.work.inputIgnored == 1, "The load that \(what) the first had no row, and the click went without a trace.")
                        return
                    }
                    try run.perform("engineInsertRow", 2)
                    try run.perform("finish", 0)
                    try check(run.changes.map(\.node) == [102], "The app heard \(run.changes.map(\.node)) when the row came at last.")
                }
            }
        }
    }

    /// The app has requests that never end or start themselves again. None of
    /// them brings the row, also when one ends in the same pass as the load.
    private static func otherRequestsHoldNothing() throws {
        for ticks in [false, true] {
            try witness([(String, Int, Int)](), deferredWindow: false) { run in
                let host = run.host
                @MainActor func begin(_ id: UInt64, _ kind: UInt16 = 0) {
                    host.requests.begin(id, kind: kind, handler: nil, allowsUpdates: false)
                }
                @MainActor func open(_ id: UInt64) throws -> ServiceRequest {
                    try require(host.requests[id]?.request, "Request \(id) is not open.")
                }
                @MainActor func settle() throws { try MainLoop.wait { host.pending.posted == 0 } }
                host.loads[10] = nil
                host.apply([0] + Run.listen("window", 4, at: 10) + AlertTests.attr("view-order", "1", at: 10))
                begin(10)
                AlertTests.answer = { event in
                    switch event.handler {
                    // The page and, with `ticks`, a clock beside it.
                    case 4:
                        begin(20)
                        if ticks { begin(30, TimerService.once) }
                    case 10: begin(40)
                    case 30: begin(50, TimerService.once)
                    default: break
                    }
                    return []
                }
                try run.perform("userSelectPlaceholder", 2)
                try settle()
                try check(host.requests[20] != nil && run.box.rowModel.pendingRow == 2, "The click did not wait for its page.")
                let (other, page) = (try open(10), try open(20))
                host.answeringTogether {
                    host.answer(other, tag: 0, [], last: true)
                    host.answer(page, tag: 0, [], last: true)
                }
                try settle()
                if ticks {
                    try check(run.box.rowModel.pendingRow == 2, "The timer that began with the page can still lead to a load.")
                    host.answer(try open(30), tag: 5, [], last: true, timer: true)
                    try settle()
                }
                try check(run.box.rowModel.pendingRow == nil && host.primaryWindow.work.inputIgnored == 1,
                          "The click waits for a request that doesn't load its row.")
                AlertTests.answer = { _ in [] }
                try run.perform("userSelectPlaceholder", 2)
                try settle()
                try check(run.box.rowModel.pendingRow == nil && host.primaryWindow.work.inputIgnored == 2,
                          "A click for which nothing loads waits.")
                try check(host.requests[40] != nil && host.requests[1] != nil && (host.requests[50] != nil) == ticks,
                          "The other requests ended, so the case shows nothing.")
            }
        }
    }

    /// The load never ends. A key that quits or closes goes on at once, after
    /// what the person typed before it. One that hides leaves all of that waiting.
    private static func leavingKeysEndTheWait() throws {
        let app = NSApplication.shared, previous = app.mainMenu
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        // A later case has items with the keys of this bar.
        defer { app.mainMenu = previous }
        for (key, waits, ends) in [("q", false, true), ("w", false, true), ("h", false, false), ("m", false, false), ("c", true, false)] {
            try witness([(String, Int, Int)](), deferredWindow: false) { run in
                let owner = run.host.primaryWindow
                // As the app makes its window.
                owner.window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
                run.host.apply([0] + AlertTests.elem("ui-text-field", field, in: 0) + AlertTests.attr("value", "a", at: field)
                               + Run.listen("input", 8, at: field, kind: 1))
                var value = "a"
                AlertTests.answer = { event in
                    guard event.handler == 8 else { return [] }
                    value = String(decoding: event.payload, as: UTF8.self)
                    return [0] + AlertTests.attr("value", value, at: field)
                }
                try run.perform("userSelectPlaceholder", 2)
                try check(owner.focus(run.host.node(field)), "Could not focus the field.")
                let input = try require(run.host.node(field).view as? NSTextField, "Missing field.")
                try require(input.currentEditor(), "The field has no editor.").selectedRange = NSRange(location: 1, length: 0)
                for letter in ["b", "c"] { try press(letter, in: run.host) }
                let event = try require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: owner.window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: .max
                ), "Could not make a key event.")
                let kept = run.host.keepKey(event, in: owner)
                try check(kept == waits, "Command-\(key) \(kept ? "waited for" : "overtook") the click.")
                try check(run.host.requests.contains(run.job), "The load ended, so the case shows nothing.")
                try check(value == (ends ? "abc" : "a") && owner.work.inputIgnored == (ends ? 1 : 0),
                          "Before Command-\(key) the app heard \(value), with \(owner.work.inputIgnored) ignored.")
            }
        }
    }

    /// The person types, chooses commands of the Edit menu with the mouse and
    /// types on, all behind a click that waits. AppKit's own menu runs them.
    private static func menuCommandsFollowTheKeys() throws {
        let app = try require(HostApplication.shared as? HostApplication, "Missing the app's own class.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        app.delegate = delegate
        defer { app.delegate = nil }
        Menus.buildStandardBar(delegate: delegate)
        let edit = try require(app.mainMenu?.item(withTitle: "Edit")?.submenu, "Missing the Edit menu.")
        for leaves in [false, true] {
            try witness([(String, Int, Int)](), deferredWindow: false) { run in
                let owner = run.host.primaryWindow
                delegate.host = run.host
                defer { delegate.host = nil }
                run.host.apply([0] + AlertTests.elem("ui-text-field", field, in: 0) + AlertTests.attr("value", "a", at: field)
                               + Run.listen("input", 8, at: field, kind: 1))
                var heard: [String] = []
                AlertTests.answer = { event in
                    guard event.handler == 8 else { return [] }
                    heard.append(String(decoding: event.payload, as: UTF8.self))
                    return [0] + AlertTests.attr("value", heard.last!, at: field)
                }
                func choose(_ title: String) { edit.performActionForItem(at: edit.indexOfItem(withTitle: title)) }
                try run.perform("userSelectPlaceholder", 2)
                try check(owner.focus(run.host.node(field)), "Could not focus the field.")
                let input = try require(run.host.node(field).view as? NSTextField, "Missing field.")
                try require(input.currentEditor(), "The field has no editor.").selectedRange = NSRange(location: 1, length: 0)
                try press("b", in: run.host)
                choose("Select All")
                try press("c", in: run.host)
                choose("Select All")
                choose("Delete")
                try press("d", in: run.host)
                try check(heard.isEmpty && input.stringValue == "a", "The field shows \(input.stringValue) before the click has its row.")
                if leaves { run.host.apply([0] + AlertTests.remove(field)) }
                try run.perform("engineInsertRow", 2)
                try run.perform("finish", 0)
                try MainLoop.wait { run.host.pending.posted == 0 }
                try check(heard == (leaves ? [] : ["ab", "c", "", "d"]), "The app heard \(heard).")
                // Each command counts when the field has gone. The keys go on to the window.
                try check(owner.work.inputIgnored >= (leaves ? 3 : 0) && (leaves || owner.work.inputIgnored == 0),
                          "\(owner.work.inputIgnored) inputs were ignored.")
            }
        }
    }

    /// A menu item takes the key of a shortcut once, when the click before the key
    /// has its row, and says so.
    private static func menuKeyFollowsAWaitingClick() throws {
        let app = try require(HostApplication.shared as? HostApplication, "Missing the app's own class.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        app.delegate = delegate
        defer { app.delegate = nil }
        Menus.buildStandardBar(delegate: delegate)
        try witness([(String, Int, Int)](), deferredWindow: false) { run in
            delegate.host = run.host
            defer { delegate.host = nil }
            let menu: UInt32 = 300, item: UInt32 = 302, shortcut: UInt32 = 303
            var batch = AlertTests.elem("ui-menu-bar", menu, in: 0) + AlertTests.elem("ui-menu", menu + 1, in: menu)
            batch += AlertTests.attr("title", "Commands", at: menu + 1) + AlertTests.elem("ui-menu-item", item, in: menu + 1)
            for (name, value) in [("title", "Export"), ("keymap-down", "pa----P1:e"), ("enabled", "false")] {
                batch += AlertTests.attr(name, value, at: item)
            }
            batch += Run.listen("select", 44, at: item) + AlertTests.elem("ui-shortcut", shortcut, in: 0)
            batch += AlertTests.attr("keymap-down", "pa----P1:e", at: shortcut)
            batch += Run.listen("keydown", 45, at: shortcut, kind: 4, policies: 16)
            run.host.apply([0] + batch)
            run.host.apply([0] + AlertTests.attr("enabled", "true", at: item))
            let warning = "The document shortcut \"cmd+e\" is shadowed by the menu item \"Export\""
            var chosen = 0
            AlertTests.answer = { event in
                if event.handler == 44 { chosen += 1 }
                return []
            }
            try run.perform("userSelectPlaceholder", 2)
            try press("e", 14, .command, in: run.host)
            try check(chosen == 0 && !run.host.announcedKeyProblems.contains(warning),
                      "The menu item did not wait for the click.")
            try run.perform("engineInsertRow", 2)
            try run.perform("finish", 0)
            try MainLoop.wait { run.host.pending.posted == 0 }
            try check(chosen == 1, "The menu item ran \(chosen) times.")
            try check(run.host.announcedKeyProblems.contains(warning), "No word of the shortcut under the item: \(run.host.announcedKeyProblems)")
        }
    }

    @MainActor
    private final class Service: NSObject {
        var read: [String] = []
        @objc func start(_ sender: Any?) {
            guard let text = NSApp.keyWindow?.firstResponder as? NSText ?? editor else { return }
            read.append((text.string as NSString).substring(with: text.selectedRange))
        }
        weak var editor: NSText?
    }

    /// The person types in one text, and then chooses Delete and a service in the
    /// menu of another one.
    private static func menuOfAnotherTextActsThere() throws {
        let app = try require(HostApplication.shared as? HostApplication, "Missing the app's own class.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        app.delegate = delegate
        defer { app.delegate = nil }
        Menus.buildStandardBar(delegate: delegate)
        // A service of the menu bar reads the selection too. AppKit adds those when the menu opens.
        let service = NSMenuItem(title: "Read", action: #selector(Service.start(_:)), keyEquivalent: "")
        service.target = delegate
        try require(app.servicesMenu, "Missing the Services menu.").addItem(service)
        let hide = try require(app.mainMenu?.items.first?.submenu?.items.first { $0.action == #selector(NSApplication.hide(_:)) }, "Missing Hide.")
        try check(Menus.actsOnFocus(service) && !Menus.actsOnFocus(hide), "Not every command that reads the selection waits, or Hide does.")
        for typed in [true, false] {
            try witness([(String, Int, Int)](), deferredWindow: false) { run in
                let owner = run.host.primaryWindow
                delegate.host = run.host
                defer { delegate.host = nil }
                run.host.apply(commandBatch(AlertTests.elem("ui-text-field", field, in: 0), AlertTests.attr("value", "a", at: field),
                                            AlertTests.elem("ui-text-area", field + 1, in: 0), AlertTests.attr("value", "one two", at: field + 1),
                                            Run.listen("input", 8, at: field, kind: 1), Run.listen("input", 8, at: field + 1, kind: 1)))
                AlertTests.answer = { event in
                    guard event.handler == 8 else { return [] }
                    return [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: event.node)
                }
                let input = try require(run.host.node(field).view as? NSTextField, "Missing field.")
                let area = try require((run.host.node(field + 1).view as? NSScrollView)?.documentView as? NSTextView, "Missing area.")
                try run.perform("userSelectPlaceholder", 2)
                try check(owner.focus(run.host.node(field)), "Could not focus the field.")
                try require(input.currentEditor(), "The field has no editor.").selectedRange = NSRange(location: 1, length: 0)
                if typed { try press("b", in: run.host) }

                let service = Service(), menu = NSMenu(), services = NSMenu()
                service.editor = area
                menu.autoenablesItems = false
                services.autoenablesItems = false
                menu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
                menu.addItem(withTitle: "Services", action: nil, keyEquivalent: "").submenu = services
                services.addItem(withTitle: "Read", action: #selector(Service.start(_:)), keyEquivalent: "").target = service
                // AppKit does all of this while it sends the press: it moves the focus,
                // selects a word and runs what the person chooses in the menu.
                let press = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { _ in
                    owner.window.makeFirstResponder(area)
                    area.selectedRange = NSRange(location: 0, length: 4)
                    services.performActionForItem(at: 0)
                    menu.performActionForItem(at: 0)
                    return nil
                }
                let click = try require(NSEvent.mouseEvent(
                    with: .rightMouseDown, location: NSPoint(x: 2, y: 2), modifierFlags: [], timestamp: 0,
                    windowNumber: owner.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Could not make a click.")
                app.sendEvent(click)
                press.map(NSEvent.removeMonitor)
                try check(owner.keptKeys == (typed ? 3 : 2) && service.read.isEmpty, "\(owner.keptKeys) inputs wait.")
                try run.perform("engineInsertRow", 2)
                try run.perform("finish", 0)
                try MainLoop.wait { run.host.pending.posted == 0 }
                try check(input.stringValue == (typed ? "ab" : "a") && area.string == "two" && service.read == ["one "],
                          "The texts are \(input.stringValue) and \(area.string), and the service read \(service.read).")
                try check(owner.window.firstResponder === area && owner.work.inputIgnored == 0, "The focus did not stay with the later text.")
            }
        }
    }

    /// Each press moves on from where the one before it arrived.
    private static func everyArrowCounts() throws {
        try witness([("engineWindow", 0, 8), ("finish", 0, 8)]) { run in
            try run.perform("appObeys", 0)
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the list.")
            for _ in 0..<4 { try run.press("ArrowDown") }
            try check(run.box.rowModel.pendingRow != nil, "No key waited for a row.")
            for row in 2...7 { try run.perform("engineInsertRow", row, 8) }
            for index in run.next.rows.indices { run.next.rows[index].wants = run.app == index }
            try run.finish()
            try check(run.app == 4, "Four presses of Down selected \(run.app ?? -1), not the fourth row down.")
        }
    }

    /// Press a key as AppKit reports it. One that waits is given to it later.
    private static func press(_ text: String, _ code: UInt16 = .max, _ flags: NSEvent.ModifierFlags = [], in host: Host) throws {
        let window = host.primaryWindow.window
        let event = try require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code
        ), "Could not make a key event.")
        if !host.keepKey(event, in: host.primaryWindow), host.key(event) != nil { window.sendEvent(event) }
    }

    /// The letters come after the click and go to the field that had the focus
    /// then, although a later click has moved it.
    private static func typingFollowsAWaitingClick() throws {
        try witness([(String, Int, Int)](), deferredWindow: false) { run in
            let owner = run.host.primaryWindow
            run.host.apply([0] + AlertTests.elem("ui-text-field", field, in: 0) + AlertTests.attr("value", "a", at: field)
                           + Run.listen("input", 8, at: field, kind: 1))
            var value = "a"
            AlertTests.answer = { event in
                guard event.handler == 8 else { return [] }
                value = String(decoding: event.payload, as: UTF8.self)
                return [0] + AlertTests.attr("value", value, at: field)
            }
            try run.perform("userSelectPlaceholder", 2)
            try check(owner.focus(run.host.node(field)), "Could not focus the field.")
            let input = try require(run.host.node(field).view as? NSTextField, "Missing field.")
            try require(input.currentEditor(), "The field has no editor.").selectedRange = NSRange(location: 1, length: 0)
            for letter in ["b", "c"] { try press(letter, in: run.host) }
            let click = try require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owner.window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Could not make a click.")
            let pressed = try require(run.host.beginPress(click), "The click has no place in the order.")
            try check(owner.window.makeFirstResponder(run.box.table), "Could not focus the list.")
            run.host.endPress(pressed)
            try MainLoop.wait { run.host.pending.posted == 0 }
            try check(run.events.isEmpty && input.stringValue == "a", "The app heard \(run.events.map(\.node)) before the click.")
            try run.perform("engineInsertRow", 2)
            try run.perform("finish", 0)
            try MainLoop.wait { run.host.pending.posted == 0 }
            try check(run.events.map(\.node) == [102, field, field], "The app heard \(run.events.map(\.node)), not the click and each letter.")
            try check(value == "abc" && input.stringValue == value, "The app heard \(value), and the field shows \(input.stringValue).")
            try check(owner.window.firstResponder === run.box.table, "The keys took the focus from what the person clicked last.")
        }
    }

    /// Each token is its own edit, whether keys type it or a menu pastes it. The
    /// app takes them with an empty answer, as every token field of `Ui` does.
    private static func tokensFollowAWaitingClick() throws {
        for pasted in [false, true] {
            try witness([(String, Int, Int)](), deferredWindow: false) { run in
                let owner = run.host.primaryWindow
                run.host.apply([0] + AlertTests.elem("ui-token-field", field, in: 0) + AlertTests.attr("tokens", "", at: field)
                               + Run.listen("change", 8, at: field, kind: 1, policies: Host.editedPolicy))
                var heard: [String] = []
                AlertTests.answer = { event in
                    guard event.handler == 8 else { return [] }
                    heard.append(String(decoding: event.payload, as: UTF8.self))
                    return []
                }
                try run.perform("userSelectPlaceholder", 2)
                try check(owner.focus(run.host.node(field)), "Could not focus the field.")
                let input = try require(run.host.node(field).view as? TokenField, "Missing field.")
                for text in ["a", ",", "b", ","] {
                    if pasted {
                        try require(input.editor, "The field has no editor.").insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
                    } else {
                        try press(text, in: run.host)
                    }
                }
                try MainLoop.wait { run.host.pending.posted == 0 }
                try check(heard.isEmpty, "The app heard \(heard) before the click.")
                // Keys wait themselves. AppKit has what a menu pastes.
                try check(input.committed == (pasted ? ["a", "b"] : []), "Before the click the field shows \(input.committed).")
                try run.perform("engineInsertRow", 2)
                try run.perform("finish", 0)
                try MainLoop.wait { run.host.pending.posted == 0 }
                try check(heard == ["a", "a\nb"] && input.committed == ["a", "b"],
                          "\(pasted ? "Pasted" : "Typed") tokens reached the app as \(heard), and the field shows \(input.committed).")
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
                    let passes = host.primaryWindow.work[.layoutPass]
                    host.apply(patch)
                    let measured = host.primaryWindow.work[.layoutPass] - passes
                    try check(index == 1 || measured == 0, "Selecting a row out of sight laid out the window.")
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
            var walk = Coverage()
            for _ in 0..<40 {
                seed = seed &* 6364136223846793005 &+ 1
                let candidate = Int(seed >> 32) % 2
                try run.perform("userSelect", candidate)
                try check(run.selected == current && run.events.count == (candidate == current ? 0 : 1),
                          "Selection changed before the app answered or echoed.")
                walk.reach("\(candidate == current ? "the same" : "another") row, \(seed.isMultiple(of: 3) ? "refused" : "answered")")
                if seed.isMultiple(of: 3) { continue }
                try run.perform("engineSetSelected", candidate)
                try run.perform("finish", 0)
                current = candidate
                try check(run.selected == current && run.events.isEmpty, "The engine answer echoed or failed to display.")
            }
            try walk.requireAll(["the same", "another"].flatMap { row in ["refused", "answered"].map { "\(row) row, \($0)" } })
        }
    }

    /// A click on a row that has yet to load names a position. A new question
    /// or filter puts another row there.
    private static func waitingClickEndsWithItsQuestion() throws {
        for change in [AlertTests.elem("ui-list-question", 90, in: 10), AlertTests.attr("filter", "a", at: 10)] {
            try witness([("engineWindow", 0, 1_000), ("finish", 0, 1_000)]) { run in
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
                run.giveHeight()
                try run.perform("scroll", total - 1)
                // AppKit asks for the heights near the rows that it shows.
                let heights = run.host.primaryWindow.work.rowHeight
                try check(heights < 4_000, "\(total) rows asked for \(heights) heights.")
                try check(run.box.rowViewRequests < 400, "\(total) rows asked for \(run.box.rowViewRequests) row views.")
                let row = run.box.visibleRowRange().lowerBound
                let view = run.box.table.view(atColumn: 0, row: row, makeIfNecessary: true)
                try check(view?.accessibilityLabel() == "Loading", "A row that has yet to load has no accessibility label.")
            }
        }
    }

    /// AppKit keeps every row view until the table is reloaded, so a list
    /// must give them back to it. It then has at most twice the rows that it
    /// showed at once since then, and none after it has gone.
    private static func rowViewsAreUsedAgain() throws {
        final class Seen { weak var view: NSTableRowView?; init(_ view: NSTableRowView) { self.view = view } }
        var seen: [Seen] = []
        try autoreleasepool {
            try witness([("engineWindow", 0, 1_000), ("finish", 0, 1_000)]) { run in
                var most = 0
                @MainActor func look(_ step: String) throws -> (shown: Int, alive: Int) {
                    return try autoreleasepool {
                        try MainLoop.wait { run.host.pending.posted == 0 }
                        run.box.window?.layoutIfNeeded()
                        var shown = 0
                        run.box.table.enumerateAvailableRowViews { view, _ in
                            shown += 1
                            if !seen.contains(where: { $0.view === view }) { seen.append(Seen(view)) }
                        }
                        most = max(most, shown)
                        let alive = seen.count { $0.view != nil }
                        try check(shown > 0 && alive <= 2 * most, "\(step): \(alive) row views are alive, and at most \(most) were shown at once.")
                        return (shown, alive)
                    }
                }
                @MainActor func resize(_ height: Int) {
                    autoreleasepool { run.host.apply([0] + AlertTests.attr("height", "fixed:\(height)", at: 10)) }
                }
                @MainActor func scroll(_ step: String) throws {
                    for place in stride(from: 0, to: 1_000, by: 200) {
                        try autoreleasepool {
                            run.next.rows = (place..<place + 30).map { Row(key: $0) }
                            run.next.start = place
                            try run.finish()
                            try run.perform("scroll", place)
                        }
                        _ = try look(step)
                    }
                }
                resize(200)
                try scroll("Scrolling")
                resize(60)
                try scroll("In a small window")
                resize(300)
                try scroll("In a large window")
                try autoreleasepool {
                    run.next.rows = (0..<3).map { Row(key: $0) }
                    run.next.start = 0
                    run.next.total = 3
                    try run.finish()
                }
                let few = try look("With three rows")
                try check(few.shown == 3 && few.alive <= 6, "Three rows are left, with \(few.shown) shown and \(few.alive) row views alive.")
                autoreleasepool { run.host.apply([0] + AlertTests.remove(10)) }
            }
        }
        try MainLoop.wait { !seen.contains { $0.view != nil } }
        let pool = RowViewPool(), plain = NSTableRowView(), selected = NSTableRowView()
        selected.isSelected = true
        selected.addSubview(NSView())
        for (wantsSelected, first, second) in [(false, plain, selected), (true, selected, plain)] {
            pool.giveBack(selected)
            pool.giveBack(plain)
            let views = [pool.take(selected: wantsSelected), pool.take(selected: wantsSelected)]
            try check(views[0] === first && views[1] === second && !selected.isSelected,
                      "A row view with a selection background was given to the wrong row, or was still selected.")
        }
    }

    /// Canary: a highlight, a new question and the name of an order move nothing,
    /// so the window is not measured for them.
    private static func selectionMeasuresNothing() throws {
        try witness([("engineWindow", 0, 5_000), ("finish", 0, 5_000)]) { run in
            let order = AlertTests.attr("view-order", "2", at: 10)
            let selected = AlertTests.attr("selected", "false", at: 100) + AlertTests.attr("selected", "true", at: 101)
            let rows = AlertTests.attr("view-rows", "5001", at: 10)
            @MainActor func passes(_ change: [UInt8]) -> [Int64] {
                let work = run.host.primaryWindow.work
                run.host.apply([0] + change)
                let after = run.host.primaryWindow.work
                return [after[.layoutPass] - work[.layoutPass], after[.fittingSize] - work[.fittingSize]]
            }
            // The engine puts a new question in the place of the last one.
            let question = AlertTests.elem("ui-list-question", 90, in: 10)
            var next: [UInt8] = [5]
            Wire.putU32(&next, 90)
            next += AlertTests.elem("ui-list-question", 91, in: 10)
            for (name, change) in [("selected row", selected), ("order", order), ("first question", question), ("question", next)] {
                let found = passes(change)
                try check(found == [0, 0], "A changed \(name) laid out the window: \(found).")
            }
            try check(Array(run.box.selectedRows) == [1], "The list did not take in the selected row.")
            // Whichever comes first, a change of the rows is still laid out.
            for change in [order + rows, rows + order] {
                try check(passes(change)[0] > 0, "A changed number of rows did not lay out the window.")
            }
        }
    }

    @MainActor
    private final class Notices: NSObject {
        var count = 0
        @objc func heard(_ note: Notification) { count += 1 }
    }

    private static func newFilterStartsAtTheTop() throws {
        try witness([("engineWindow", 0, 1_000), ("finish", 0, 1_000)]) { run in
            @MainActor func first() -> Int { run.box.table.rows(in: run.box.table.visibleRect).location }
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
            // VoiceOver reads the selection again when AppKit says that it changed.
            let notices = Notices()
            NotificationCenter.default.addObserver(notices, selector: #selector(Notices.heard), name: NSTableView.selectionDidChangeNotification, object: run.box.table)
            defer { NotificationCenter.default.removeObserver(notices) }
            run.host.apply([0] + AlertTests.attr("filter", "a", at: 10) + AlertTests.attr("view-rows", "950", at: 10))
            try check(first() == 0, "A new filter did not start at the top.")
            try check(window.firstResponder === responder, "Going to the top took the keyboard focus.")
            try check(Array(run.box.selectedRows) == [1] && run.events.allSatisfy { $0.handler == 4 },
                      "Going to the top changed the selection.")
            for total in [951, 940] { run.host.apply([0] + AlertTests.attr("view-rows", "\(total)", at: 10)) }
            try check(notices.count == 0, "AppKit told of \(notices.count) changes of the selection, and there was none.")
        }
    }

    private static func clickBelowClearsEverything() throws {
        try witness([("engineSetSelected", -1), ("finish", 0), ("userDeselect", 0)]) { run in
            try check(run.events.map(\.handler) == [3], "A click below the rows sent \(run.events.map(\.handler)).")
        }
    }

    /// A turn can end the drag's reason to exist. AppKit still follows the
    /// mouse to its release, and only rows that remain can be asked for. The engine
    /// gives other rows a new order, and takes a place in the old one for none.
    private static func dragOutlivesItsList() throws {
        let changes: [(String, @MainActor (Run) -> Void)] = [
            ("removed", { run in run.host.apply([0] + AlertTests.remove(10)) }),
            ("hidden", { run in run.host.primaryWindow.window.orderOut(nil) }),
            ("closed", { run in run.host.primaryWindow.window.close() }),
            ("in an app that lost the focus", { run in
                run.host.primaryWindow.window.resignKey()
                NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            }),
            ("under a sheet", { run in run.host.apply([0] + AlertTests.elem("ui-sheet", 20, in: 0)) }),
            ("emptied", { run in
                run.host.apply([0] + AlertTests.attr("view-order", "2", at: 10))
                run.next.total = 0
                run.next.rows = []
                try? run.finish(settle: false)
            }),
            ("cut short", { run in
                run.host.apply([0] + AlertTests.attr("view-order", "2", at: 10))
                run.next.total = 1
                run.next.rows = [run.next.rows[0]]
                try? run.finish(settle: false)
            }),
        ]
        for (name, change) in changes {
            try witness([("engineGestures", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
                _ = try follow(run) { change(run) }
                if name == "removed" { try check(run.events.isEmpty, "A removed list sent \(run.events.map(\.handler)).") }
                for text in run.gestures {
                    let words = text.split(separator: " "), place = words.last.flatMap { Int($0) }
                    try check(String(words[1]) == run.host.node(10).attrs["view-order"] && place.map { $0 < run.next.total } == true, "A list that was \(name) sent \(text).")
                }
            }
        }
    }

    /// A drag that leaves the list extends to its last row.
    private static func dragEndsOutside() throws {
        try witness([("engineGestures", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            let seen = try follow(run, outside: true) {}
            try check(seen == [1, 2, 3] && run.gestures == ["1 1 only 1", "2 1 extend 3"],
                      "A drag below the list highlighted \(seen) and sent \(run.gestures).")
        }
    }

    /// Without several rows a drag moves the one highlight.
    private static func dragSelectsOneRow() throws {
        try witness([("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            let seen = try follow(run) {}
            try check(seen == [3], "A drag in a list for one row highlighted \(seen).")
            try check(run.changes.map(\.node) == [103] && run.selected == 0,
                      "The drag selected \(run.changes.map(\.node)) and shows row \(run.selected).")
        }
    }

    /// Let AppKit follow a press on row `first` to row 3, or below the list, and run
    /// `change` as a turn on the way. Answers the rows highlighted at the release.
    private static func follow(_ run: Run, from first: Int = 1, outside: Bool = false, _ change: @escaping @MainActor () -> Void) throws -> [Int] {
        let table = run.box.table
        let window = run.host.primaryWindow.window
        // A press on a titled window that isn't key only activates it. The
        // test's window stays hidden, so take its title bar away.
        window.styleMask = [.borderless]
        run.giveHeight()
        try MainLoop.wait { run.host.pending.posted == 0 }
        table.layoutSubtreeIfNeeded()
        // As the window does for a real click. AppKit follows no drag without it.
        try check(window.makeFirstResponder(table), "Could not focus the list.")
        let number = window.windowNumber
        // The rows are measured as they are drawn, so ask for each place late.
        // The release keeps the last place, because the rows can be gone.
        var last = NSPoint.zero
        let mouse: @MainActor (NSEvent.EventType, Int) -> NSEvent? = { type, row in
            if type != .leftMouseUp, row < table.numberOfRows {
                let rect = table.rect(ofRow: row)
                last = outside && row == 3
                    ? run.box.convert(NSPoint(x: 20, y: run.box.isFlipped ? run.box.bounds.maxY + 60 : -60), to: nil)
                    : table.convert(NSPoint(x: rect.minX + 20, y: rect.midY), to: nil)
            }
            return NSEvent.mouseEvent(with: type, location: last, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number,
                                      context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        let down = try require(mouse(.leftMouseDown, first), "Could not create the press.")
        var tracking = false
        var arrived = false
        var step = 0
        var seen: [Int] = []
        let script = Timer(timeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated {
                step += 1
                switch step {
                case 1, 2: if let event = mouse(.leftMouseDragged, step + 1) { NSApp.postEvent(event, atStart: false) }
                case 3:
                    MainActorHop.post {
                        arrived = tracking
                        change()
                    }
                case 5: if let event = mouse(.leftMouseDragged, 3) { NSApp.postEvent(event, atStart: false) }
                case 8:
                    seen = Array(run.box.selectedRows)
                    if let event = mouse(.leftMouseUp, 3) { NSApp.postEvent(event, atStart: false) }
                default: break
                }
            }
        }
        // A release left over from another test's click would end the drag.
        while NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantPast,
                              inMode: .eventTracking, dequeue: true) != nil {}
        // That runs the main loop, so the script starts after it.
        RunLoop.main.add(script, forMode: .eventTracking)
        RunLoop.main.add(script, forMode: .common)
        defer { script.invalidate() }
        AlertTests.events.removeAll()
        tracking = true
        table.mouseDown(with: down)
        tracking = false
        try check(arrived, "The turn did not arrive while AppKit followed the mouse: step \(step), highlighted \(Array(run.box.selectedRows)), sent \(run.events.map(\.handler)).")
        return seen
    }

    private static let block = IndexSet(0..<900)

    /// Typing selects the first loaded row that starts with the text, and
    /// makes no views to find it.
    private static func typingSelectsALoadedRow() throws {
        let rows = (2..<30).map { ("engineInsertRow", $0, 100_000) }
        try witness([("engineWindow", 0, 100_000)] + rows + [("finish", 0, 100_000)]) { run in
            run.giveHeight()
            var batch: [UInt8] = [0]
            for row in 0..<30 {
                batch += AlertTests.elem("ui-text", UInt32(1_000 + row), in: UInt32(100 + row))
                batch += AlertTests.text(["Ada", "Bo", "Cy"][row % 3], UInt32(2_000 + row), in: UInt32(1_000 + row))
            }
            run.host.apply(batch)
            AlertTests.events.removeAll()
            let views = run.box.rowViewRequests
            let window = run.host.primaryWindow.window
            @MainActor func type(_ letter: String, _ code: UInt16) throws {
                run.box.table.keyDown(with: try require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter,
                    isARepeat: false, keyCode: code
                ), "Could not make a key event."))
            }
            try type("c", 8)
            try check(run.changes.map(\.node) == [102], "Typing selected \(run.changes.map(\.node)).")
            try check(run.box.rowViewRequests - views < 60, "Typing made \(run.box.rowViewRequests - views) row views.")
            // AppKit's own search asks for a view of every row before it gives up.
            AlertTests.events.removeAll()
            try type("z", 6)
            try check(run.changes.isEmpty, "Typing a letter that starts no row selected \(run.changes.map(\.node)).")
            try check(run.box.rowViewRequests - views < 60, "Typing a letter that starts no row made \(run.box.rowViewRequests - views) row views.")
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
                MainActor.assumeIsolated { out.pointee = ListSelectionTests.removedRowReply ?? RocList() }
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
        try run.perform("engineWindow", 0)
        for index in 0..<4 { try run.perform("engineInsertRow", index) }
        try run.perform("engineSetSelected", selected)
        try run.perform("finish", 0)
        AlertTests.events.removeAll()
        try verify(run)
    }

    private static func doubleClickAfterRemoval() throws {
        for removed: UInt32 in [101, 100] {
            try withRemoval(removed, selected: 0) { run in
                let table = run.box.table
                run.host.primaryWindow.window.styleMask = [.borderless]
                let point = NSPoint(x: table.rect(ofColumn: 0).midX, y: table.rect(ofRow: 1).midY)
                @MainActor func event(_ type: NSEvent.EventType) throws -> NSEvent {
                    try require(NSEvent.mouseEvent(
                        with: type, location: table.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                        windowNumber: run.host.primaryWindow.window.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 2, pressure: 0
                    ), "Could not make a double-click.")
                }
                NSApp.postEvent(try event(.leftMouseUp), atStart: true)
                table.mouseDown(with: try event(.leftMouseDown))
                let activated = run.events.filter { $0.handler == 2 }.map(\.node)
                try check(run.changes.map(\.node) == [101],
                          "The double-click did not enter the selection handler.")
                try check(activated == (removed == 101 ? [] : [101]),
                          "Activation followed the old position instead of the double-clicked row.")
            }
        }
    }

    private static func placeholderIsAField() throws {
        try witness([("userSelectPlaceholder", 2)]) { run in
            // A caret field listens to a different event with the same name.
            run.host.apply([0] + AlertTests.elem("ui-text-field", 102, in: 10)
                           + Run.listen("select", 9, at: 102))
            try MainLoop.wait { run.host.pending.posted == 0 }
            try check(run.box.rowModel.pendingRow == nil && run.box.rowModel.node(at: 2)?.id == 102,
                      "The pending intent did not resolve when the field arrived.")
            try check(!run.events.contains { $0.handler == 9 },
                      "A field's text selection handler received a row selection.")
        }
    }
}
