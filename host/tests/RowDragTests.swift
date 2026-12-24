import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// A drag of rows is one gesture where it began and one where it ended.
@MainActor
enum RowDragTests {
    static let cases: [Case] = [
        Case("RowDragTests.aDragIsNoClick") {
            // The press is on row 1. A row that comes above it moves it to 2.
            for (comes, sends) in [(false, "lift 1"), (true, "lift 2")] {
                try withDrag { host, box, _ in
                    try ListGestureTests.hold(host, box.table, row: 1, drags: { at(box, row: 3) }, atOnce: true) {
                        if comes { host.apply([0] + ListGestureTests.row(150, before: 100, in: 10)) }
                    }
                    try MainLoop.wait { !AlertTests.events.isEmpty && host.pending.posted == 0 }
                    try expect([(10, sends)])
                }
            }
        },
        Case("RowDragTests.aClickIsNoDrag") {
            for (comes, sends) in [(false, "only 1"), (true, "only 2")] {
                try withLists { host, box, _ in
                    try ListGestureTests.hold(host, box.table, row: 1) {
                        if comes { host.apply([0] + ListGestureTests.row(150, before: 100, in: 10)) }
                    }
                    try expect([(10, sends)])
                }
            }
        },
        Case("RowDragTests.listsOfOneTableTakeEachOthersRows") {
            try withLists { host, box, other in
                let info = DragInfo(from: box.table)
                box.lift(ListPlace(0, in: box.rowModel))
                for (list, row, sends) in [(box, 4, (UInt32(10), "drop")), (other, 2, (20, "drop 2")), (other, 0, (20, "drop 0"))] {
                    AlertTests.events.removeAll()
                    try check(list.tableView(list.table, validateDrop: info, proposedRow: row, proposedDropOperation: .above) == .move, "The list refused the rows.")
                    try check(list.tableView(list.table, acceptDrop: info, row: row, dropOperation: .above), "The list did not take the rows.")
                    try expect([sends])
                }
            }
        },
        Case("RowDragTests.anotherListRefuses") {
            let changes: [(String, [UInt8])] = [
                ("of another table", AlertTests.attr("moves", "8", at: 20)),
                ("without selection", AlertTests.attr("selection", "none", at: 20)),
                ("under a sheet", AlertTests.elem("ui-sheet", 30, in: 0)),
            ]
            for (name, change) in changes {
                try withLists { host, box, other in
                    host.apply([0] + change)
                    try MainLoop.wait { host.pending.posted == 0 }
                    let info = DragInfo(from: box.table)
                    try check(other.tableView(other.table, validateDrop: info, proposedRow: 1, proposedDropOperation: .above) == [], "A list \(name) offers to take the rows.")
                    try check(!other.tableView(other.table, acceptDrop: info, row: 1, dropOperation: .above), "A list \(name) took the rows.")
                    try expect([])
                }
            }
            try withLists { _, _, other in
                try check(other.tableView(other.table, validateDrop: DragInfo(from: nil), proposedRow: 1, proposedDropOperation: .above) == [], "A list takes what another app drags.")
            }
        },
        Case("RowDragTests.aGapFollowsTheRowsBelowIt") {
            try withLists { host, box, _ in
                let gap = ListPlace(1, in: box.rowModel, aboveRow: true)
                for (id, wanted) in [(UInt32(100), 0), (101, 0), (102, 0), (103, 0)] {
                    host.apply([0] + AlertTests.remove(id) + AlertTests.attr("view-rows", String(103 - id), at: 10))
                    try check(gap.index(in: box.rowModel) == wanted, "Without row \(id) the gap is at \(String(describing: gap.index(in: box.rowModel))).")
                }
                box.send("drop", at: gap)
                try expect([(10, "drop")])
            }
        },
        Case("RowDragTests.aGapStaysWhileTheListHoldsOtherRows") { try aGapStaysWhileTheListHoldsOtherRows() },
        Case("RowDragTests.aGapInANewOrder") { try aGapInANewOrder() },
        Case("RowDragTests.aDropIsForItsOwnDrag") { try aDropIsForItsOwnDrag() },
        Case("RowDragTests.theListLeavesDuringTheDrag") { try theListLeavesDuringTheDrag() },
        Case("RowDragTests.aControlTakesItsOwnPress") { try aControlTakesItsOwnPress() },
        Case("RowDragTests.aDragLeavesTheTitleClosed") { try aDragLeavesTheTitleClosed() },
        Case("RowDragTests.aListInAnotherWindowTakesRows") { try aListInAnotherWindowTakesRows() },
        Case("RowDragTests.aGapWhoseRowMayBeAboveTheHeldRows") { try aGapWhoseRowMayBeAboveTheHeldRows() },
        Case("RowDragTests.aClosingWindowDropsNoEarlierDrag") { try aClosingWindowDropsNoEarlierDrag() },
        Case("RowDragTests.aDropWaitsForAllInTheOtherWindow") { try aDropWaitsForAllInTheOtherWindow() },
    ]

