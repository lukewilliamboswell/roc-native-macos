import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum RunLoopPassesModelTests {
    static let model = "run_loop_passes"
    static let cases: [Case] = [
        Case("RunLoopPassesModelTests.inputRows") { try inputRows() },
        Case("RunLoopPassesModelTests.queuedNativeInput") { try queuedNativeInput() },
        Case("RunLoopPassesModelTests.pendingLimit") { try pendingLimit() },
        Case("RunLoopPassesModelTests.deferredOverflow") { try deferredOverflow() },
        Case("RunLoopPassesModelTests.deferredListInput") { try deferredListInput() },
        Case("RunLoopPassesModelTests.heldButtonInput") { try heldButtonInput() },
        Case("RunLoopPassesModelTests.sliderDragInput") { try sliderDragInput() },
        Case("RunLoopPassesModelTests.followingNativeDispatch") { try followingNativeDispatch() },
        Case("RunLoopPassesModelTests.inputWaits") { try inputWaits() },
    ]

    private static let unit: Int64 = 50_000
    private static let origin: UInt64 = 1_000_000

    @MainActor
    private final class TickIntervals {
        private struct Span {
            let start: Int64
            let owner: Int64
            let suspendedAtStart: Int64
            var end: Int64?
            var suspended: Int64 = 0
        }

        private var spans: [Span] = []
        private var active: [Int] = []

        func add(at: Int64, owner: Int64, suspended: Int64, open: Bool) {
            if open { active.append(spans.count) }
            spans.append(Span(start: at, owner: owner, suspendedAtStart: suspended, end: open ? nil : at))
        }

        func finish(at: Int64, suspended: Int64) throws {
            guard let index = active.popLast() else { throw ItfProblem("Finished a tick that never started") }
            spans[index].end = at
            spans[index].suspended = suspended - spans[index].suspendedAtStart
        }

        var completed: [ItfValue] {
            spans.compactMap { span in
                guard let end = span.end else { return nil }
                return .list([stamp(span.start), stamp(end), stamp(span.suspended)])
            }
        }

        func hostTime(start: Int64, end: Int64, owner: Int64) -> Int {
            stride(from: start, to: end, by: Int(RunLoopPassesModelTests.unit)).reduce(into: 0) { total, at in
                if spans.contains(where: { $0.owner == owner && $0.start <= at && at < ($0.end ?? end) }) {
                    total += 1
                }
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let events = try (1...3).map { number in
            try require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                          timestamp: 0.001, windowNumber: 0, context: nil,
                                          eventNumber: number, clickCount: 1, pressure: 0), "Missing model input.")
        }
        var leases: [Int64: [ObserveRunLoop.DeferredInput]] = [:]
        var passes: [ItfValue] = []
        var inputs: Set<ItfValue> = []
        let ticks = TickIntervals()
        let dispatched = try require(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                        timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                                                        data1: 0, data2: 0), "Missing model dispatch event")
        var frames: [ObserveRunLoop.Dispatch?] = []
        let loop = ObserveRunLoop(origin: origin, writePass: { pass, end, scope, _ in
            passes.append(.list([stamp(pass.start), stamp(end), .int(Int(scope)),
                                 .int(ticks.hostTime(start: pass.start, end: end, owner: scope))]))
        }, writeInput: { input, _ in
            inputs.insert(.list([
                .int(Int(input.id)), stamp(input.received), .int(Int(input.osTimeMs ?? 0) - 1),
                stamp(input.turnEnd), stamp(input.syncEnd), stamp(input.painted),
            ]))
        })
        var observed: ItfValue?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                let state = try projection(step.values)
                expected = state.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: observed, stopped: true).description))
                if step.action == "dispatch" {
                    guard step.picks.isEmpty else { throw ItfProblem("Unexpected dispatch picks") }
                    frames.append(loop.beginDispatch(dispatched, at: Int64(index) * unit))
                } else if step.action == "finishDispatch" {
                    guard step.picks.isEmpty, let previous = frames.popLast() else { throw ItfProblem("Unbalanced dispatch") }
                    loop.finishDispatch(restoring: previous)
                } else {
                    try perform(step, at: Int64(index) * unit, loop: loop, ticks: ticks, events: events, leases: &leases)
                }
                observed = .list([.list(passes), .set(inputs), .list(ticks.completed), .bool(loop.stopped)])
                guard observed == state else { throw ItfProblem("Rows differ after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private static func stamp(_ time: Int64?) -> ItfValue {
        .int(time.map { Int($0 / unit) } ?? -1)
    }

    private static func projection(_ values: ItfValue) throws -> ItfValue {
        guard case .record(let vars) = values, case .record(let state) = vars["state"],
              case .list(let passes) = state["passes"], case .list(let inputs) = state["inputs"],
              case .list(let ticks) = state["ticks"], let stopped = state["stopped"] else { throw ItfProblem("Missing run loop state") }
        let polls = try passes.compactMap { pass -> ItfValue? in
            guard case .record(let row) = pass, let start = row["start"], let end = row["end"],
                  let owner = row["owner"], let hostTime = row["hostTime"],
                  case .bool(let recorded) = row["recorded"] else { throw ItfProblem("Missing pass fields") }
            return recorded ? .list([start, end, owner, hostTime]) : nil
        }
        let sealed = try inputs.compactMap { input -> ItfValue? in
            guard case .record(let row) = input, case .bool(let pending) = row["pending"]
            else { throw ItfProblem("Missing input fields") }
            if pending { return nil }
            return .list(try ["id", "received", "eventAt", "turn", "sync", "painted"].map { key in
                guard let value = row[key] else { throw ItfProblem("Missing input field \(key)") }
                return value
            })
        }
        let completed = try ticks.compactMap { tick -> ItfValue? in
            guard case .record(let row) = tick, let at = row["at"], let end = row["end"],
                  let suspended = row["suspended"] else { throw ItfProblem("Missing tick fields") }
            return (end.int ?? -1) >= 0 ? .list([at, end, suspended]) : nil
        }
        return .list([.list(polls), .set(Set(sealed)), .list(completed), stopped])
    }

    private static func perform(_ step: ItfTrace.State, at: Int64, loop: ObserveRunLoop,
                                ticks: TickIntervals, events: [NSEvent],
                                leases: inout [Int64: [ObserveRunLoop.DeferredInput]]) throws {
        switch step.action {
        case "init":
            guard at == 0, step.picks.isEmpty else { throw ItfProblem("Expected init at step 0") }
        case "fire":
            guard step.picks.isEmpty else { throw ItfProblem("Unexpected paint picks") }
            ticks.add(at: at, owner: loop.beginTick(at: at), suspended: loop.suspendedNs, open: true)
        case "finishTick":
            guard step.picks.isEmpty else { throw ItfProblem("Unexpected tick picks") }
            try ticks.finish(at: at, suspended: loop.suspendedNs)
            loop.finishTick()
        case "send", "queue", "reserve", "claim", "release", "engineEnded", "sync":
            guard Set(step.picks.keys) == ["event"], let id = step.picks["event"]?.int,
                  (1...events.count).contains(id) else { throw ItfProblem("Expected an event id") }
            switch step.action {
            case "send":
                ticks.add(at: at, owner: loop.beginTick(at: at), suspended: loop.suspendedNs, open: false)
                defer { loop.finishTick() }
                _ = loop.send(identity: events[id - 1], message: 10, timestamp: 0.001,
                              window: 1, at: at) { Int64(id) }
            case "queue":
                _ = loop.send(identity: events[id - 1], message: 10, timestamp: 0.001,
                              window: 1, at: at, queued: true) { Int64(id) }
            case "reserve":
                if let lease = loop.deferInput(events[id - 1], window: 1, at: at, id: { Int64(id) }) {
                    leases[Int64(id), default: []].append(lease)
                }
            case "claim":
                _ = leases[Int64(id)]?.last?.claim(queued: false)
            case "release":
                _ = leases[Int64(id)]?.popLast()
            case "engineEnded":
                loop.beginTurn(at: at, input: Int64(id))
                loop.engineEnded(input: Int64(id), turn: at, at: at)
            default:
                loop.sync(input: Int64(id), window: 1, id: at, at: at)
            }
        default:
            guard step.picks.isEmpty, let activity = ObserveRunLoop.Activity(rawValue: step.action)
            else { throw ItfProblem("Unknown run loop action \(step.action)") }
            loop.activity(activity, at: at)
        }
    }

    private static func inputRows() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let recording = try Observe(options: .init(lossless: true, destination: path),
                                    onFailure: { print($0) }, onLimit: {})
        defer {
            recording.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        let loop = recording.makeRunLoop()
        let key = NSObject()
        let pointer = NSObject()
        let validTime = Double(recording.origin - 10_000_000) / 1_000_000_000
        let futureTime = Double(recording.origin + 1_000_000_000) / 1_000_000_000
        loop.activity(.entry, at: 0)
        loop.activity(.beforeTimers, at: 1_000)
        let first = try require(loop.send(identity: key, message: 10, timestamp: validTime,
                                          window: 17, at: 5_000, id: recording.nextID), "Missing key row")
        try check(loop.send(identity: key, message: 10, timestamp: validTime,
                            window: 17, at: 6_000, id: recording.nextID) == first, "Lost the event's pending row")
        loop.beginTurn(at: 10_000)
        loop.engineEnded(input: first, turn: 19, at: 20_000)
        loop.engineEnded(input: first, turn: 20, at: 30_000)
        loop.sync(input: first, window: 18, id: 22, at: 35_000)
        loop.sync(input: first, window: 17, id: 23, at: 40_000)
        loop.activity(.beforeWaiting, at: 75_000)
        loop.activity(.afterWaiting, at: 100_000)
        try check(loop.send(identity: key, message: 10, timestamp: validTime,
                            window: 17, at: 110_000, id: recording.nextID) == nil, "Recorded an event twice")
        let second = try require(loop.send(identity: pointer, message: 5, timestamp: futureTime,
                                           window: 17, at: 115_000, id: recording.nextID), "Missing pointer row")
        loop.beginTurn(at: 120_000)
        loop.engineEnded(input: second, turn: 25, at: 130_000)
        loop.activity(.stop, at: 140_000)
        loop.activity(.beforeWaiting, at: 150_000)
        recording.stop()

        let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
        let input = try db.prepare("""
            SELECT id,window_id,msg,os_time_ms,received_ns,turn_id,turn_end_ns,sync_id,sync_end_ns,painted_ns
            FROM input ORDER BY id
            """)
        try check(try input.step(), "Missing committed key row")
        let eventMs = FrameRecords.nanoseconds(validTime).map { $0 / 1_000_000 }
        let expected: [Int64?] = [first, 17, 10, eventMs, 5_000, 19, 20_000, 23, 40_000, 75_000]
        try check(expected.indices.map { input.integer(Int32($0)) } == expected, "Key milestones differ")
        try check(try input.step(), "Missing committed pointer row")
        let stopped: [Int64?] = [second, 17, 5, nil, 115_000, 25, 130_000, nil, nil, nil]
        try check(stopped.indices.map { input.integer(Int32($0)) } == stopped, "Incomplete milestones differ")
        try check(try !input.step(), "Recorded unexpected inputs")
        let polls = try db.prepare("SELECT start_ns,end_ns FROM ticks WHERE kind='poll' ORDER BY start_ns")
        try check(try polls.step() && polls.integer(0) == 1_000 && polls.integer(1) == 75_000, "First poll differs")
        try check(try polls.step() && polls.integer(0) == 100_000 && polls.integer(1) == 140_000, "Stop did not close the poll")
        try check(try !polls.step(), "Recorded a pass after stop")
        let reason = try db.prepare("SELECT status,reason FROM measurement_status WHERE family='input'")
        try check(try reason.step() && reason.text(0) == "complete" &&
                  (reason.text(1)?.contains("Display presentation is unknown") ?? false), "Input status omits the timing limit")
        let summary = try ObserveSummary(db: db).render()
        let line = summary.split(separator: "\n").first { $0.hasPrefix("  input ") } ?? ""
        try check(line.split(separator: " ").map(String.init) == ["input", "1", "0.07", "ms", "0.07", "ms", "0.07", "ms"],
                  "Input summary differs: \(line)")
    }

    private static func queuedNativeInput() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let recording = try Observe(options: .init(lossless: true, destination: path),
                                    onFailure: { print($0) }, onLimit: {})
        defer {
            recording.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        try recording.withTestRecording {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            let host = HostSplitTests.makeHost(window: window)
            var stub = HostSplitTests.mountStub()
            stub.eventCall = { _, _, payload in payload.releaseBytes() }
            defer {
                host.stop()
                stub.keys.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            host.start()
            let loop = recording.makeRunLoop()
            @MainActor func native(_ type: NSEvent.EventType, _ number: Int) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: number, clickCount: 1, pressure: 1), "Missing native event.")
            }
            let click = try native(.leftMouseDown, 1)
            let childDirect = try native(.leftMouseUp, 2)
            let childQueued = try native(.rightMouseUp, 3)
            let nested = try native(.rightMouseDown, 4)
            let hover = try native(.mouseMoved, 5)
            let events = [click, childDirect, childQueued, nested, hover]
            try check(window.windowNumber > 0 && events.allSatisfy { $0.windowNumber == window.windowNumber },
                      "Native test events did not target their receiving window.")

            let outer = ObserveTick(recording, window: host.primaryWindow.observationID)
            outer.paint = true
            host.observation = outer
            loop.dispatching(click, at: recording.now()) {
                host.send(100, 1, [])
                loop.activity(.entry, at: recording.now())
                loop.dispatching(childDirect, at: recording.now()) { host.send(120, 1, []) }
                host.turnQueue.beginApply()
                loop.dispatching(childQueued, at: recording.now()) { host.send(130, 1, []) }
                host.turnQueue.endApply()
                host.drain()
                host.primaryWindow.refit()
                host.turnQueue.beginApply()
                host.send(110, 1, []) // internal work in the nested loop
                loop.dispatching(nested, at: recording.now()) {
                    host.send(200, 1, [])
                    host.send(Wire.effectNode, 0, [255])
                }
                loop.dispatching(hover, at: recording.now()) {
                    host.send([QueuedEvent(node: 300, handler: 1, payload: []),
                               QueuedEvent(node: 301, handler: 1, payload: [])], as: .hover)
                }
                loop.activity(.exit, at: recording.now())
                host.turnQueue.endApply()
                host.drain()
            }
            try check(host.observation === outer, "Nested work did not restore the outer paint tick.")
            host.send(400, 1, []) // internal work after native dispatch has returned
            host.observation = nil
            outer.finish()
            loop.activity(.beforeWaiting, at: recording.now())

            // Native window zoom reports run after the resize callback returns,
            // even when no Roc batch is being applied during dispatch.
            let zoom = try native(.leftMouseUp, 6)
            loop.dispatching(zoom, at: recording.now()) {
                host.send(500, 1, Array("zoomed".utf8), order: .nextTurn)
            }
            loop.activity(.beforeWaiting, at: recording.now())
            host.drain()
            loop.activity(.beforeWaiting, at: recording.now())
            recording.stop()

            let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
            let rows = try db.prepare("""
                SELECT input.msg, turns.node, input.sync_id, input.painted_ns, ticks.run_loop_id
                FROM input LEFT JOIN turns ON turns.id=input.turn_id
                LEFT JOIN ticks ON ticks.id=turns.tick_id ORDER BY input.id
                """)
            let expected: [(NSEvent.EventType, Int64, Int64, Bool)] = [
                (.leftMouseDown, 100, 0, false), (.leftMouseUp, 120, 1, false), (.rightMouseUp, 130, 1, false),
                (.rightMouseDown, 200, 0, true), (.mouseMoved, 300, 0, true), (.leftMouseUp, 500, 0, true),
            ]
            for (type, node, owner, painted) in expected {
                try check(try rows.step() && rows.integer(0) == Int64(type.rawValue) && rows.integer(1) == node,
                          "Native event \(type) did not follow its own turn \(node).")
                try check(rows.integer(2) != nil, "Native event \(type) lost its sync.")
                try check((rows.integer(3) != nil) == painted, "Native event \(type) used the wrong pass boundary.")
                try check(rows.integer(4) == owner, "Native event \(type) entered the wrong run loop's host tick.")
            }
            try check(try !rows.step(), "Internal or duplicate hover work claimed another input.")
            let refit = try db.prepare("""
                SELECT COUNT(*) FROM syncs JOIN ticks ON ticks.id=syncs.tick_id
                WHERE ticks.kind='deliver' AND ticks.run_loop_id=1 AND ticks.turns=0
                """)
            try check(try refit.step() && refit.integer(0) == 1, "The nested refit reused the outer paint tick.")
        }
    }

    private static func withNativeHost(_ test: (Observe, ObserveRunLoop, Host) throws -> Void) throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let recording = try Observe(options: .init(lossless: true, destination: path),
                                    onFailure: { print($0) }, onLimit: {})
        defer {
            recording.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        try recording.withTestRecording {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 30, y: 30, width: 360, height: 250),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            let host = HostSplitTests.makeHost(window: window)
            var stub = HostSplitTests.mountStub()
            stub.eventCall = { _, _, payload in payload.releaseBytes() }
            defer {
                host.stop()
                stub.keys.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            host.start()
            try test(recording, recording.makeRunLoop(), host)
        }
    }

    private static func waitForPosts(_ host: Host) throws {
        let deadline = Date().addingTimeInterval(3)
        while host.pending.posted > 0, Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        try check(host.pending.posted == 0, "Posted list work did not drain.")
    }

    private static func deferredListInput() throws {
        try withNativeHost { recording, loop, host in
            let window = host.primaryWindow.window
            let owner = Node(.element("ui-list"))
            owner.id = 550
            host.nodes[550] = owner
            owner.listeners["window"] = (1, 5, 0)
            let box = ListBox(host: host)
            box.table.allowsEmptySelection = true
            owner.view = box
            host.byView[ObjectIdentifier(box)] = owner
            box.frame = NSRect(x: 0, y: 0, width: 250, height: 120)
            window.contentView?.addSubview(box)
            let held = Node(.element("ui-row"))
            owner.append(held)
            defer { held.detach() }
            box.rowModel.windowStart(0, owner: owner)
            box.rowModel.viewRows(80)
            box.rowModel.finish(owner)
            box.layoutSubtreeIfNeeded()
            try waitForPosts(host)

            @MainActor func click(_ number: Int) throws -> NSEvent {
                try require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20),
                                              modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: number, clickCount: 1, pressure: 1), "Missing list click.")
            }

            window.makeKeyAndOrderFront(nil)
            func wheel(_ millisecondsAgo: Int64, delta: Int32) throws -> NSEvent {
                let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                               wheel1: delta, wheel2: 0, wheel3: 0), "Missing wheel input.")
                event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - UInt64(millisecondsAgo * 1_000_000)
                return try require(NSEvent(cgEvent: event), "Missing AppKit wheel input.")
            }
            let firstWheel = try wheel(25, delta: -160)
            let lastWheel = try wheel(10, delta: -520)
            let before = box.contentView.bounds.origin
            loop.dispatching(firstWheel, at: recording.now()) { box.scrollWheel(with: firstWheel) }
            loop.dispatching(lastWheel, at: recording.now()) { box.scrollWheel(with: lastWheel) }
            let deadline = Date().addingTimeInterval(3)
            while box.contentView.bounds.origin == before, Date() < deadline {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
            try check(box.contentView.bounds.origin != before, "AppKit did not scroll the windowed list.")
            try waitForPosts(host)
            box.scroll(toRow: 0)
            try waitForPosts(host)

            let selected = try click(10)
            loop.dispatching(selected, at: recording.now()) { box.select(row: 1) }
            loop.activity(.beforeWaiting, at: recording.now())
            host.post { host.send(777, 4, []) }
            let row = Node(.element("ui-row"))
            row.id = 551
            host.nodes[551] = row
            row.listeners["select"] = (2, 5, 0)
            owner.append(row)
            box.rowModel.finish(owner)
            try waitForPosts(host)

            let canceled = try click(11)
            loop.dispatching(canceled, at: recording.now()) { box.select(row: 2) }
            box.table.deselectAll(nil)
            try waitForPosts(host)
            loop.activity(.beforeWaiting, at: recording.now())
            recording.stop()

            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            let rows = try db.prepare("""
                SELECT input.msg, turns.node, input.os_time_ms
                FROM input JOIN turns ON turns.id=input.turn_id ORDER BY input.id
                """)
            let wheelTime = FrameRecords.nanoseconds(lastWheel.timestamp).map { $0 / 1_000_000 }
            try check(try rows.step() && rows.integer(0) == 22 && rows.integer(1) == 550 && rows.integer(2) == wheelTime,
                      "The viewport report did not retain the final wheel input.")
            try check(try rows.step() && rows.integer(0) == 1 && rows.integer(1) == 551,
                      "The placeholder click did not reach its posted selection turn.")
            try check(try !rows.step(), "Unrelated or canceled work got a native input.")
            let allInputs = try db.prepare("SELECT COUNT(*) FROM input")
            try check(try allInputs.step() && allInputs.integer(0) == 2,
                      "The canceled selection left an input row.")
        }
    }

    @MainActor private final class ButtonRelease {
        var time = 0.0
    }

    private static func heldButtonInput() throws {
        try withNativeHost { recording, loop, host in
            let window = host.primaryWindow.window
            let node = Node(.element("ui-button"))
            node.id = 650
            host.nodes[650] = node
            node.listeners["click"] = (3, 10, 0)
            host.makeView(node)
            let button = try require(node.view as? InputButton, "Host did not make a native recording button.")
            button.title = "Press"
            button.frame = NSRect(x: 20, y: 20, width: 100, height: 46)
            window.contentView?.addSubview(button)
            window.makeKeyAndOrderFront(nil)
            let position = button.convert(NSPoint(x: 50, y: 23), to: nil)
            let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: position, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 30, clickCount: 1, pressure: 1), "Missing button press.")
            let release = ButtonRelease()
            let timer = Timer(timeInterval: 0.09, repeats: false) { _ in
                MainActor.assumeIsolated {
                    release.time = ProcessInfo.processInfo.systemUptime
                    if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: position, modifierFlags: [],
                                                   timestamp: release.time, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 31, clickCount: 1, pressure: 0) {
                        NSApp.postEvent(up, atStart: true)
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
            defer { timer.invalidate() }
            loop.dispatching(down, at: recording.now()) {
                button.mouseDown(with: down)
            }
            try check(release.time - down.timestamp >= 0.05, "The test release did not follow a held press.")
            // AppKit can still expose the release here. A programmatic
            // action outside mouseDown has no native cause.
            try check(button.sendAction(button.action, to: button.target), "The programmatic button action did not run.")
            loop.activity(.beforeWaiting, at: recording.now())
            recording.stop()

            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            let rows = try db.prepare("SELECT input.msg, input.os_time_ms, turns.node FROM input JOIN turns ON turns.id=input.turn_id")
            let expected = FrameRecords.nanoseconds(release.time).map { $0 / 1_000_000 }
            try check(try rows.step() && rows.integer(0) == 2 && rows.integer(1) == expected && rows.integer(2) == 650,
                      "The button did not attach the actual release timestamp to its action.")
            try check(try !rows.step(), "A programmatic action acquired a stale native cause.")
            let turns = try db.prepare("SELECT COUNT(*) FROM turns WHERE node=650")
            try check(try turns.step() && turns.integer(0) == 2, "The button actions did not both reach the host.")
        }
    }

    private static func sliderDragInput() throws {
        try withNativeHost { recording, loop, host in
            let window = host.primaryWindow.window
            let node = Node(.element("ui-slider"))
            node.id = 651
            host.nodes[651] = node
            node.listeners["input"] = (3, 5, 0)
            host.makeView(node)
            let slider = try require(node.view as? InputSlider, "Host did not make a native recording slider.")
            slider.doubleValue = 50
            slider.frame = NSRect(x: 20, y: 20, width: 200, height: 32)
            window.contentView?.addSubview(slider)
            window.makeKeyAndOrderFront(nil)
            let start = slider.convert(NSPoint(x: 100, y: 16), to: nil)
            let finish = slider.convert(NSPoint(x: 170, y: 16), to: nil)
            let dragTime = ProcessInfo.processInfo.systemUptime
            let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: start, modifierFlags: [],
                                                     timestamp: dragTime - 0.09, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 40, clickCount: 1, pressure: 1),
                                   "Missing slider press.")
            let drag = try require(NSEvent.mouseEvent(with: .leftMouseDragged, location: finish, modifierFlags: [],
                                                     timestamp: dragTime, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 41, clickCount: 1, pressure: 1),
                                   "Missing slider drag.")
            // A CI mouse-down does not maintain the physical button state
            // needed by NSSliderCell's tracker. Feed a native queued drag
            // through the same tracking scope and actual slider target/action.
            var consumedDrag = false
            var sentAction = false
            loop.dispatching(down, at: recording.now()) {
                slider.trackingPress(down) {
                    NSApp.postEvent(drag, atStart: true)
                    let event = NSApp.nextEvent(matching: .leftMouseDragged, until: Date().addingTimeInterval(1),
                                                inMode: .eventTracking, dequeue: true)
                    consumedDrag = event?.eventNumber == drag.eventNumber
                    slider.doubleValue = 80
                    sentAction = slider.sendAction(slider.action, to: slider.target)
                }
            }
            try check(consumedDrag && sentAction, "The native slider action did not run for the queued drag.")
            try check(slider.sendAction(slider.action, to: slider.target), "The programmatic slider action did not run.")
            loop.activity(.beforeWaiting, at: recording.now())
            recording.stop()

            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            let rows = try db.prepare("""
                SELECT input.os_time_ms FROM input JOIN turns ON turns.id=input.turn_id
                WHERE input.msg=6 AND turns.node=651
                """)
            let expected = FrameRecords.nanoseconds(dragTime).map { $0 / 1_000_000 }
            try check(try rows.step() && rows.integer(0) == expected,
                      "The continuous slider did not attach the tracked drag timestamp to its delivery.")
            try check(try !rows.step(), "A later action duplicated the slider's tracked drag.")
        }
    }

    private static func inputWaits() throws {
        let ms: Int64 = 1_000_000
        func waits(_ steps: (ObserveRunLoop) -> Void) -> [ObserveRunLoop.InputWait] {
            var found: [ObserveRunLoop.InputWait] = []
            var cpu: Int64 = 0
            let loop = ObserveRunLoop(origin: origin, readCPU: { cpu += ms; return cpu }, writePass: { _, _, _, _ in },
                                      writeWait: { wait, _ in found.append(wait) }, writeInput: { _, _ in })
            steps(loop)
            return found
        }
        func times(_ found: [ObserveRunLoop.InputWait]) -> [[Int64]] { found.map { [$0.start / ms, $0.end / ms] } }

        /// AppKit runs the loop to wait for an event, as NSApplication.run does.
        func ask(_ loop: ObserveRunLoop, from: Int64, to: Int64, _ body: () -> Void) {
            var clock = [from * ms, to * ms]
            _ = loop.askingForEvent(now: { clock.removeFirst() }) {
                loop.activity(.entry, at: from * ms)
                body()
                loop.activity(.exit, at: to * ms)
                return nil
            }
        }

        let busy = waits { loop in
            ask(loop, from: 0, to: 300) {
                for pass: Int64 in 0..<3 { loop.activity(.beforeTimers, at: pass * 100 * ms) }
                loop.activity(.beforeWaiting, at: 300 * ms)
            }
        }
        try check(times(busy) == [[0, 100], [100, 200], [200, 300]], "AppKit looks between passes that do not sleep: \(busy)")
        try check(busy.allSatisfy { $0.cpu > 0 }, "A wait has no processor time.")

        let asleep = waits { loop in
            ask(loop, from: 0, to: 5_030) {
                loop.activity(.beforeTimers, at: 0)
                loop.activity(.beforeWaiting, at: 1 * ms)
                loop.activity(.afterWaiting, at: 5_000 * ms)
                loop.activity(.beforeWaiting, at: 5_030 * ms)
            }
        }
        try check(times(asleep) == [[5_000, 5_030]], "Sleep in which an event can arrive counted: \(asleep)")

        // Code that runs the loop itself takes no event, asleep or not.
        let spinning = waits { loop in
            ask(loop, from: 0, to: 500) {
                loop.activity(.beforeTimers, at: 0)
                loop.beginTick(at: 0)
                loop.activity(.entry, at: 10 * ms)
                loop.activity(.beforeTimers, at: 10 * ms)
                loop.activity(.beforeWaiting, at: 20 * ms)
                loop.activity(.afterWaiting, at: 400 * ms)
                loop.activity(.exit, at: 410 * ms)
                loop.finishTick()
                loop.activity(.beforeWaiting, at: 500 * ms)
            }
        }
        try check(times(spinning) == [[0, 500]], "A loop that takes no event looked like one that does: \(spinning)")

        // A panel, a drag or a resize asks for events from inside a tick.
        let modal = waits { loop in
            ask(loop, from: 0, to: 2_000) {
                loop.activity(.beforeTimers, at: 0)
                loop.beginTick(at: 0)
                for event: Int64 in 0..<4 {
                    let at = 20 + event * 400
                    ask(loop, from: at, to: at + 380) {
                        loop.activity(.beforeTimers, at: at * ms)
                        loop.activity(.beforeWaiting, at: at * ms)
                        loop.activity(.afterWaiting, at: (at + 380) * ms)
                    }
                }
                loop.finishTick()
                loop.activity(.beforeWaiting, at: 1_600 * ms)
            }
        }
        try check(times(modal) == [[0, 20], [400, 420], [800, 820], [1_200, 1_220]], "A panel was one long wait: \(modal)")
    }

    private static func followingNativeDispatch() throws {
        var rows: [ObserveRunLoop.Input] = []
        let loop = ObserveRunLoop(origin: origin, writePass: { _, _, _, _ in }, writeInput: { row, _ in rows.append(row) })

        for id: Int64 in [1, 2] {
            let event = try require(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                                       timestamp: 0.001, windowNumber: 0, context: nil,
                                                       subtype: 0, data1: Int(id), data2: 0), "Missing native test event.")
            let at = id * 100_000
            loop.dispatching(event, at: at) {
                _ = loop.send(identity: event, message: 10, timestamp: 0.001, window: 1, at: at) { id }
                loop.beginTurn(at: at + 100, input: id)
                loop.engineEnded(input: id, turn: id, at: at + 200)
                loop.sync(input: id, window: 1, id: id, at: at + 300)
            }
            loop.activity(.entry, at: at + 400)
            loop.activity(.beforeTimers, at: at + 500)
            loop.activity(.exit, at: at + 600)
        }
        try check(rows.map(\.id) == [1] && rows.first?.painted == nil,
                  "The first event remained pending when AppKit dispatched another event.")
        loop.activity(.entry, at: 210_000)
        loop.activity(.beforeTimers, at: 220_000)
        loop.activity(.beforeWaiting, at: 230_000)
        try check(rows.map(\.id) == [1, 2] && rows.last?.painted == 230_000,
                  "The later event did not retain its own pre-sleep boundary.")
    }

    private static func deferredOverflow() throws {
        var rows: [ObserveRunLoop.Input] = []
        let loop = ObserveRunLoop(origin: origin, writePass: { _, _, _, _ in },
                                  writeInput: { row, _ in rows.append(row) })
        var pending: [ObserveRunLoop.DeferredInput] = []
        var events: [NSEvent] = []
        for id in 1...68 {
            let event = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                        timestamp: 0.001, windowNumber: 0, context: nil,
                                                        eventNumber: id, clickCount: 1, pressure: 1),
                                    "Missing overflow event.")
            events.append(event)
            if id <= 64 {
                pending.append(try require(loop.deferInput(event, window: 3, at: Int64(id) * 100_000) { Int64(id) },
                                           "A deferred event was lost before its callback."))
            }
        }
        func reserve(_ id: Int64, at: Int64? = nil) throws -> ObserveRunLoop.DeferredInput {
            try require(loop.deferInput(events[Int(id - 1)], window: 3, at: at ?? id * 100_000) { id },
                        "Missing deferred overflow reservation.")
        }

        let first = try reserve(65)
        let duplicate = try reserve(65, at: 6_510_000)
        // Release the sole lease before the pass ends.
        _ = try reserve(66)
        let remaining = try reserve(67)
        _ = try reserve(67, at: 6_710_000)
        let direct = try reserve(68)
        loop.activity(.beforeWaiting, at: 7_000_000)
        try check(rows.isEmpty, "A canceled or unclaimed deferral produced an input.")
        try check(first.claim(queued: true) == nil && duplicate.claim(queued: false) == nil,
                  "Overflow was associated with a turn.")
        try check(rows.map(\.id) == [65] && rows[0].turn == nil && rows[0].received == 6_500_000,
                  "Two reservations for one event did not share one unlinked input.")
        try check(remaining.claim(queued: false) == nil && rows.map(\.id) == [65, 67],
                  "Canceling one reservation discarded the remaining delivery.")
        try check(loop.send(events[67], window: 3, at: 7_100_000, queued: false) { 680 } == nil
                      && direct.claim(queued: false) == nil && rows.map(\.id) == [65, 67, 68],
                  "Direct delivery and the deferred claim wrote separate inputs.")
        try check(rows[2].received == 6_800_000, "Direct delivery overwrote the first receipt time.")
        try check(loop.send(events[64], window: 3, at: 7_200_000, queued: false) { 650 } == nil
                      && rows.map(\.id) == [65, 67, 68],
                  "Direct delivery duplicated an overflow that was already written.")
        let revived = try reserve(66, at: 7_300_000)
        try check(revived.claim(queued: false) == nil && rows.last?.received == 7_300_000,
                  "A canceled reservation blocked or supplied timing for new delivery.")
        loop.activity(.stop, at: 8_000_000)
        try check(rows.map(\.id) == [65, 67, 68, 66] && pending.count == 64,
                  "An unclaimed input was written at stop or the 64 entries did not stay reserved.")
    }

    private static func pendingLimit() throws {
        var rows: [ObserveRunLoop.Input] = []
        let loop = ObserveRunLoop(origin: origin, writePass: { _, _, _, _ in }, writeInput: { row, _ in rows.append(row) })
        let events = (1...65).map { _ in NSObject() }
        for (index, event) in events.enumerated() {
            let id = Int64(index + 1)
            let input = loop.send(identity: event, message: 10, timestamp: 0, window: 1, at: id) { id }
            try check(input == (id <= 64 ? id : nil), "Pending input limit differs")
        }
        try check(rows.map(\.id) == [65], "Overflow lost its row or stayed pending")
        loop.activity(.beforeWaiting, at: 66)
        try check(rows.map(\.id).sorted() == Array(1...65), "Pending inputs did not close exactly once")
        try check(rows.allSatisfy { $0.osTimeMs == nil && $0.turn == nil && $0.sync == nil && $0.painted == nil },
                  "Zero event time or missing milestones were recorded as times")
    }
}
