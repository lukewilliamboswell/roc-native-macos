import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum TurnQueueModelTests {
    static let model = "turn_queue"
    static let cases: [Case] = [
        Case("TurnQueueModelTests.oneTurnAtATimeTest") { try oneTurnAtATimeTest() },
        Case("TurnQueueModelTests.queuedInArrivalOrderTest") { try queuedInArrivalOrderTest() },
        Case("TurnQueueModelTests.acknowledgeFirstTest") { try acknowledgeFirstTest() },
        Case("TurnQueueModelTests.noTurnAfterRetireTest") { try noTurnAfterRetireTest() },
        Case("TurnQueueModelTests.strandedAfterMountTest") { try strandedAfterMountTest() },
        Case("TurnQueueModelTests.seededWalk") { try seededWalk() },
    ]

    private static let first = QueuedEvent(node: 1, handler: 1, payload: [10])
    private static let second = QueuedEvent(node: 1, handler: 2, payload: [20])
    private static let third = QueuedEvent(node: 2, handler: 0, payload: [])
    private static let ack = QueuedEvent(node: UInt32.max, handler: 0, payload: [254])

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let queue = TurnQueue()
        var observed: ItfValue?
        let fields = Set(["applying", "queued", "retired", "reply"])
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let variables) = step.values, case .record(let state) = variables["state"],
                      fields.isSubset(of: state.keys), (step.action == "init") == (index == 0) else {
                    throw ItfProblem("Expected a turn queue state with init only at step 0")
                }
                // Phase and arrival history describe how the host drives the queue.
                // Compare every modeled field belonging to the queue itself.
                let expectedState = ItfValue.record(state.filter { fields.contains($0.key) })
                expected = expectedState.description
                let stopping = ReplayFailure(model: model, trace: file.path, step: index,
                                             problem: "Swift stopped during \(step.action)",
                                             expected: expected, observed: observed, stopped: true)
                try report(.step(stopping.description))
                let reply = try perform(step, on: queue)
                observed = .record([
                    "applying": .bool(queue.applying),
                    "queued": .list(queue.queued.map(encodeEvent)),
                    "retired": .bool(queue.retired),
                    "reply": reply,
                ])
                guard observed == expectedState else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private static func encodeEvent(_ event: QueuedEvent) -> ItfValue {
        .tuple([.int(Int(event.node)), .int(Int(event.handler)), .list(event.payload.map { .int(Int($0)) })])
    }

    private static func decodeEvent(_ value: ItfValue?) throws -> QueuedEvent {
        guard case .tuple(let values) = value, values.count == 3,
              let n = values[0].int.flatMap(UInt32.init(exactly:)),
              let h = values[1].int.flatMap(UInt32.init(exactly:)),
              case .list(let payload) = values[2] else {
            throw ItfProblem("Invalid event in send")
        }
        let bytes = payload.compactMap { $0.int.flatMap(UInt8.init(exactly:)) }
        guard bytes.count == payload.count else { throw ItfProblem("Invalid byte in send") }
        return QueuedEvent(node: n, handler: h, payload: bytes)
    }

    private static func tag(_ name: String) -> ItfValue { .variant(name, .tuple([])) }

    private static func reply(_ disposition: TurnQueue.Disposition) -> ItfValue {
        switch disposition {
        case .run: return tag("Run")
        case .queued: return tag("Queued")
        case .deferred: return tag("Deferred")
        case .dropped: return tag("Dropped")
        }
    }

    private static func perform(_ state: ItfTrace.State, on queue: TurnQueue) throws -> ItfValue {
        guard state.picks.count == (state.action == "send" ? 1 : 0) else {
            throw ItfProblem("Unexpected MBT picks for \(state.action)")
        }
        switch state.action {
        case "init": break
        case "send": return reply(queue.send(try decodeEvent(state.picks["event"])))
        case "sendDirect": return reply(queue.sendDirect())
        case "beginApply": queue.beginApply()
        case "endApply": queue.endApply()
        case "acknowledge": queue.acknowledge()
        case "retire": queue.retire()
        case "drain":
            return queue.drain().map { .variant("Drained", encodeEvent($0)) } ?? tag("Empty")
        default: throw ItfProblem("Unknown action \(state.action)")
        }
        return tag("Done")
    }

    private static func oneTurnAtATimeTest() throws {
        let queue = TurnQueue()
        try check(queue.send(first) == .run, "Idle send did not run.")
        queue.beginApply()
        try check(queue.sendDirect() == .deferred && queue.applying, "Direct turn entered an active turn.")
        try check(queue.drain() == nil, "An active turn allowed a drain.")
        queue.endApply()
        try check(queue.drain() == nil && !queue.applying, "The finished turn left a deferred direct event.")
    }

    private static func queuedInArrivalOrderTest() throws {
        let queue = TurnQueue()
        try check(queue.send(first) == .run, "Idle send did not run.")
        queue.beginApply()
        try check(queue.send(second) == .queued && queue.send(third) == .queued, "An active turn accepted a second turn.")
        queue.endApply()
        try check(queue.drain() == second, "The first arrival did not drain first.")
        queue.beginApply()
        queue.endApply()
        try check(queue.drain() == third, "The last arrival did not drain last.")
        queue.beginApply()
        queue.endApply()
        try check(queue.drain() == nil, "The queue held an extra event.")
    }

    private static func acknowledgeFirstTest() throws {
        let queue = TurnQueue()
        try check(queue.send(first) == .run, "Idle send did not run.")
        queue.beginApply()
        _ = queue.send(second)
        queue.endApply()
        queue.acknowledge()
        try check(queue.drain() == ack, "A queued event overtook startup acknowledgment.")
        queue.beginApply()
        queue.endApply()
        try check(queue.drain() == second, "Startup acknowledgment displaced a queued event.")
    }

    private static func noTurnAfterRetireTest() throws {
        let queue = TurnQueue()
        try check(queue.send(first) == .run, "Idle send did not run.")
        queue.beginApply()
        _ = queue.send(second)
        queue.retire()
        try check(queue.send(third) == .dropped && queue.sendDirect() == .dropped, "A retired queue accepted a turn.")
        queue.endApply()
        queue.acknowledge()
        try check(queue.drain() == nil && queue.queued.isEmpty && queue.retired, "A retired queue held an event.")
    }

    private static func strandedAfterMountTest() throws {
        let queue = TurnQueue()
        try check(queue.sendDirect() == .run, "Direct mount did not run.")
        queue.beginApply()
        queue.endApply()
        queue.acknowledge()
        try check(!queue.applying && queue.queued == [ack], "Mount did not leave its acknowledgment for the next send.")
        try check(queue.send(first) == .run, "Stranded acknowledgment changed the next send's disposition.")
        queue.beginApply()
        queue.endApply()
        try check(queue.drain() == ack, "The next send did not drain the mount acknowledgment.")
    }

    private static func seededWalk() throws {
        var seed: UInt64 = 26
        func draw(_ bound: UInt32) -> UInt32 {
            seed = seed &* 6364136223846793005 &+ 1
            return UInt32(truncatingIfNeeded: seed >> 32) % bound
        }
        for _ in 0..<64 {
            let queue = TurnQueue()
            var expected: [QueuedEvent] = []
            for _ in 0..<8 {
                let direct = draw(2) == 0
                let event = QueuedEvent(node: 1 + draw(100), handler: draw(20), payload: [UInt8(draw(256))])
                let decision = direct ? queue.sendDirect() : queue.send(event)
                try check(decision == .run, "The next send did not start a turn.")
                queue.beginApply()
                for _ in 0..<draw(6) {
                    let event = QueuedEvent(node: 1 + draw(100), handler: draw(20), payload: [UInt8(draw(256))])
                    try check(queue.send(event) == .queued, "A callback ran during a turn.")
                    expected.append(event)
                }
                queue.endApply()
                if draw(2) == 0 {
                    queue.acknowledge()
                    expected.insert(ack, at: 0)
                }
                try check(queue.queued == expected, "Arrival order or acknowledgment priority changed.")
                if !direct {
                    for event in expected {
                        try check(queue.drain() == event, "The drain did not follow the queue.")
                        queue.beginApply()
                        queue.endApply()
                    }
                    try check(queue.drain() == nil, "An ordinary send left queued events.")
                    expected.removeAll()
                }
            }
            queue.retire()
            try check(queue.queued.isEmpty && queue.send(first) == .dropped, "Retirement left live events.")
        }
    }
}