    private static func aGapStaysWhileTheListHoldsOtherRows() throws {
        // The list holds the rows 50 to 53 of 1,000.
        let gaps: [(Int, String)] = [(10, "drop 10"), (51, "drop 51"), (500, "drop 500"), (1_000, "drop")]
        for (gap, sends) in gaps {
            try withLists(start: 50, total: 1_000) { host, box, _ in
                let place = ListPlace(gap, in: box.rowModel, aboveRow: true)
                var batch: [UInt8] = [0] + AlertTests.attr("window-start", "60", at: 10)
                for index in 0..<UInt32(4) {
                    batch += AlertTests.remove(100 + index)
                    batch += ListGestureTests.row(150 + index, in: 10)
                }
                for change in [[], batch] {
                    if !change.isEmpty { host.apply(change) }
                    AlertTests.events.removeAll()
                    box.send("drop", at: place)
                    try expect([(10, sends)])
                }
            }
        }
    }

    private static func aGapInANewOrder() throws {
        // Row 51 leaves, so the one behind it takes its place. Nothing tells where a
        // row went that the list didn't hold, and the end is always the end.
        let gaps: [(Int, [(UInt32, String)])] = [(51, [(10, "drop 51")]), (10, []), (1_000, [(10, "drop")])]
        for (gap, sends) in gaps {
            try withLists(start: 50, total: 1_000) { host, box, _ in
                let place = ListPlace(gap, in: box.rowModel, aboveRow: true)
                var batch: [UInt8] = [0] + AlertTests.remove(101)
                batch += AlertTests.attr("view-rows", "999", at: 10)
                batch += AlertTests.attr("view-order", "2", at: 10)
                host.apply(batch)
                box.send("drop", at: place)
                try expect(sends)
            }
        }
    }

    private static func aDropIsForItsOwnDrag() throws {
        try withDrag { host, box, other in
            try ListGestureTests.hold(host, box.table, row: 0, drags: { at(box, row: 2) }, atOnce: true, escapes: true) {}
            try MainLoop.wait { !AlertTests.events.isEmpty && host.pending.posted == 0 }
            try expect([(10, "lift 0")])
            AlertTests.events.removeAll()
            let row = ListPlace(1, in: box.rowModel)
            host.apply([0] + AlertTests.remove(101) + AlertTests.attr("view-rows", "3", at: 10))
            box.lift(row)
            for list in [box, other] { list.drop(from: box, into: ListPlace(0, in: list.rowModel, aboveRow: true)) }
            try expect([])
            box.lift(ListPlace(1, in: box.rowModel))
            other.drop(from: box, into: ListPlace(0, in: other.rowModel, aboveRow: true))
            try expect([(10, "lift 1"), (20, "drop 0")])
        }
    }

    private static func theListLeavesDuringTheDrag() throws {
        try withLists { host, box, other in
            box.lift(ListPlace(1, in: box.rowModel))
            AlertTests.events.removeAll()
            let info = DragInfo(from: box.table)
            host.apply([0] + AlertTests.remove(10))
            try check(other.tableView(other.table, validateDrop: info, proposedRow: 1, proposedDropOperation: .above) == [], "A list takes rows of one that left.")
            try check(!other.tableView(other.table, acceptDrop: info, row: 1, dropOperation: .above), "A list took rows of one that left.")
            try expect([])
        }
    }

    private static func aControlTakesItsOwnPress() throws {
        for control in ["ui-button", "ui-checkbox"] {
            try withLists { host, box, _ in
                var batch: [UInt8] = [0] + AlertTests.elem(control, 300, in: 101)
                batch += AlertTests.attr("label", "Done", at: 300)
                batch += AlertTests.text("Done", 301, in: 300)
                batch += ListGestureTests.listen("click", at: 300)
                host.apply(batch)
                let window = try require(box.window, "The list has no window.")
                window.contentView?.layoutSubtreeIfNeeded()
                let view = try require(host.node(300).view, "Missing control."), from = view.convert(NSPoint(x: 8, y: view.bounds.midY), to: nil)
                let hit = window.contentView?.superview?.hitTest(from)
                try check(hit?.isDescendant(of: view) == true, "The press is not on the control.")
                NSApp.postEvent(try mouse(.leftMouseUp, at(box, row: 3), in: window), atStart: true)
                NSApp.postEvent(try mouse(.leftMouseDragged, at(box, row: 3), in: window), atStart: true)
                hit?.mouseDown(with: try mouse(.leftMouseDown, from, in: window))
                try MainLoop.wait { host.pending.posted == 0 }
                try check(box.drags == 0 && !AlertTests.events.contains { $0.node == 10 }, "A press on \(control) dragged its row.")
            }
        }
    }

