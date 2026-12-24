import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

/// What a list and a source give to a drag that leaves the app. No drag begins here,
/// because the Finder could take the file.
@MainActor
enum DragOutTests {
    static let cases: [Case] = [
        Case("DragOutTests.aDragOfRowsIsOneFile") {
            try withList { host, box in
                let first = box.tableView(box.table, pasteboardWriterForRow: 1), second = box.tableView(box.table, pasteboardWriterForRow: 2)
                try check(first is NSFilePromiseProvider && second == nil, "The drag has \(String(describing: first)) and \(String(describing: second)).")
                box.dragBegan()
                try MainLoop.wait { host.pending.posted == 0 }
                try check(sent(10) == ["lift 1"], "The list sent \(sent(10)).")
                try check(box.tableView(box.table, pasteboardWriterForRow: 2) is NSFilePromiseProvider, "The next drag has no file.")
            }
        },
        Case("DragOutTests.aClickStaysAClick") {
            try AlertTests.withHost(services: .files) { host in
                let box = try mountList(host)
                try ListGestureTests.hold(host, box.table, row: 1) {}
                let sent = AlertTests.events.map { said($0.payload) }
                try check(sent == ["only 1"], "A click sent \(sent).")
            }
        },
        Case("DragOutTests.aDoubleClickOpens") {
            try withList { host, box in
                let press = try require(NSEvent.mouseEvent(
                    with: .leftMouseDown, location: box.table.convert(NSPoint(x: 60, y: box.table.rect(ofRow: 1).midY), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: box.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 2, pressure: 1), "Could not make the press.")
                box.table.mouseDown(with: press)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(sent(10) == ["activate 1"], "A double-click sent \(sent(10)).")
            }
        },
        Case("DragOutTests.aFileIsForItsOwnDrag") {
            try withList { host, box in
                var lifts: [NSFilePromiseProvider] = []
                for row in [1, 2] {
                    lifts.append(try require(box.tableView(box.table, pasteboardWriterForRow: row) as? NSFilePromiseProvider, "Row \(row) gives no file."))
                    box.dragBegan()
                }
                try MainLoop.wait { host.pending.posted == 0 }
                for lift in lifts {
                    let source = try require(lift.delegate, "The drag lost its delegate.")
                    source.filePromiseProvider(lift, writePromiseTo: URL(fileURLWithPath: "/dev/null/none")) { _ in }
                }
                try MainLoop.wait { host.pending.posted == 0 && ServiceTableTests.received.count { $0.id == 86 } == 2 }
                let asked = ServiceTableTests.received.filter { $0.id == 86 }.map { frame in frame.bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) } }
                try check(asked == [0, UInt64(box.liftedGesture)] && box.liftedGesture > 0, "The places are for the drags \(asked), and the last is \(box.liftedGesture).")
            }
        },
        Case("DragOutTests.aControlInASourceKeepsItsPress") {
            try AlertTests.withHost(services: .files) { host in
                var batch: [UInt8] = [0] + AlertTests.elem("ui-drag-source", 10, in: 0)
                batch += AlertTests.attr("drag-out", "Out.txt", at: 10)
                batch += AlertTests.elem("ui-hstack", 11, in: 10)
                batch += AlertTests.elem("ui-text", 12, in: 11)
                batch += AlertTests.text("Drag this", 13, in: 12)
                batch += AlertTests.elem("ui-button", 14, in: 11)
                batch += AlertTests.text("Press this", 15, in: 14)
                host.apply(batch)
                let content = try require(host.primaryWindow.window.contentView, "Missing content.")
                content.layoutSubtreeIfNeeded()
                let source = try require(host.node(10).view as? DragSourceView, "Missing source.")
                for (id, isOwn) in [(UInt32(12), false), (14, true)] {
                    let view = try require(host.node(id).view, "Missing view \(id).")
                    var drags = 0
                    source.begin = { _, _, _ in drags += 1 }
                    let hit = try press(view, moves: 4)
                    try check(drags == (isOwn ? 0 : 1) && (!isOwn || hit.isDescendant(of: view)), "A press on view \(id) went to \(hit) and began \(drags) drags.")
                }
            }
        },
        Case("DragOutTests.aClickOnASourceIsForItsRow") {
            for (clicks, moves, sends) in [(1, 0.0, ["only 1"]), (1, 3.0, ["only 1"]), (2, 0.0, ["activate 1"]), (1, 4.0, [])] {
                try withSourceInRow { host, _, source in
                    var drags = 0
                    source.begin = { _, _, _ in drags += 1 }
                    AlertTests.events.removeAll()
                    try press(try require(host.node(301).view, "Missing text."), clicks: clicks, moves: moves)
                    try MainLoop.wait { host.pending.posted == 0 }
                    let sent = AlertTests.events.map { said($0.payload) }
                    try check(sent == sends && drags == (sends.isEmpty ? 1 : 0), "\(clicks) clicks that move \(moves) points sent \(sent) and began \(drags) drags.")
                }
            }
        },
        Case("DragOutTests.aClickStaysWithARowThatMoves") {
            let changes = [(ListGestureTests.row(150, before: 101, in: 10) + AlertTests.attr("view-rows", "5", at: 10), ["only 2"], 0), (AlertTests.remove(101), [], 1)]
            for (change, sends, ignores) in changes {
                try withSourceInRow { host, box, source in
                    let hand = ListGestureTests.Hand(in: box.window), ignored = host.primaryWindow.work.inputIgnored
                    hand.then { host.apply([0] + change) }
                    hand.then { hand.send(.leftMouseUp) }
                    AlertTests.events.removeAll()
                    try hand.press(box.table, on: source, at: source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: nil))
                    try MainLoop.wait { host.pending.posted == 0 }
                    let sent = AlertTests.events.map { said($0.payload) }, more = host.primaryWindow.work.inputIgnored - ignored
                    try check(sent == sends && more == ignores, "The click sent \(sent), and \(more) were ignored.")
                }
            }
        },
        Case("DragOutTests.aQuitHearsOfTheFile") {
            let files = InFlight(), job = FileJob()
            var ends: [String] = []
            files.watch { ends.append("\($1) \($2)") }
            func place() -> DropPlace { DropPlace(GivenFile(NSURL(fileURLWithPath: "/dev/null/none")), name: "a.vcf", in: files) { _ in } }
            place().close()
            try MainLoop.wait { !ends.isEmpty }
            try check(ends == ["saved(\"a.vcf\") failed(0)"], "A quit heard \(ends).")
            try check(QuitNotice.failed([.init(name: "a.vcf", reason: 0)], canStay: false).detail == "The app made no file.", "The quit gives another reason.")
            let taken = try require(place().take(for: job), "The place was answered before.")
            _ = job.next()
            try check(files.active(in: 0..<files.next).map(\.progress) == [1], "A quit does not see how far the write has come.")
            files.end(taken.saved)
        },
    ]

    /// A list whose row 101, at place 1, has a source with a text.
    private static func withSourceInRow(_ run: (Host, ListBox, DragSourceView) throws -> Void) throws {
        try AlertTests.withHost(services: .files) { host in
            let box = try mountList(host)
            var batch: [UInt8] = [0] + AlertTests.elem("ui-drag-source", 300, in: 101)
            batch += AlertTests.attr("drag-out", "Out.txt", at: 300)
            batch += AlertTests.elem("ui-text", 301, in: 300)
            batch += AlertTests.text("Drag this", 302, in: 301)
            host.apply(batch)
            box.window?.contentView?.layoutSubtreeIfNeeded()
            try run(host, box, try require(host.node(300).view as? DragSourceView, "Missing source."))
        }
    }

    /// A press on `view` as AppKit delivers it, which moves this far and is let go.
    @discardableResult
    private static func press(_ view: NSView, clicks: Int = 1, moves: Double) throws -> NSView {
        let window = try require(view.window, "The view has no window."), from = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: clicks, pressure: 0), "Could not make a mouse event.")
        }
        let to = NSPoint(x: from.x + moves, y: from.y), hit = try require(window.contentView?.superview?.hitTest(from), "The press hits nothing.")
        NSApp.postEvent(try event(.leftMouseUp, to), atStart: true)
        if moves > 0 { NSApp.postEvent(try event(.leftMouseDragged, to), atStart: true) }
        hit.mouseDown(with: try event(.leftMouseDown, from))
        while NSApp.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantPast, inMode: .eventTracking, dequeue: true) != nil {}
        return hit
    }

    /// The gestures that the list sent, without their number and the order.
    private static func sent(_ list: UInt64) -> [String] {
        ServiceTableTests.received.filter { $0.id == list }.map { said($0.bytes) }
    }

    private static func said(_ gesture: [UInt8]) -> String {
        String(decoding: gesture, as: UTF8.self).split(separator: " ", maxSplits: 2).last.map(String.init) ?? ""
    }

    private static func withList(_ run: (Host, ListBox) throws -> Void) throws {
        try ServiceTableTests.recording(.files) { host in
            ServiceTableTests.answersOnly = false
            try run(host, try mountList(host))
        }
    }

    /// A list of four rows that can be dragged out.
    private static func mountList(_ host: Host) throws -> ListBox {
        var batch: [UInt8] = [0] + AlertTests.elem("ui-list", 10, in: 0)
        for (name, value) in [("label", "Rows"), ("selection", "many"), ("height", "fixed:200"), ("window-start", "0"),
                              ("view-rows", "4"), ("view-order", "1"), ("drag-out", "Contacts.vcf")] {
            batch += AlertTests.attr(name, value, at: 10)
        }
        batch += ListGestureTests.listen("gesture", at: 10)
        for index in 0..<UInt32(4) { batch += ListGestureTests.row(100 + index, in: 10) }
        host.primaryWindow.window.styleMask = [.borderless]
        host.apply(batch)
        host.node(10).listeners["drag-out"] = (handler: 86, kind: 2, policies: 0)
        let box = try require(host.node(10).view as? ListBox, "Missing list.")
        box.window?.layoutIfNeeded()
        try MainLoop.wait { host.pending.posted == 0 }
        return box
    }
}
