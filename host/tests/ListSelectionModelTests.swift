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
        Case("ListSelectionModelTests.clickStaysBehindWaitingClick") { try clickStaysBehindWaitingClick() },
        Case("ListSelectionModelTests.everyWaitEnds") { try everyWaitEnds() },
        Case("ListSelectionModelTests.slowLoadKeepsItsClick") { try slowLoadKeepsItsClick() },
        Case("ListSelectionModelTests.otherRequestsHoldNothing") { try otherRequestsHoldNothing() },
        Case("ListSelectionModelTests.leavingKeysEndTheWait") { try leavingKeysEndTheWait() },
        Case("ListSelectionModelTests.menuOfAnotherTextActsThere", process: .own) { try menuOfAnotherTextActsThere() },
        Case("ListSelectionModelTests.menuCommandsFollowTheKeys", process: .own) { try menuCommandsFollowTheKeys() },
        Case("ListSelectionModelTests.menuKeyFollowsAWaitingClick", process: .own) { try menuKeyFollowsAWaitingClick() },
        Case("ListSelectionModelTests.everyArrowCounts") { try everyArrowCounts() },
        Case("ListSelectionModelTests.arrowGoesOnAfterASort") { try arrowGoesOnAfterASort() },
        Case("ListSelectionModelTests.typingFollowsAWaitingClick") { try typingFollowsAWaitingClick() },
        Case("ListSelectionModelTests.tokensFollowAWaitingClick") { try tokensFollowAWaitingClick() },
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
        Case("ListSelectionModelTests.rowViewsAreUsedAgain") { try rowViewsAreUsedAgain() },
        Case("ListSelectionModelTests.newFilterStartsAtTheTop") { try newFilterStartsAtTheTop() },
        Case("ListSelectionModelTests.rangeAfterReorderTest") { try rangeAfterReorder() },
        Case("ListSelectionModelTests.rangeBeforeWaitingReorder") { try rangeBeforeWaitingReorder() },
        Case("ListSelectionModelTests.reorderDuringDrag") { try reorderDuringDrag() },
        Case("ListSelectionModelTests.deletionDuringDrag") { try deletionDuringDrag() },
        Case("ListSelectionModelTests.dragEndsOutside") { try dragEndsOutside() },
        Case("ListSelectionModelTests.commandClickRemovesTest") { try commandClickRemoves() },
        Case("ListSelectionModelTests.selectAllIgnoredTest") { try selectAllThroughResponder() },
        Case("ListSelectionModelTests.anchorScrolledAwayTest") { try anchorScrolledAway() },
        Case("ListSelectionModelTests.reverseRangeTest") { try reverseRange() },
        Case("ListSelectionModelTests.rangeSkipsUnselectableRows") { try rangeSkipsUnselectableRows() },
        Case("ListSelectionModelTests.keyboardGoesBackOverABlock") { try keyboardGoesBackOverABlock() },
        Case("ListSelectionModelTests.keyboardWindowEdge") { try keyboardWindowEdge() },
        Case("ListSelectionModelTests.keyboardAfterUnselectableEndpoint") { try keyboardAfterUnselectableEndpoint() },
        Case("ListSelectionModelTests.keyboardAfterMouseRange") { try keyboardAfterMouseRange() },
        Case("ListSelectionModelTests.keyboardRange") { try keyboardRange() },
        Case("ListSelectionModelTests.shiftArrowAfterScrolling") { try shiftArrowAfterScrolling() },
        Case("ListSelectionModelTests.accessibilityKeepsRowsOutsideTheWindow") { try accessibilityKeepsRowsOutsideTheWindow() },
        Case("ListSelectionModelTests.accessibilityStartsAgain") { try accessibilityStartsAgain() },
        Case("ListSelectionModelTests.accessibilityAnchorsWhereItCanRead") { try accessibilityAnchorsWhereItCanRead() },
        Case("ListSelectionModelTests.appClearsInAndOutOfSight") { try appClearsOutOfSight(seen: true) },
        Case("ListSelectionModelTests.appClearsOutOfSight") { try appClearsOutOfSight(seen: false) },
        Case("ListSelectionModelTests.laterAnswerKeepsTheAnchor") { try laterAnswerKeepsTheAnchor() },
        Case("ListSelectionModelTests.onlyTheLastAnswer") { try waitingGestures(eachAnswers: false) },
        Case("ListSelectionModelTests.eachAnswerEndsTheAnchor") { try waitingGestures(eachAnswers: true) },
        Case("ListSelectionModelTests.selectAllTwice") { try selectAllTwice() },
        Case("ListSelectionModelTests.accessibilityTakesOutTheLast") { try accessibilityTakesOutTheLast() },
        Case("ListSelectionModelTests.appClearsTheAnchor") { try appClearsTheAnchor() },
        Case("ListSelectionModelTests.refusedBeforeAJump") { try refusedBeforeAJump() },
        Case("ListSelectionModelTests.selectionMeasuresNothing") { try selectionMeasuresNothing() },
        Case("ListSelectionModelTests.refusedRowsEndTheAnchor") { try refusedRowsEndTheAnchor() },
        Case("ListSelectionModelTests.plainArrowReplaces") { try plainArrowReplaces() },
        Case("ListSelectionModelTests.clickOnOneOfSeveral") { try clickOnOneOfSeveral() },
        Case("ListSelectionModelTests.rangesFollowAppKit") { try rangesFollowAppKit() },
        Case("ListSelectionModelTests.rangeWaitsForItsEnd") { try rangeWaitsForItsEnd() },
        Case("ListSelectionModelTests.longRangeLetsLaterInputFollow") { try longRangeLetsLaterInputFollow() },
        Case("ListSelectionModelTests.longRangeEndsWhenItCannotRead") { try longRangeEndsWhenItCannotRead() },
        Case("ListSelectionModelTests.typingSelectsALoadedRow") { try typingSelectsALoadedRow() },
        Case("ListSelectionModelTests.multiSeededWalk") { try multiSeededWalk() },
        Case("ListSelectionModelTests.dragReplacesRowsOutsideTheWindow") { try dragReplacesRowsOutsideTheWindow() },
        Case("ListSelectionModelTests.dragToTheSameRowsReplaces") { try dragToTheSameRowsReplaces() },
        Case("ListSelectionModelTests.dragOutlivesItsList") { try dragOutlivesItsList() },
        Case("ListSelectionModelTests.dragSelectsOneRow") { try dragSelectsOneRow() },
        Case("ListSelectionModelTests.dragFromTheSelectedRow") { try dragFromTheSelectedRow() },
        Case("ListSelectionModelTests.dragSkipsHeadings") { try dragSkipsHeadings() },
        Case("ListSelectionModelTests.keyboardRangeToTheEnd") { try keyboardRangeToTheEnd() },
        Case("ListSelectionModelTests.toggleKeepsRowsOutsideTheWindow") { try toggleKeepsRowsOutsideTheWindow() },
        Case("ListSelectionModelTests.clickBelowClearsEverything") { try clickBelowClearsEverything() },
        Case("ListSelectionModelTests.doubleClickAfterRemoval") { try doubleClickAfterRemoval() },
        Case("ListSelectionModelTests.placeholderIsAField") { try placeholderIsAField() },
        Case("ListSelectionModelTests.invalidMode", fatalMessage: "ui-list: selection must be none, one or many, got both") {
            try witness([(String, Int)]()) { run in
                run.host.apply([0] + AlertTests.attr("selection", "both", at: 10))
            }
        },
    ] + sectionCases

    private static let sectionCases: [Case] = [
        Case("ListSelectionModelTests.selectedRowBecomesSectionTest") { try selectedRowBecomesSection() },
        Case("ListSelectionModelTests.sectionPolicy") {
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
        var order = 1

        var observed: ItfValue {
            .record(["rows": .list(rows.map(\.observed)), "start": .int(start), "total": .int(total), "order": .int(order)])
        }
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
        var words: [String] { changes.map { String(decoding: $0.payload, as: UTF8.self) } }
        /// The payloads the list received for gestures over several rows.
        var ranges: [String] {
            events.filter { $0.handler == 6 }.map { String(decoding: $0.payload, as: UTF8.self) }
        }
        var finished = true
        let sectionHeaders: String

        init(_ host: Host, sectionHeaders: String = "auto", handlesDeselect: Bool = true) throws {
            self.host = host
            host.requests.begin(1, kind: 0, handler: nil, allowsUpdates: false)
            job = host.requests.open(since: 0)[0]
            host.loads[10] = [job]
            self.sectionHeaders = sectionHeaders
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", 10, in: 0)
            batch += AlertTests.attr("window-start", "0", at: 10)
            batch += AlertTests.attr("view-rows", "0", at: 10)
            batch += AlertTests.attr("view-order", "1", at: 10)
            batch += AlertTests.attr("section-headers", sectionHeaders, at: 10)
            if handlesDeselect { batch += Self.listen("deselect", 3, at: 10) }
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
            if let count { batch += AlertTests.attr("selected-count", String(count), at: 10) }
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
            finished = true
            // Observe after the batch's viewport report and any arriving select have run.
            if settle { try MainLoop.wait { host.pending.posted == 0 } }
        }

        /// What an app that follows the rules holds after the events of the
        /// last gesture, by position. The list never reads this.
        func answer(_ app: IndexSet) throws -> IndexSet {
            try events.reduce(app) { try follow($1, $0) }
        }

        private func follow(_ event: QueuedEvent, _ app: IndexSet) throws -> IndexSet {
            var chosen = app
            let text = String(decoding: event.payload, as: UTF8.self)
            switch event.handler {
            case 1:
                let place = held.start + (try require(held.rows.firstIndex { id($0.key) == event.node }, "No row \(event.node)."))
                if text == "replaced" { chosen = [] }
                if text == "removed" { chosen.remove(place) } else { chosen.insert(place) }
            case 3: chosen = []
            // An app that selects all of the rows it can.
            case 5: chosen = IndexSet(integersIn: 0..<box.rowCount).subtracting(box.rowModel.selection.blocked)
            case 6:
                var words = text.split(separator: "\n").map { $0.split(separator: " ") }
                if words[0][0] == "order" { words.removeFirst() }
                if words[0][0] == "replaced" { chosen = [] }
                for run in words.dropFirst() {
                    let ends = run.suffix(2).compactMap { Int($0) }
                    try check(ends.count == 2, "Bad run \(text).")
                    let first = ends[0], count = ends[1]
                    if run[0] == "removed" { chosen.remove(integersIn: first..<(first + count)) }
                    else { chosen.insert(integersIn: first..<(first + count)) }
                }
            default: break
            }
            return chosen
        }

        /// The selection of an app that answers each gesture in its turn. An
        /// app without one ignores gestures.
        var app: IndexSet? {
            didSet { AlertTests.answer = app == nil ? nil : { [unowned self] event in self.answered(event) } }
        }
        /// What the app makes of the selection a gesture asks for.
        var keeps: (IndexSet) -> IndexSet = { $0 }
        /// The number it sends with its answer, if that is late.
        var says: Int?
        private(set) var problem: Error?

        private func answered(_ event: QueuedEvent) -> [UInt8] {
            guard let app, [1, 3, 5, 6].contains(event.handler) else { return [] }
            do {
                let chosen = keeps(try follow(event, app))
                self.app = chosen
                if count != nil { count = says ?? chosen.count }
                let rows = held.rows.enumerated().map { index, row in
                    Row(key: row.key, wants: !row.section && chosen.contains(held.start + index), section: row.section)
                }
                for row in rows {
                    if let index = next.rows.firstIndex(where: { $0.key == row.key }) { next.rows[index].wants = row.wants }
                }
                return reply(rows)
            } catch {
                problem = error
                return []
            }
        }

        /// The app's answer to a gesture, for the rows the list holds.
        func reply(_ rows: [Row]) -> [UInt8] {
            held.rows = rows
            var batch: [UInt8] = [0]
            if let count { batch += AlertTests.attr("selected-count", String(count), at: 10) }
            for row in rows {
                batch += AlertTests.attr("selected", row.wants ? "true" : "false", at: id(row.key))
                batch += AlertTests.attr("kind", row.section ? "section" : "item", at: id(row.key))
            }
            return batch
        }

        /// The number of rows the app says it has selected.
        var count: Int?

        /// The rows an accessibility client names.
        var named = IndexSet()

        func runs(_ places: some Sequence<ItfValue>, _ verb: String) -> [String] {
            IndexSet(places.compactMap(\.int)).rangeView.map { "\(verb)\($0.lowerBound) \($0.count)" }
        }

        /// A key as AppKit sends it, without a window that has the keyboard.
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
            let event = try require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: host.primaryWindow.window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
            ), "Could not make a key event.")
            if !host.keepKey(named: "keydown", in: host.primaryWindow, give: { [box] in box.table.keyDown(with: event) }) {
                box.table.keyDown(with: event)
            }
        }

        /// Show rows elsewhere, with the selection the app holds.
        func show(_ rows: Range<Int>, _ app: IndexSet, count says: Int? = nil) throws {
            if says != nil || box.allowsMultipleSelection { count = says ?? app.count }
            next.start = rows.lowerBound
            next.rows = rows.map { Row(key: $0, wants: app.contains($0)) }
            try finish()
        }

        /// Make a gesture and let the app follow it. Answers the selection.
        func after(_ app: IndexSet, _ gesture: (Run) throws -> Void) throws -> IndexSet {
            AlertTests.events.removeAll()
            self.app = app
            defer { self.app = nil }
            try gesture(self)
            if let problem { throw problem }
            let sent = events.filter { [1, 3, 6].contains($0.handler) }
            try check(sent.count <= 1, "One gesture sent \(sent.map(\.handler)).")
            let answer = self.app ?? app
            try show(held.start..<(held.start + held.rows.count), answer)
            return answer
        }

        func press(_ chord: String) throws {
            if case .failed(let message) = host.press(chord) { throw ItfProblem(message) }
        }

        func perform(_ action: String, _ value: Int, _ total: Int = 4) throws {
            AlertTests.events.removeAll()
            finished = false
            switch action {
            case "init": finished = true
            // From here on the app does what each gesture asks.
            case "appObeys": app = box.selectedRows
            case "userSelect", "userSelectPlaceholder": box.select(row: value)
            case "engineMany":
                host.apply(commandBatch(AlertTests.attr("selection", "many", at: 10), Self.listen("window", 4, at: 10),
                                        Self.listen("select-range", 6, at: 10),
                                        AlertTests.attr("view-order", String(held.order), at: 10)))
            case "engineHandlesSelectAll":
                host.apply([0] + Self.listen("select-all", 5, at: 10))
            case "userCommandClick": box.select(row: value, gesture: .command)
            case "userShiftClick": box.select(row: value, gesture: .shift)
            case "userDrag":
                box.whileTracking(from: value) {
                    box.table.selectRowIndexes(IndexSet(integersIn: min(value, total)...max(value, total)), byExtendingSelection: false)
                }
            case "userShiftArrow": try key(value > 0 ? 125 : 126, .shift)
            case "userOptionShift": try key(value > 0 ? 125 : 126, [.shift, .option])
            case "userArrow": try key(value > 0 ? 125 : 126, [])
            case "userAccessibility": box.table.selectRowIndexes(named, byExtendingSelection: false)
            // The list learns only how many rows the app has selected elsewhere.
            case "engineSelectsAway", "engineChangesAway":
                finished = true
                host.apply([0] + AlertTests.attr("selected-count", String(try require(count, "No number of rows.")), at: 10))
            case "userSelectAll", "userSelectAllBut": box.table.selectAll(nil)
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
            case "finish", "finishWith", "finishLate": try finish()
            // The rows it drew say the same as before.
            case "engineRefuses": host.apply([0] + AlertTests.attr("selected-count", String(try require(count, "No number of rows.")), at: 10))
            // The replay copies the rows from the model's next table.
            case "engineObeys": break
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
            let nativeHeld = Table(rows: nativeRows, start: box.rowModel.start, total: box.rowCount,
                                   order: Int(host.node(10).attrs["view-order"] ?? "") ?? -1)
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
        try witness([("engineMany", 0), ("userSelect", 0), ("engineSetKind", 0), ("finish", 0)]) { run in
            // The list also reports the rows in sight.
            let asked = run.events.filter { $0.handler != 4 }
            try check(run.selected == -1 && run.box.rowModel.anchorRow == nil && asked.isEmpty,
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
        if flags.intersection([.shift, .command]).isEmpty { NSApp.postEvent(try event(.leftMouseUp), atStart: true) }
        table.mouseDown(with: try event(.leftMouseDown))
    }

    /// Input that comes before the row of a click is heard after it, whether
    /// AppKit follows the mouse or the click changes nothing on the screen.
    private static func clickStaysBehindWaitingClick() throws {
        for native in [false, true] {
            for mode in [[], [("engineMany", 0)]] {
                try witness(mode + [("appObeys", 0)]) { run in
                    // AppKit follows no press in a titled window that is not key.
                    run.host.primaryWindow.window.styleMask = [.borderless]
                    run.giveHeight()
                    try run.perform("userSelectPlaceholder", 2)
                    try check(run.box.rowModel.pendingRow == 2 && run.selected == 0,
                              "The placeholder must be pending while the app's highlight stays put.")
                    if native { try mouseClick(row: 0, in: run) } else { try run.perform("userSelect", 0) }
                    try check(run.box.rowModel.pendingRow == 2, "\(mode), \(native): a click ended one that waits, and \(run.host.primaryWindow.work.inputIgnored) were ignored.")
                    try check(run.changes.isEmpty, "A click overtook one that waits: \(run.changes.map(\.node)).")
                    try run.perform("engineInsertRow", 2)
                    try run.perform("finish", 0)
                    try check(run.changes.map(\.node) == [102, 100] && run.words == ["replaced", "replaced"],
                              "\(mode), \(native): the app heard \(run.words) for \(run.changes.map(\.node)), not both clicks in order.")
                }
            }
        }
    }

    private static let button: UInt32 = 200, field: UInt32 = 210

    /// Click a row that is not here and then a button. Whatever becomes of the
    /// row, the app hears the button after it.
    private static func whileRowLoads(_ wanted: [UInt32], ignored: Int, _ problem: String, in mode: [(String, Int)] = [],
                                      _ end: (Run) throws -> Void) throws {
        try witness(mode) { run in
            run.host.apply([0] + AlertTests.elem("ui-button", button, in: 0) + AlertTests.text("Done", button + 1, in: button)
                           + Run.listen("click", 7, at: button))
            let before = run.host.primaryWindow.work.inputIgnored
            try run.perform("userSelectPlaceholder", 2)
            try require(run.host.node(button).view as? NSButton, "Missing button.").performClick(nil)
            try MainLoop.wait { run.host.pending.posted == 0 }
            // The list asks for the rows meanwhile.
            @MainActor func heard() -> [UInt32] { run.events.filter { $0.handler != 4 }.map(\.node) }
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
        for mode in [[], [("engineMany", 0)]] {
            try whileRowLoads([102, button], ignored: 0, "The row came.", in: mode) { run in
                try run.perform("engineInsertRow", 2)
                try run.perform("finish", 0)
            }
            try whileRowLoads([button], ignored: 1, "The row is a heading.", in: mode) { run in
                try run.perform("engineInsertRow", 2)
                try run.perform("engineSetKind", 2)
                try run.perform("finish", 0)
            }
            try whileRowLoads([button], ignored: 1, "The job failed.", in: mode) { run in
                // Other work goes on, such as the clock of a player.
                run.host.requests.begin(2, kind: 0, handler: nil, allowsUpdates: true, watches: true)
                run.host.requests.finish(run.job)
                run.host.post {}
            }
            try whileRowLoads([button], ignored: 1, "Another question was asked.", in: mode) { run in
                try run.perform("engineReorders", 0)
                try run.perform("finish", 0)
            }
            try whileRowLoads([button], ignored: 1, "The list left the page.", in: mode) { run in
                run.host.apply([0] + AlertTests.remove(10))
            }
            try whileRowLoads([button], ignored: 1, "The person quit.", in: mode) { run in
                try check(run.host.shouldTerminate(keyWindow: nil) == .terminateNow, "A row that loads kept the app from quitting.")
            }
            try whileRowLoads([button], ignored: 1, "The person closed the window.", in: mode) { run in
                try check(run.host.shouldClose(run.host.primaryWindow.window), "A row that loads kept the window open.")
            }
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
                    try run.perform("engineMany", 0)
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
                try run.perform("engineMany", 0)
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
        for (mode, keys) in [([], 4), ([("engineMany", 0)], 4)] {
            try witness(mode.map { ($0.0, $0.1, 8) } + [("engineWindow", 0, 8), ("finish", 0, 8)]) { run in
                try run.perform("appObeys", 0)
                try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the list.")
                for _ in 0..<keys { try run.press("ArrowDown") }
                try check(run.box.rowModel.pendingRangeBounds != nil || run.box.rowModel.pendingRow != nil, "No key waited for a row.")
                for row in 2...7 { try run.perform("engineInsertRow", row, 8) }
                for index in run.next.rows.indices { run.next.rows[index].wants = run.app?.contains(index) == true }
                try run.finish()
                try check(run.app == [4], "\(mode): four presses of Down selected \(run.app.map(Array.init) ?? []), not the fourth row down.")
            }
        }
    }

    /// The person pressed a key at the selected row, wherever that is now.
    private static func arrowGoesOnAfterASort() throws {
        try witness([("engineMany", 0), ("userSelect", 1), ("engineSetSelected", 1), ("finish", 0)]) { run in
            try run.key(125, [])
            try check(run.box.rowModel.pendingRangeBounds != nil && run.changes.isEmpty, "The key did not wait for the next row.")
            try run.perform("engineReorders", 0)
            try run.perform("finish", 0)
            try check(run.changes.map(\.node) == [100] && run.host.primaryWindow.work.inputIgnored == 0,
                      "After the sort Down selected \(run.changes.map(\.node)), not the row below the selected one.")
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

    private static func commandClickPlaceholder() throws {
        // The placeholder itself cannot tell whether the app has selected
        // this key. Decide which change to request from the arriving row.
        for selected in [false, true] {
            try witness([("engineMany", 0), ("userCommandClick", 2)]) { run in
                try check(run.changes.isEmpty && run.box.rowModel.pendingRow == 2,
                          "Command-click guessed the selection of a missing row.")
                try run.perform("engineInsertRow", 2)
                if selected { try run.perform("engineToggleSelected", 2) }
                run.app = selected ? [0, 2] : [0]
                try run.perform("finish", 0)
                try check(run.changes.map(\.node) == [102] && run.words == [selected ? "removed" : "added"],
                          "Command-click did not toggle the arriving row's selection.")
                try check(run.box.rowModel.anchorRow == (selected ? 0 : 2) && run.box.selectedRows.contains(2) != selected,
                          "The deferred Command-click changed no highlight or lost the anchor.")
            }
        }
        try witness([("engineMany", 0), ("userCommandClick", 2), ("engineInsertRow", 2),
                     ("engineSetSelected", 2), ("finish", 0)]) { run in
            try check(run.words == ["removed"] && run.changes.map(\.node) == [102] && run.selected == 2,
                      "Command-click on the only arriving highlight did not take it out.")
        }
    }

    /// Canary: a range by position costs one event and asks for no rows, at any size.
    private static func rangeByPositionIsOneEvent() throws {
        for last in [1_000, 30_000, 900_000] {
            try witness([("engineMany", 0, 1_000_000), ("engineWindow", 0, 1_000_000),
                         ("finish", 0, 1_000_000), ("userSelect", 0, 1_000_000)]) { run in
                try run.perform("userShiftClick", last, 1_000_000)
                try check(run.events.filter { $0.handler != 4 }.map(\.handler) == [6]
                          && run.ranges == ["order 1\nchanged 1000000\nadded 1 \(last)"],
                          "Selecting \(last) rows took more than one event.")
                try check(run.box.rowModel.pendingRangeBounds == nil, "Selecting \(last) rows asked the engine to draw them.")
            }
        }
    }

    /// An accessibility client hands the list a whole new set of rows. It
    /// adds to or takes from those it read, or names others.
    private static func nativeSelectionByPosition() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3),
                     ("engineToggleSelected", 1), ("finish", 0)]) { run in
            for (rows, sent) in [([0, 2, 3], "changed 4\nadded 2 2\nremoved 1 1"), ([2, 3], "replaced 4\n2 2"), ([0, 1, 2, 3], "changed 4\nadded 2 2")] {
                AlertTests.events.removeAll()
                run.box.table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
                try check(run.ranges == ["order 1\n\(sent)"] && run.changes.isEmpty,
                          "A native change to \(rows) sent \(run.ranges) \(run.words).")
                try check(Array(run.box.selectedRows) == [0, 1], "The list displayed the change before the app accepted it.")
            }
            for index in run.next.rows.indices { run.next.rows[index].wants = true }
            try run.finish()
            AlertTests.events.removeAll()
            run.box.table.selectRowIndexes([0, 3], byExtendingSelection: false)
            try check(run.ranges == ["order 1\nchanged 4\nremoved 1 2"] && run.changes.isEmpty,
                      "Taking two rows out sent \(run.ranges) \(run.words).")
        }
    }

    /// Scrolling away takes the clicked row's page. Its place still anchors a
    /// range until the positions mean other rows.
    private static func anchorOutlivesItsPage() throws {
        let away: [(String, Int, Int)] = [("engineMany", 0, 5_000),
                                          ("engineWindow", 0, 5_000), ("finish", 0, 5_000), ("appObeys", 0, 5_000), ("userSelect", 1, 5_000),
                                          ("engineRemoveRow", 0, 5_000), ("engineRemoveRow", 1, 5_000),
                                          ("engineWindow", 2_000, 5_000), ("engineInsertRow", 2, 5_000),
                                          ("finish", 0, 5_000)]
        try witness(away) { run in
            try run.perform("userShiftClick", 3_000, 5_000)
            try check(run.ranges == ["order 1\nchanged 5000\nadded 1 3000"], "The range lost the end that scrolled away.")
        }
        // The row comes back as a new node, in the same place.
        try witness(away + [("engineRemoveRow", 2, 5_000), ("engineWindow", 1, 5_000), ("engineInsertRow", 1, 5_000),
                            ("engineSetSelected", 1, 5_000), ("finish", 0, 5_000)]) { run in
            try run.perform("userShiftClick", 3_000, 5_000)
            try check(run.ranges == ["order 1\nchanged 5000\nadded 2 2999"], "The range lost an end that came back.")
        }
        let changes: [(String, [UInt8])] = [
            ("total", AlertTests.attr("view-rows", "5001", at: 10)),
            ("filter", AlertTests.attr("filter", "a", at: 10)),
            ("order", AlertTests.attr("view-order", "2", at: 10)),
            ("question", AlertTests.elem("ui-list-question", 90, in: 10)),
        ]
        try witness(away) { run in
            for (index, (name, change)) in changes.enumerated() {
                run.host.apply([0] + AlertTests.attr("filter", "", at: 10))
                if index > 0 {
                    // Select row 1 again and scroll it away.
                    for row in run.next.rows { try run.perform("engineRemoveRow", row.key, 5_000) }
                    for row in [0, 1] { try run.perform("engineInsertRow", row, 5_000) }
                    for (action, value, total) in away.dropFirst() { try run.perform(action, value, total) }
                }
                try check(run.box.rowModel.anchorRow == 1, "The list has no anchor before a new \(name).")
                run.host.apply([0] + change)
                try check(run.box.rowModel.anchorRow == nil, "A new \(name) kept an anchor to another row.")
                try run.perform("userShiftClick", 3_000, 5_000)
                try check(run.ranges.isEmpty, "A new \(name) selected a range from another row.")
                // That click waits for its row, which never comes.
                run.box.rowModel.endWait()
                try MainLoop.wait { run.host.pending.posted == 0 }
            }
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

    /// Canary: a highlight, the number of selected rows, a new question and the
    /// name of an order move nothing, so the window is not measured for them.
    private static func selectionMeasuresNothing() throws {
        try witness([("engineMany", 0, 5_000), ("engineWindow", 0, 5_000), ("finish", 0, 5_000)]) { run in
            let count = AlertTests.attr("selected-count", "1", at: 10)
            let order = AlertTests.attr("view-order", "2", at: 10)
            let selected = AlertTests.attr("selected", "true", at: 100)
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
            for (name, change) in [("selected row", selected), ("number of selected rows", count), ("order", order), ("first question", question), ("question", next)] {
                let found = passes(change)
                try check(found == [0, 0], "A changed \(name) laid out the window: \(found).")
            }
            try check(Array(run.box.selectedRows) == [0], "The list did not take in the selected row.")
            // Whichever comes first, a change of the rows is still laid out.
            for change in [count + rows, rows + count] {
                try check(passes(change)[0] > 0, "A changed number of rows did not lay out the window.")
            }
        }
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
            run.host.apply([0] + AlertTests.attr("filter", "a", at: 10) + AlertTests.attr("view-rows", "950", at: 10))
            try check(first() == 0, "A new filter did not start at the top.")
            try check(window.firstResponder === responder, "Going to the top took the keyboard focus.")
            try check(Array(run.box.selectedRows) == [1] && run.events.allSatisfy { $0.handler == 4 },
                      "Going to the top changed the selection.")
        }
    }

    /// The first gesture after a new order names that order and its rows.
    private static func rangeAfterReorder() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0),
                     ("engineReorders", 0), ("finish", 0), ("appObeys", 0), ("userSelect", 0), ("userShiftClick", 2)]) { run in
            try check(run.ranges == ["order 2\nchanged 4\nadded 1 2"], "The range did not name the order just drawn.")
        }
    }

    /// A new order that waits for the run loop cannot change what a gesture
    /// means: its event runs first, with the rows and the order on screen.
    private static func rangeBeforeWaitingReorder() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0),
                     ("userSelect", 0)]) { run in
            AlertTests.events.removeAll()
            let drawn = run.held
            run.next.order += 1
            run.next.rows.reverse()
            run.host.post { try? run.finish(settle: false) }
            run.box.select(row: 2, gesture: .shift)
            try check(run.ranges == ["order \(drawn.order)\nchanged 4\nadded 1 2"], "A waiting order changed the range to \(run.ranges).")
            try MainLoop.wait { run.held.order == drawn.order + 1 }
            AlertTests.events.removeAll()
            run.box.table.selectRowIndexes([1, 2], byExtendingSelection: false)
            try check(run.ranges == ["order \(drawn.order + 1)\nreplaced 4\n1 2"],
                      "The next range did not follow the new order: \(run.ranges).")
        }
    }

    /// AppKit runs its own loop while the mouse is down, and turns apply
    /// there. A worker's answer or a timer can reorder the rows in a drag.
    private static func reorderDuringDrag() throws {
        try drag(expecting: [1, 2, 3]) { run in
            run.next.order += 1
            run.next.rows.reverse()
        }
    }

    /// The row the drag began at can be deleted under it.
    private static func deletionDuringDrag() throws {
        try drag(expecting: [1, 2]) { run in
            run.next.order += 1
            run.next.total = 3
            run.next.rows.remove(at: 1)
        }
    }

    /// A drag that leaves the list extends to its last row.
    private static func dragEndsOutside() throws {
        try drag(outside: true, expecting: [1, 2, 3]) { _ in }
    }

    /// A plain drag means these rows and no others, whatever the app has
    /// selected where the list holds no rows.
    private static func dragReplacesRowsOutsideTheWindow() throws {
        try drag(expecting: [1, 2, 3], away: IndexSet(integersIn: 5_000..<55_000)) { _ in }
    }

    /// AppKit reports no change when the drag ends on the rows it already
    /// highlighted.
    private static func dragToTheSameRowsReplaces() throws {
        try drag(shown: [1, 2, 3], expecting: [1, 2, 3], away: [70]) { _ in }
    }

    /// Command-click takes one row out. The last highlight in the window need
    /// not be the last selected row.
    private static func toggleKeepsRowsOutsideTheWindow() throws {
        try witness([("engineMany", 0, 100), ("engineWindow", 0, 100), ("finish", 0, 100)]) { run in
            let app: IndexSet = [0, 70]
            try mouseClick(row: 0, in: run, flags: .command)
            try check(try run.answer(app) == [70], "Command-click on row 0 left \(Array(try run.answer(app))) selected.")
        }
        try witness([("engineMany", 0, 100), ("engineWindow", 0, 100), ("finish", 0, 100), ("userCommandClick", 2, 100),
                     ("engineInsertRow", 2, 100), ("engineSetSelected", 2, 100), ("finish", 0, 100)]) { run in
            let app: IndexSet = [2, 70]
            try check(try run.answer(app) == [70], "Command-click on an arriving row left \(Array(try run.answer(app))) selected.")
        }
    }

    private static func clickBelowClearsEverything() throws {
        try witness([("engineMany", 0), ("engineSetSelected", -1), ("finish", 0), ("userDeselect", 0)]) { run in
            try check(run.events.map(\.handler) == [3], "A click below the rows sent \(run.events.map(\.handler)).")
        }
    }

    /// A turn can end the drag's reason to exist. AppKit still follows the
    /// mouse to its release, and only rows that remain can be asked for.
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
                run.next.total = 0
                run.next.rows = []
                try? run.finish(settle: false)
            }),
            ("cut short", { run in
                run.next.total = 1
                run.next.rows = [run.next.rows[0]]
                try? run.finish(settle: false)
            }),
        ]
        for (name, change) in changes {
            try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
                _ = try follow(run) { change(run) }
                let known = Set(run.next.rows.map { UInt32($0.key + 100) })
                let odd = run.changes.filter { !known.contains($0.node) }
                try check(odd.isEmpty, "A drag over a list that was \(name) named a row that had gone.")
                if name == "removed" { try check(run.events.isEmpty, "A removed list sent \(run.events.map(\.handler)).") }
                for text in run.ranges {
                    let total = Int(text.split(separator: "\n")[1].split(separator: " ")[1])
                    try check(total == run.next.total, "A list that was \(name) sent \(text).")
                }
            }
        }
    }

    /// The one highlighted row can begin a drag like any other.
    private static func dragFromTheSelectedRow() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            let seen = try follow(run, from: 0) {}
            try check(seen == [0, 1, 2, 3] && run.ranges == ["order 1\nreplaced 4\n0 4"] && run.changes.isEmpty,
                      "A drag from the selected row highlighted \(seen) and sent \(run.ranges) \(run.words).")
        }
    }

    /// Without several rows a drag moves the one highlight.
    private static func dragSelectsOneRow() throws {
        try witness([("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            let seen = try follow(run) {}
            try check(seen == [3], "A drag in a list for one row highlighted \(seen).")
            try check(run.changes.map(\.node) == [103] && run.words == ["replaced"] && run.selected == 0,
                      "The drag sent \(run.words) to \(run.changes.map(\.node)) and shows row \(run.selected).")
        }
    }

    /// Rows can become headings while the drag passes over them.
    private static func dragSkipsHeadings() throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            _ = try follow(run) {
                run.next.rows[2].section = true
                try? run.finish(settle: false)
            }
            try check(run.ranges == ["order 1\nreplaced 4\n1 1\n3 1"] && run.changes.isEmpty,
                      "A drag over a heading sent \(run.ranges) \(run.words).")
        }
    }

    /// Shift and Option with an arrow reach the end of the list, past the
    /// rows it holds, from the first selected row of the block.
    private static func keyboardRangeToTheEnd() throws {
        try witness([("engineMany", 0, 100), ("engineWindow", 0, 100), ("finish", 0, 100), ("userSelect", 0, 100)]) { run in
            AlertTests.events.removeAll()
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the list.")
            _ = run.host.press("opt+shift+ArrowDown")
            try check(run.ranges == ["order 1\nreplaced 100\n0 100"], "Shift-Option-Down sent \(run.ranges) \(run.words).")
        }
    }

    /// Press on row 1 and drag to row 3 or below the list, with a turn on the
    /// way. The app is asked for the rows highlighted at the release and no
    /// others, by their place in the order on screen, and the list shows the
    /// app's answer again.
    private static func drag(outside: Bool = false, shown: Set<Int> = [0], expecting rows: [Int], away: IndexSet = [],
                             _ change: @escaping @MainActor (Run) -> Void) throws {
        try witness([("engineMany", 0), ("engineInsertRow", 2), ("engineInsertRow", 3), ("finish", 0)]) { run in
            if !away.isEmpty { try run.perform("engineWindow", 0, 60_000) }
            for index in run.next.rows.indices { run.next.rows[index].wants = shown.contains(index) }
            try run.finish()
            let seen = try follow(run, outside: outside) {
                change(run)
                try? run.finish(settle: false)
            }
            try check(seen == rows, "The drag highlighted \(seen) at its release.")
            let app = run.held.rows.indices.filter { run.held.rows[$0].wants }
            let answer = try run.answer(away.union(IndexSet(app)))
            try check(answer == IndexSet(rows), "The drag highlighted \(rows) and left \(answer.count) rows selected.")
            let expected = ["order \(run.held.order)", "replaced \(run.held.total)"]
                + IndexSet(seen).rangeView.map { "\($0.lowerBound) \($0.count)" }
            let sent = seen.count == 1
                ? run.words == ["replaced"] && run.changes.map(\.node) == [UInt32(100 + run.held.rows[seen[0]].key)]
                : run.ranges == [expected.joined(separator: "\n")] && run.changes.isEmpty
            try check(sent, "The drag highlighted \(seen) and sent \(run.ranges) \(run.words).")
            try check(Array(run.box.selectedRows) == app, "The list shows \(Array(run.box.selectedRows)) and not the app's \(app).")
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
        try check(arrived, "The turn did not arrive while AppKit followed the mouse: step \(step), highlighted \(Array(run.box.selectedRows)), sent \(run.ranges) \(run.words).")
        return seen
    }

    private static func shiftPastWindow() throws {
        try witness([("engineMany", 0), ("userSelect", 0), ("userShiftClick", 3)]) { run in
            try check(run.ranges == ["order 1\nchanged 4\nadded 1 3"] && run.changes.isEmpty,
                      "The range did not reach the list as one event over its unselected rows.")
            try check(run.box.rowModel.pendingRangeBounds == nil && run.selected == 0,
                      "The range asked for its rows or displayed them before the app accepted it.")
            // The keyboard continues from the clicked row once it arrives.
            for index in [2, 3] { try run.perform("engineInsertRow", index) }
            for index in 1...3 { try run.perform("engineToggleSelected", index) }
            try run.perform("finish", 0)
            try check(run.events.isEmpty && Array(run.box.selectedRows) == [0, 1, 2, 3], "The accepted range echoed.")
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the list.")
            _ = run.host.press("shift+Space")
            try check(run.changes.map(\.node) == [103] && run.words == ["removed"],
                      "The clicked row did not take the keyboard lead when it arrived.")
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
            try check(run.box.rowModel.anchorRow == 0 && run.box.selectedRows.isEmpty,
                      "An off-window row lost its place as the anchor or kept its highlight.")
            try mouseClick(row: 1, in: run, flags: .shift)
            try check(run.ranges == ["order 1\nchanged 4\nadded 0 2"] && run.changes.isEmpty,
                      "Native Shift-click did not reach back to the anchor outside the window.")
            try run.perform("engineWindow", 0)
            run.next.rows = [Row(key: 0, wants: true), Row(key: 1)]
            try run.perform("finish", 0)
            try check(Array(run.box.selectedRows) == [0], "An incoming window lost the app's stored selection.")
        }
    }

    private static func reverseRange() throws {
        try AlertTests.withHost { host in
            let run = try Run(host)
            try run.perform("engineMany", 0)
            try run.perform("engineWindow", 20_000, 30_000)
            try run.perform("engineInsertRow", 0)
            try run.perform("finish", 0)
            try run.perform("appObeys", 0)
            try run.perform("userSelect", 20_000)
            try run.perform("userShiftClick", 1)
            try check(run.ranges == ["order 1\nchanged 30000\nadded 1 19999"], "The reverse range did not reach both of its ends.")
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

    private static func keyboardGoesBackOverABlock() throws {
        try witness([("engineMany", 0, 4), ("engineInsertRow", 2, 4), ("engineInsertRow", 3, 4), ("finish", 0, 4)],
                    deferredWindow: false) { run in
            try run.perform("appObeys", 0)
            try mouseClick(row: 2, in: run, flags: .command)
            AlertTests.events.removeAll()
            _ = run.host.press("shift+ArrowUp")
            try check(run.words == ["added"], "The first key did not add row 1.")
            AlertTests.events.removeAll()
            _ = run.host.press("shift+ArrowUp")
            try check(run.changes.isEmpty, "The key went past the first row.")
            // The range grew into the block of row 0, and AppKit takes the
            // block back from its far end.
            for row in [0, 1] {
                AlertTests.events.removeAll()
                _ = run.host.press("shift+ArrowDown")
                try check(run.changes.map(\.node) == [UInt32(100 + row)] && run.words == ["removed"],
                          "Going back sent \(run.words) to \(run.changes.map(\.node)), not row \(row).")
            }
        }
    }

    private static func keyboardWindowEdge() throws {
        try witness([("engineMany", 0, 4), ("engineSetSelected", 1, 4), ("finish", 0, 4)],
                    deferredWindow: false) { run in
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus windowed rows.")
            _ = run.host.press("shift+ArrowDown")
            try check(run.box.rowModel.pendingRangeBounds == 0...3, "The key did not ask for the rows around the next one.")
            try run.perform("rangeAsksWindow", 0)
            try run.perform("engineInsertRow", 2)
            try run.perform("engineInsertRow", 3)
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
            run.host.apply([0] + AlertTests.elem("ui-row", 102, in: 10)
                + AlertTests.attr("selected", "true", at: 101))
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
            try run.perform("appObeys", 0)

            @MainActor
            func press(_ chord: String, _ index: Int, _ word: String) throws {
                AlertTests.events.removeAll()
                if case .failed(let message) = run.host.press(chord) { throw ItfProblem(message) }
                try check(run.changes.map(\.node) == [UInt32(100 + index)] && run.words == [word],
                          "The keyboard lead sent the wrong delta for \(chord).")
                try check(run.box.selectedRows.contains(index) == (word == "added"),
                          "The highlight did not follow the app's answer.")
            }
            try press("shift+ArrowDown", 2, "added")
            try press("shift+ArrowDown", 3, "added")
            try press("shift+ArrowUp", 3, "removed")
            try press("shift+Space", 2, "removed")
            try press("shift+ArrowDown", 3, "added")
            try check(Array(run.box.selectedRows) == [0, 3], "The keyboard could not select disjoint rows.")
        }
    }

    /// AppKit's rule for Shift-click, one row at a time.
    private static func shiftClicked(_ selected: Set<Int>, from anchor: Int, to row: Int) -> Set<Int> {
        var rest = selected
        for place in [anchor, row] {
            var up = place, down = place - 1
            while selected.contains(up) { rest.remove(up); up += 1 }
            while selected.contains(place), selected.contains(down) { rest.remove(down); down -= 1 }
        }
        return rest.union(min(anchor, row)...max(anchor, row))
    }

    private static func multiSeededWalk() throws {
        try many(total: 8, rows: 0..<8, app: [0]) { run in
            var seed: UInt64 = 11
            var anchor: Int?
            var held: Set<Int> = [0]
            var walk = Coverage()
            for _ in 0..<150 {
                seed = seed &* 6364136223846793005 &+ 1
                let index = Int(seed >> 32) % 8
                let known = held
                let action = ["userSelect", "userCommandClick", "userShiftClick"][Int(seed % 3)]
                switch action {
                case "userCommandClick":
                    if held.contains(index) {
                        held.remove(index)
                        anchor = held.filter { $0 > index }.min() ?? held.max()
                    } else {
                        held.insert(index)
                        anchor = index
                    }
                case "userShiftClick":
                    if anchor == nil {
                        var first = held.max() ?? 0
                        while held.contains(first - 1) { first -= 1 }
                        anchor = first
                    }
                    held = shiftClicked(held, from: anchor ?? 0, to: index)
                default:
                    anchor = index
                    held = [index]
                }
                let refuses = seed.isMultiple(of: 7)
                walk.reach("\(action), \(refuses ? "refused" : "answered"), \(known == held ? "changes nothing" : "changes rows")")
                run.app = refuses ? nil : IndexSet(known)
                try run.perform(action, index)
                try check(try run.answer(IndexSet(known)) == IndexSet(held),
                          "\(action) \(index) on \(known.sorted()) sent \(run.ranges) \(run.words), not \(held.sorted()).")
                try check(run.events.count == (action == "userSelect" || known != held ? 1 : 0) && Set(run.box.selectedRows) == (refuses ? known : held),
                          "\(action) \(index) sent \(run.events.count) events or the highlight isn't the app's.")
                if refuses, known != held {
                    held = known
                    if let row = anchor, !held.contains(row) { anchor = nil }
                }
            }
            try walk.requireAll(["userSelect", "userCommandClick", "userShiftClick"].flatMap { action in
                ["refused", "answered"].map { "\(action), \($0), changes rows" }
            } + ["userShiftClick, answered, changes nothing"])
        }
    }

    /// A list for several rows that holds some of them, and an app that keeps `app`.
    private static func many(total: Int, rows: Range<Int>, app: IndexSet, handlesDeselect: Bool = true,
                             _ verify: (Run) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: true, nativeKeys: true) { host in
            let run = try Run(host, handlesDeselect: handlesDeselect)
            try run.perform("engineMany", 0)
            run.next.total = total
            try run.show(rows, app)
            try check(host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the list.")
            AlertTests.events.removeAll()
            try verify(run)
        }
    }

    /// Shift-arrow continues from a row that scrolled away, once it is back.
    private static func shiftArrowAfterScrolling() throws {
        // AppKit starts at the first row when it sees no highlight.
        try many(total: 10_000, rows: 5_000..<5_040, app: [100, 5_000]) { run in
            try run.show(80..<120, [100, 5_000])
            var app = try run.after([100, 5_000]) { try $0.perform("userCommandClick", 103) }
            try run.show(0..<40, app)
            app = try run.after(app) { try $0.press("shift+ArrowDown") }
            try check(app == [100, 103, 5_000], "Shift-Down with the first rows in sight left \(Array(app)).")
        }
        try many(total: 10_000, rows: 0..<40, app: []) { run in
            var app = try run.after([]) { try $0.perform("userCommandClick", 1) }
            try run.show(5_000..<5_040, app)
            app = try run.after(app) { try $0.perform("userCommandClick", 5_000) }
            try run.show(8_000..<8_040, app)
            app = try run.after(app) { try $0.press("shift+ArrowDown") }
            try check(app == [1, 5_000], "Shift-Down with the selection out of sight left \(Array(app)).")
            AlertTests.events.removeAll()
            try run.press("shift+ArrowDown")
            try run.show(4_900..<5_100, app)
            app = try run.answer(app)
            try check(app == [1, 5_000, 5_001], "Shift-Down left \(Array(app)) when its row arrived.")
        }
    }

    /// An accessibility client adds to the rows it reads or takes some out, and
    /// rows outside the window stay. When none of those it read stays, it names
    /// a new selection.
    private static func accessibilityKeepsRowsOutsideTheWindow() throws {
        try many(total: 100, rows: 0..<20, app: [5, 6, 70]) { run in
            var app: IndexSet = [5, 6, 70]
            for (rows, expected) in [([5], [5, 70]), ([3, 5], [3, 5, 70]), ([3, 4], [3, 4, 70]), ([8], [8])] as [(IndexSet, IndexSet)] {
                app = try run.after(app) { $0.box.table.selectRowIndexes(rows, byExtendingSelection: false) }
                try check(app == expected, "Selecting \(Array(rows)) through accessibility left \(Array(app)).")
            }
        }
    }

    /// A new selection through accessibility lets go of rows that nothing
    /// announced.
    private static func accessibilityStartsAgain() throws {
        for (shown, rows) in [([], [3]), ([5], [3]), ([5], []), ([5, 6], [])] as [(IndexSet, IndexSet)] {
            try many(total: 100, rows: 0..<20, app: shown.union([70])) { run in
                let app = try run.after(shown.union([70])) { $0.box.table.selectRowIndexes(rows, byExtendingSelection: false) }
                try check(app == rows, "Selecting \(Array(rows)) while \(Array(shown)) was highlighted left \(Array(app)).")
            }
        }
    }

    /// The next range starts at a row the client named, or at one it can read.
    private static func accessibilityAnchorsWhereItCanRead() throws {
        for (shown, rows, expected) in [([5], [3, 5], [3, 4, 5, 6, 7, 8, 70]), ([2, 5], [2], [2, 3, 4, 5, 6, 7, 8, 70])]
            as [(IndexSet, IndexSet, IndexSet)] {
            try many(total: 100, rows: 0..<20, app: shown) { run in
                try run.show(60..<80, shown)
                var app = try run.after(shown) { try $0.perform("userCommandClick", 70) }
                try run.show(0..<20, app)
                app = try run.after(app) { $0.box.table.selectRowIndexes(rows, byExtendingSelection: false) }
                app = try run.after(app) { try $0.perform("userShiftClick", 8) }
                try check(app == expected, "A range after \(Array(rows)) through accessibility left \(Array(app)).")
            }
        }
    }

    /// The app can clear the selection by itself, such as with a button. A
    /// range must not start at a row it let go out of sight. When no row the
    /// list holds was selected (`seen` is false), only the number tells.
    private static func appClearsOutOfSight(seen: Bool) throws {
        for gesture in ["shift", "option"] {
            try many(total: 10_000, rows: 0..<40, app: []) { run in
                var app: IndexSet
                if seen {
                    try run.perform("engineHandlesSelectAll", 0)
                    app = try run.after([]) { try $0.perform("userSelectAll", 0) }
                } else {
                    app = try run.after([]) { try $0.perform("userSelect", 5) }
                    app = try run.after(app) { try $0.perform("userShiftClick", 200) }
                    try run.show(1_000..<1_040, app)
                }
                try run.show(run.held.start..<(run.held.start + 40), app)
                // The app's own Select None.
                try run.show(run.held.start..<(run.held.start + 40), [])
                try run.show(5_000..<5_040, [])
                if gesture == "shift" {
                    app = try run.after([]) { try $0.perform("userShiftClick", 5_010) }
                    try check(app == [5_010], "A range after Select None (seen: \(seen)) left \(app.count) rows from \(app.first ?? -1).")
                } else {
                    app = try run.after([]) { try $0.press("opt+shift+ArrowDown") }
                    try check(app.isEmpty, "Shift-Option-Down after Select None (seen: \(seen)) left \(app.count) rows from \(app.first ?? -1).")
                }
            }
        }
    }

    /// An app that asks a worker which rows a range means answers later. The
    /// anchor stays meanwhile, whatever else arrives.
    private static func laterAnswerKeepsTheAnchor() throws {
        try many(total: 10_000, rows: 0..<40, app: []) { run in
            let app = try run.after([]) { try $0.perform("userSelect", 5) }
            try run.show(1_000..<1_040, app)
            // The page shows the range at once, and its number comes later. A
            // heading in the range makes it one less.
            run.app = app
            run.says = 1
            try run.perform("userShiftClick", 1_010)
            let answer = try require(run.app, "No answer.")
            run.app = nil
            try run.show(1_000..<1_040, answer, count: 1)
            try run.show(2_000..<2_040, answer, count: 1)
            try run.show(2_000..<2_040, answer, count: answer.count - 1)
            try check(run.box.rowModel.anchorRow == 5, "The answer took the anchor away.")
            try run.show(1_000..<1_040, answer, count: answer.count - 1)
            AlertTests.events.removeAll()
            try run.perform("userShiftClick", 1_005)
            try check(try run.answer(answer) == IndexSet(5...1_005), "The next range did not start at row 5: \(run.ranges).")
        }
    }

    /// An app that asks a worker once for all the waiting gestures sends only
    /// the last number. One that sends each in turn costs the user the anchor,
    /// and no range then starts at a row it can't be sure of.
    private static func waitingGestures(eachAnswers: Bool) throws {
        try many(total: 10_000, rows: 0..<40, app: []) { run in
            var app = try run.after([]) { try $0.perform("userSelect", 5) }
            try run.show(1_000..<1_040, app)
            var counts: [Int] = []
            run.app = app
            run.says = 1
            for row in [1_010, 1_020, 1_010] {
                try run.perform("userShiftClick", row)
                app = try require(run.app, "No answer.")
                counts.append(app.count)
            }
            run.app = nil
            run.says = nil
            try check(app == IndexSet(5...1_010), "The waiting gestures left \(app.count) rows.")
            for count in eachAnswers ? counts : [app.count] { try run.show(1_000..<1_040, app, count: count) }
            try check(run.box.rowModel.anchorRow == (eachAnswers ? nil : 5), "The anchor is \(String(describing: run.box.rowModel.anchorRow)).")
            app = try run.after(app) { try $0.perform("userShiftClick", 1_005) }
            try check(app == (eachAnswers ? [1_005] : IndexSet(5...1_005)), "The next range left \(app.count) rows.")
        }
    }

    /// The second Select All changes no number. The app leaves out the headings,
    /// which the list has not all seen, and later keeps fewer rows by itself.
    private static func selectAllTwice() throws {
        try many(total: 750, rows: 0..<40, app: []) { run in
            try run.perform("engineHandlesSelectAll", 0)
            var app = try run.after([]) { try $0.perform("userSelect", 5) }
            run.keeps = { _ in IndexSet(0..<700) }
            for _ in 0..<2 { app = try run.after(app) { try $0.perform("userSelectAll", 0) } }
            run.keeps = { $0 }
            try run.show(500..<540, app)
            app = IndexSet(450..<700)
            try run.show(500..<540, app)
            app = try run.after(app) { try $0.perform("userShiftClick", 510) }
            try check(app == [510], "A range after the app kept fewer rows left \(app.count) rows from \(app.first ?? -1).")
        }
    }

    /// Without a handler for `deselect`, taking out the last highlight through
    /// accessibility leaves no rows, and none that a range could start at.
    private static func accessibilityTakesOutTheLast() throws {
        try many(total: 100, rows: 0..<20, app: [], handlesDeselect: false) { run in
            var app = try run.after([]) { try $0.perform("userSelect", 5) }
            try run.show(60..<80, app)
            app = try run.after(app) { try $0.perform("userCommandClick", 70) }
            try run.show(0..<20, app)
            app = try run.after(app) { $0.box.table.selectRowIndexes([], byExtendingSelection: false) }
            let ranges = run.ranges
            app = try run.after(app) { try $0.perform("userShiftClick", 8) }
            // With nothing selected AppKit starts at the first row.
            try check(app == IndexSet(0...8), "A range after the last highlight went left \(Array(app)).")
            try check(ranges == ["order 1\nreplaced 100"], "Taking out the last highlight sent \(ranges).")
        }
    }

    /// The app clears its selection while the anchor is in sight.
    private static func appClearsTheAnchor() throws {
        try many(total: 10_000, rows: 0..<40, app: []) { run in
            _ = try run.after([]) { try $0.perform("userSelect", 5) }
            try run.show(0..<40, [])
            try run.show(5_000..<5_040, [])
            let app = try run.after([]) { try $0.perform("userShiftClick", 5_010) }
            try check(app == [5_010], "A range after the app cleared its selection left \(app.count) rows from \(app.first ?? -1).")
        }
    }

    /// The app refuses a click and draws nothing. The row then leaves the
    /// window, and the number of selected rows is as before.
    private static func refusedBeforeAJump() throws {
        try many(total: 10_000, rows: 0..<40, app: []) { run in
            var app = try run.after([]) { try $0.perform("userSelect", 5) }
            try run.show(1_000..<1_040, app)
            try run.perform("userSelect", 1_005)
            try run.show(3_000..<3_040, app)
            app = try run.after(app) { try $0.perform("userShiftClick", 3_005) }
            try check(app == [3_005], "A range after a refused click left \(app.count) rows from \(app.first ?? -1).")
        }
    }

    /// An app can refuse a range, or a part of it. Then the number or a row
    /// is not what the list expects, and the next range starts again.
    private static func refusedRowsEndTheAnchor() throws {
        for kept in [IndexSet(70...110), [5]] { try many(total: 1_000, rows: 0..<60, app: []) { run in
            var app = try run.after([]) { try $0.perform("userSelect", 5) }
            try run.show(100..<140, app)
            run.keeps = { _ in kept }
            app = try run.after(app) { try $0.perform("userShiftClick", 110) }
            run.keeps = { $0 }
            try check(run.box.rowModel.anchorRow == nil, "The list kept an anchor the app had refused.")
            app = try run.after(app) { try $0.perform("userShiftClick", 105) }
            try check(app == [105], "A range from a refused anchor left \(app.count) rows.")
        } }
    }

    /// An arrow alone replaces the selection, also at the end of the list,
    /// where it changes no highlight.
    private static func plainArrowReplaces() throws {
        try many(total: 100, rows: 60..<100, app: [2, 99]) { run in
            for (chord, app, expected) in [("ArrowDown", [2, 99], 99), ("ArrowUp", [2, 99], 98), ("opt+ArrowDown", [2, 80], 99)]
                as [(String, IndexSet, Int)] {
                try run.show(60..<100, app)
                run.box.rowModel.setAnchor(app.last)
                let answer = try run.after(app) { try $0.press(chord) }
                try check(answer == [expected], "\(chord) on \(Array(app)) left \(Array(answer)).")
            }
        }
    }

    /// AppKit waits before it answers a click on one of several highlights,
    /// in case a second click comes. The rows outside the window can't wait.
    private static func clickOnOneOfSeveral() throws {
        try many(total: 100, rows: 0..<20, app: []) { run in
            // AppKit follows no press in a titled window that is not key.
            run.host.primaryWindow.window.styleMask = [.borderless]
            run.giveHeight()
            try check(run.host.primaryWindow.window.makeFirstResponder(run.box.table), "Could not focus the list.")
            for flags: NSEvent.ModifierFlags in [[], .control] {
                for row in [2, 1] {
                    let start: IndexSet = row == 2 ? [1, 2, 3, 70] : [1, 70]
                    try run.show(0..<20, start)
                    let app = try run.after(start) { try mouseClick(row: row, in: $0, flags: flags) }
                    try check(app == [row], "A click on row \(row) of \(Array(start)) left \(Array(app)).")
                }
            }
        }
    }

    /// The selections are AppKit's own for the same gestures.
    private static func rangesFollowAppKit() throws {
        enum Act { case click(Int), command(Int), shift(Int), key(String) }
        let cases: [(String, [Act], IndexSet)] = [
            ("shorter", [.click(10), .shift(20), .shift(15)], IndexSet(10...15)),
            ("across the anchor", [.click(10), .shift(20), .shift(5)], IndexSet(5...10)),
            ("beside another row", [.click(2), .command(10), .shift(15), .shift(12)], [2, 10, 11, 12]),
            ("into another block", [.click(2), .shift(4), .command(10), .shift(12), .shift(3)], IndexSet(3...10)),
            ("from a row taken out", [.click(2), .shift(6), .command(4), .shift(8)], [2, 3, 5, 6, 7, 8]),
            ("back with the keys", [.click(10), .shift(12), .key("shift+ArrowUp"), .key("shift+ArrowUp"), .key("shift+ArrowUp")], [9, 10]),
            ("into a block with the keys", [.click(5), .shift(6), .command(3), .key("shift+ArrowDown"), .key("shift+ArrowUp")], [3, 4, 5]),
            ("to the end", [.click(2), .command(10), .shift(12), .key("opt+shift+ArrowDown")], IndexSet(10...29)),
            ("to the start", [.click(2), .command(10), .shift(12), .key("opt+shift+ArrowUp")], IndexSet(0...12)),
        ]
        // Each begins with a click, which replaces what the last one left.
        for total in [30, 100_000] {
            // The app selected a row that the list never saw.
            let away: IndexSet = total == 30 ? [] : [70_000]
            try many(total: total, rows: 0..<30, app: away) { run in
                for (name, acts, expected) in cases where total == 30 || !name.hasPrefix("to the") {
                    try run.show(0..<30, away)
                    var app = away
                    for act in acts {
                        app = try run.after(app) { run in
                            switch act {
                            case .click(let row): try run.perform("userSelect", row)
                            case .command(let row): try run.perform("userCommandClick", row)
                            case .shift(let row): try run.perform("userShiftClick", row)
                            case .key(let chord): try run.press(chord)
                            }
                        }
                    }
                    try check(app == expected, "A range \(name) of \(total) rows left \(Array(app.prefix(40))).")
                }
            }
        }
    }

    /// A range to a row that has yet to load waits for it, because only the
    /// row can say if a block ends there.
    private static func rangeWaitsForItsEnd() throws {
        try many(total: 1_000, rows: 0..<30, app: []) { run in
            var app = try run.after([]) { try $0.perform("userCommandClick", 5) }
            app = try run.after(app) { try $0.perform("userShiftClick", 500) }
            try check(app == [5], "The range did not wait for its last row: \(Array(app.prefix(5))).")
            // Shift-click the same row again. Each click counts, so the app
            // has to answer the first before the list reads the second.
            run.app = app
            try run.perform("userShiftClick", 500)
            try run.show(400..<600, app)
            app = run.app ?? []
            try check(app == IndexSet(5...500), "The range left \(app.count) rows when its end arrived: \(run.ranges) \(run.words).")
        }
    }

    /// Press Shift-Down in a block whose end is far away, and then a button. The
    /// app answers each request until it hears the button.
    private static func whileABlockIsRead(_ answer: (Run, ClosedRange<Int>, Int) throws -> Void) throws -> (heard: [UInt32], ignored: Int, requests: Int) {
        var requests = 0, ignored = 0, heard: [UInt32] = []
        try many(total: 1_000, rows: 0..<30, app: block) { run in
            let button: UInt32 = 50_000
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-button", button, in: 0)
            batch += AlertTests.text("Done", button + 1, in: button)
            batch += Run.listen("click", 7, at: button)
            run.host.apply(batch)
            let before = run.host.primaryWindow.work.inputIgnored
            try run.press("shift+ArrowDown")
            try require(run.host.node(button).view as? NSButton, "Missing button.").performClick(nil)
            try MainLoop.wait { run.host.pending.posted == 0 }
            @MainActor func gestures() -> [UInt32] { run.events.map(\.handler).filter { $0 != 4 } }
            try check(gestures().isEmpty && run.box.rowModel.pendingRangeBounds != nil, "The button overtook the range: \(gestures()).")
            while requests < 100, let rows = run.box.rowModel.pendingRangeBounds {
                requests += 1
                try answer(run, rows, requests)
                try MainLoop.wait { run.host.pending.posted == 0 }
            }
            heard = gestures()
            ignored = Int(run.host.primaryWindow.work.inputIgnored - before)
            try check(run.host.turnQueue.queued.isEmpty, "Input was left in the queue.")
        }
        return (heard, ignored, requests)
    }

    private static let block = IndexSet(0..<900)

    private static func longRangeLetsLaterInputFollow() throws {
        let read = try whileABlockIsRead { run, rows, _ in try run.show(rows.lowerBound..<(rows.upperBound + 1), block) }
        try check(read.heard == [1, 7] && read.ignored == 0, "The app heard \(read.heard), and \(read.ignored) left a trace.")
        // Each request after the first brings 41 rows that the list didn't know.
        try check(read.requests <= 23, "The list asked \(read.requests) times for 870 rows.")
    }

    private static func longRangeEndsWhenItCannotRead() throws {
        let ends: [(String, Int, (Run, ClosedRange<Int>, Int) throws -> Void)] = [
            ("The rows changed places each time.", 3, { run, _, _ in
                run.next.order += 1
                try run.show(0..<30, block)
            }),
            ("The app changed its selection each time.", 3, { run, rows, turn in
                try run.show(rows.lowerBound..<(rows.upperBound + 1), block, count: 900 + turn)
            }),
            ("The second request failed.", 2, { run, rows, turn in
                if turn == 1 { return try run.show(rows.lowerBound..<(rows.upperBound + 1), block) }
                run.host.requests.finish(run.job)
                run.host.post {}
            }),
        ]
        for (problem, requests, answer) in ends {
            let read = try whileABlockIsRead(answer)
            try check(read.heard == [7] && read.ignored == 1 && read.requests == requests,
                      "\(problem) After \(read.requests) requests the app heard \(read.heard), and \(read.ignored) left a trace.")
        }
    }

    /// Typing selects the first loaded row that starts with the text, and
    /// makes no views to find it.
    private static func typingSelectsALoadedRow() throws {
        try many(total: 100_000, rows: 0..<30, app: [2, 70_000]) { run in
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
            var app = try run.answer([2, 70_000])
            try check(app.count == 1 && (app.first ?? 0) % 3 == 2 && run.changes.count == 1, "Typing left \(Array(app)).")
            try check(run.box.rowViewRequests - views < 60, "Typing made \(run.box.rowViewRequests - views) row views.")
            // AppKit's own search asks for a view of every row before it gives up.
            AlertTests.events.removeAll()
            try type("z", 6)
            app = try run.answer([2, 70_000])
            try check(app == [2, 70_000], "Typing a letter that starts no row left \(Array(app)).")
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
        try withoutActuallyEscaping(report) { report in
            try AlertTests.withHost { host in try Replay(file, trace, Run(host), report).play() }
        }
        return trace.states.count - 1
    }

    /// The app answers a gesture in the gesture's own turn, so the steps from a
    /// gesture to its answer run inside that turn.
    @MainActor
    private final class Replay {
        private enum Turn { case answered, refused, ignored }

        private let file: URL
        private let trace: ItfTrace
        private let run: Run
        private let report: (ReplayEvent) throws -> Void
        private var index = 0
        /// How the turn of the last gesture ended.
        private var turn: Turn?
        private var problem: Error?

        init(_ file: URL, _ trace: ItfTrace, _ run: Run, _ report: @escaping (ReplayEvent) throws -> Void) {
            self.file = file
            self.trace = trace
            self.run = run
            self.report = report
        }

        func play() throws {
            AlertTests.answer = { [unowned self] event in self.answer(event) }
            while index < trace.states.count {
                try step()
                index += 1
            }
        }

        private func step() throws {
            turn = nil
            try perform()
            if let problem { throw problem }
            switch turn {
            case nil, .refused: try compare()
            // The turn compared its own steps.
            case .ignored: break
            // The rows are as the app answered. Others can take their place now.
            case .answered: try step()
            }
        }

        private func answer(_ event: QueuedEvent) -> [UInt8] {
            guard run.box.allowsMultipleSelection, [1, 3, 5, 6].contains(event.handler) else { return [] }
            do {
                try compare()
                turn = .ignored
                while index + 1 < trace.states.count {
                    let action = try trace.state(at: index + 1).action
                    if action.hasPrefix("finish") {
                        index += 1
                        turn = .answered
                        run.count = try state()["count"]?.int
                        return run.reply(run.held.rows.map { row in run.next.rows.first { $0.key == row.key } ?? row })
                    }
                    if action == "engineRefuses" {
                        index += 1
                        turn = .refused
                        AlertTests.events.removeAll()
                        run.finished = false
                        return run.reply(run.held.rows)
                    }
                    guard ["engineObeys", "engineSetSelected", "engineToggleSelected", "engineReorders", "engineSetKind",
                           "engineInsertRow", "engineRemoveRow", "engineWindow", "windowDropsRows"].contains(action) else { break }
                    index += 1
                    try perform()
                    try compare()
                }
            } catch { problem = error }
            return []
        }

        private func state() throws -> [String: ItfValue] {
            guard case .record(let envelope) = try trace.state(at: index).values, case .record(let state) = envelope["state"] else {
                throw ItfProblem("Missing list selection state.")
            }
            return state
        }

        /// The event is compared by its text, and the list never learns the rest.
        private func expected() throws -> ItfValue {
            .record(try state().filter { ![
                "event", "away", "wished", "seen", "blocked", "believed", "observed", "quiet",
                "count", "fewest", "most", "owed", "asking", "handlesSelectAll", "scrollRow",
            ].contains($0.key) })
        }

        private func perform() throws {
            let step = try trace.state(at: index), state = try state()
            try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                           problem: "Swift stopped during \(step.action)", expected: try expected().description,
                                           observed: run.observed, stopped: true).description))
            try failing {
                let value = ["index", "key", "start", "direction"].lazy.compactMap { step.picks[$0]?.int }.first ?? 0
                if case .set(let rows) = step.picks["rows"] { run.named = IndexSet(rows.compactMap(\.int)) }
                if case .text("many") = state["mode"] { run.count = state["count"]?.int }
                try run.perform(step.action, value, step.picks["total"]?.int ?? step.picks["last"]?.int ?? 4)
                if step.action == "engineObeys", case .record(let table) = state["next"], case .list(let rows) = table["rows"] {
                    for (index, row) in rows.enumerated() {
                        if case .record(let row) = row, case .bool(let wants) = row["wants"] { run.next.rows[index].wants = wants }
                    }
                }
            }
        }

        private func compare() throws {
            let action = try trace.state(at: index).action, state = try state(), expected = try expected()
            try failing {
                try check(run.observed == expected, "Selection differs after \(action).")
                if case .record(let event) = state["event"], case .text(let kind) = event["kind"],
                   case .set(let added) = event["added"], case .set(let removed) = event["removed"] {
                    let lines = ["order \(run.held.order)", "\(kind) \(run.box.rowCount)"]
                        + run.runs(added, kind == "replaced" ? "" : "added ") + run.runs(removed, "removed ")
                    try check(run.ranges == (kind.isEmpty ? [] : [lines.joined(separator: "\n")])
                              && run.box.rowModel.pendingRangeBounds == nil,
                              "The event differs after \(action): \(run.ranges).")
                }
                if !action.hasPrefix("finish"), case .set(let quiet) = state["quiet"], case .set(let away) = state["away"],
                   case .list(let shown) = state["highlights"], case .set(let wished) = state["wished"] {
                    let app = IndexSet((Array(away) + shown).compactMap(\.int))
                    try check(try run.answer(app).subtracting(IndexSet(quiet.compactMap(\.int))) == IndexSet(wished.compactMap(\.int)),
                              "The app would not hold what \(action) meant.")
                }
            }
        }

        private func failing(_ body: () throws -> Void) throws {
            do { try body() } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: try expected().description, observed: run.observed)
            }
        }
    }
}