    private static func aDragLeavesTheTitleClosed() throws {
        for drags in [true, false] {
            try withDrag { host, box, _ in
                var batch: [UInt8] = [0] + AlertTests.remove(1_101)
                batch += AlertTests.elem("ui-editable-text", 300, in: 101)
                batch += AlertTests.attr("value", "A title that is long enough", at: 300)
                batch += ListGestureTests.listen("commit", at: 300)
                batch += AlertTests.attr("selected", "true", at: 101)
                host.apply(batch)
                let title = try require(host.node(300).view as? EditableLabel, "Missing title.")
                let start = HostClock.now()
                let end: @MainActor () -> NSPoint = { at(box, row: 3) }
                try ListGestureTests.hold(host, box.table, row: 1, drags: drags ? end : nil, atOnce: true) {}
                let interval = NSEvent.doubleClickInterval + 0.1
                try MainLoop.wait {
                    let waited: Double = HostClock.seconds(HostClock.elapsed(from: start, to: HostClock.now()))
                    return title.editing || waited >= interval
                }
                try check(title.editing == !drags, "After a \(drags ? "drag" : "click") the title is \(title.editing ? "" : "not ")being edited.")
            }
        }
    }

    private static func aListInAnotherWindowTakesRows() throws {
        // The row is lifted late, because input before it waits in its window. What the
        // person does after the drop, in the other window, stays behind the drop.
        for (waits, leaves) in [(false, false), (true, false), (true, true)] {
            try withLists(inWindows: true) { host, box, other in
                try check(box.window !== other.window, "The lists share a window.")
                host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
                host.loads[10] = [try require(host.requests[900], "The load did not begin.").request]
                let step = waits ? try require(host.keepPlace(of: box) {}, "The window did not wait.") : nil
                box.lift(ListPlace(1, in: box.rowModel))
                let info = DragInfo(from: box.table)
                try check(other.tableView(other.table, validateDrop: info, proposedRow: 2, proposedDropOperation: .above) == .move, "The list refused the rows.")
                try check(other.tableView(other.table, acceptDrop: info, row: 2, dropOperation: .above), "The list did not take the rows.")
                other.send("only", at: ListPlace(0, in: other.rowModel))
                if let step {
                    host.post {}
                    try MainLoop.wait { host.pending.posted == 0 }
                    try expect([])
                    if leaves { host.apply([0] + AlertTests.remove(101) + AlertTests.attr("view-rows", "3", at: 10)) }
                    host.release(step)
                }
                try MainLoop.wait { host.pending.posted == 0 }
                try expect(leaves ? [(20, "only 0")] : [(10, "lift 1"), (20, "drop 2"), (20, "only 0")])
            }
        }
    }

    /// The order changes, and the list lets go of the rows 50 and 51. Either can still
    /// stand somewhere above the rows that it holds then.
    private static func aGapWhoseRowMayBeAboveTheHeldRows() throws {
        try withLists(start: 50, total: 1_000) { host, box, _ in
            let place = ListPlace(51, in: box.rowModel, aboveRow: true)
            var batch: [UInt8] = [0] + AlertTests.remove(100)
            batch += AlertTests.remove(101)
            batch += AlertTests.attr("window-start", "60", at: 10)
            batch += AlertTests.attr("view-order", "2", at: 10)
            host.apply(batch)
            box.send("drop", at: place)
            try expect([])
        }
    }

    private static func aClosingWindowDropsNoEarlierDrag() throws {
        try withLists(inWindows: true) { host, box, other in
            box.lift(ListPlace(0, in: box.rowModel))
            host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
            host.loads[10] = [try require(host.requests[900], "The load did not begin.").request]
            let step = try require(host.keepPlace(of: box) {}, "The window did not wait.")
            box.lift(ListPlace(1, in: box.rowModel))
            other.drop(from: box, into: ListPlace(2, in: other.rowModel, aboveRow: true))
            host.endWaits(in: host.window(for: other.window))
            try MainLoop.wait { host.pending.posted == 0 }
            try expect([(10, "lift 0")])
            host.release(step)
            try MainLoop.wait { host.pending.posted == 0 }
            try expect([(10, "lift 0"), (10, "lift 1")])
        }
    }

    private static func aDropWaitsForAllInTheOtherWindow() throws {
        // The load of the first gesture ends, so the host ends its wait. The one that
        // follows it still stands before the lift.
        try withLists(inWindows: true) { host, box, other in
            host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
            host.loads[10] = [try require(host.requests[900], "The load did not begin.").request]
            var last: InputStep?
            _ = try require(host.keepPlace(of: box) { last = host.keepPlace(of: box) {} }, "The window did not wait.")
            box.lift(ListPlace(1, in: box.rowModel))
            other.drop(from: box, into: ListPlace(2, in: other.rowModel, aboveRow: true))
            try expect([])
            host.loads[10] = nil
            host.endLostWaits()
            try MainLoop.wait { host.pending.posted == 0 }
            try check(last != nil, "The second gesture did not run.")
            try expect([(10, "lift 1"), (20, "drop 2")])
        }
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0), "Could not make a mouse event.")
    }

    /// The Mac has one pasteboard for drags, and AppKit throws if another process
    /// writes to it while a drag begins. So one test at a time drags.
    private static func withDrag(_ run: (Host, ListBox, ListBox) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("roc-native-macos-drag.lock").path
        let lock = open(path, O_CREAT | O_RDWR, 0o600)
        try check(lock >= 0 && flock(lock, LOCK_EX) == 0, "Could not lock the pasteboard for drags.")
        defer { close(lock) }
        try withLists(run)
    }

    /// Two lists of the table 7 that hold four rows each, in one window or in two.
    private static func withLists(start: Int = 0, total: Int = 4, inWindows: Bool = false, _ run: (Host, ListBox, ListBox) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: true) { host in
            var batch: [UInt8] = [0]
            if inWindows { batch += AlertTests.elem("ui-windows", 5, in: 0) }
            for list in [UInt32(10), 20] {
                if inWindows {
                    batch += AlertTests.elem("ui-window", list / 10, in: 5)
                    batch += ListGestureTests.listen("close-request", at: list / 10)
                }
                batch += AlertTests.elem("ui-list", list, in: inWindows ? list / 10 : 0)
                for (name, value) in [("label", "Rows \(list)"), ("selection", "many"), ("height", "fixed:200"), ("window-start", String(start)),
                                      ("view-rows", String(total)), ("view-order", "1"), ("moves", "7")] {
                    batch += AlertTests.attr(name, value, at: list)
                }
                batch += ListGestureTests.listen("gesture", at: list)
                for index in 0..<UInt32(4) { batch += ListGestureTests.row(list * 10 + index, in: list) }
            }
            host.primaryWindow.window.styleMask = [.borderless]
            host.apply(batch)
            let box = try require(host.node(10).view as? ListBox, "Missing list."), other = try require(host.node(20).view as? ListBox, "Missing list.")
            box.window?.layoutIfNeeded()
            try MainLoop.wait { host.pending.posted == 0 }
            AlertTests.events.removeAll()
            try run(host, box, other)
        }
    }

    private static func at(_ box: ListBox, row: Int) -> NSPoint {
        box.table.convert(NSPoint(x: box.table.rect(ofRow: row).minX + 60, y: box.table.rect(ofRow: row).midY), to: nil)
    }

    private static func expect(_ wanted: [(UInt32, String)]) throws {
        let sent = AlertTests.events.map { ($0.node, String(decoding: $0.payload, as: UTF8.self).split(separator: " ", maxSplits: 2).last.map(String.init) ?? "") }
        try check(sent.elementsEqual(wanted, by: ==), "The lists sent \(sent) in place of \(wanted).")
    }
}

/// What AppKit tells a list or a drop zone about a drag over it.
@MainActor
final class DragInfo: NSObject, NSDraggingInfo {
    private let source: NSTableView?
    let draggingPasteboard: NSPasteboard

    init(from source: NSTableView?, with board: NSPasteboard = NSPasteboard(name: .drag)) { (self.source, draggingPasteboard) = (source, board) }

    var draggingSource: Any? { source }
    var draggingDestinationWindow: NSWindow? { source?.window }
    let draggingSourceOperationMask: NSDragOperation = .move
    let draggingLocation = NSPoint.zero, draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
