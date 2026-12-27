import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum TurnQueueModelTests {
    static let model = "turn_queue"
    static let cases: [Case] = [
        Case("TurnQueueModelTests.oneTurnAtATimeTest") { try oneTurnAtATimeTest() },
        Case("TurnQueueModelTests.queuedInArrivalOrderTest") { try queuedInArrivalOrderTest() },
        Case("TurnQueueModelTests.nothingOvertakesTest") { try nothingOvertakesTest() },
        Case("TurnQueueModelTests.nestedLoopRunsNothingTest") { try nestedLoopRunsNothingTest() },
        Case("TurnQueueModelTests.stepKeepsItsPlaceTest") { try stepKeepsItsPlaceTest() },
        Case("TurnQueueModelTests.gestureDuringTheTurnOfAStepTest") { try gestureDuringTheTurnOfAStepTest() },
        Case("TurnQueueModelTests.clickDuringAnswersTest") { try clickDuringAnswersTest() },
        Case("TurnQueueModelTests.answersOfTheTurnComeFirstTest") { try answersOfTheTurnComeFirstTest() },
        Case("TurnQueueModelTests.answersShareATurnTest") { try answersShareATurnTest() },
        Case("TurnQueueModelTests.answersPassAGestureTest") { try answersPassAGestureTest() },
        Case("TurnQueueModelTests.keyActsAsIfPressedNowTest") { try keyActsAsIfPressedNowTest() },
        Case("TurnQueueModelTests.removedNodeForgottenTest") { try removedNodeForgottenTest() },
        Case("TurnQueueModelTests.acknowledgeFirstTest") { try acknowledgeFirstTest() },
        Case("TurnQueueModelTests.noTurnAfterRetireTest") { try noTurnAfterRetireTest() },
        Case("TurnQueueModelTests.drainedAfterMountTest") { try drainedAfterMountTest() },
        Case("TurnQueueModelTests.heldWindows") { try heldWindows() },
        Case("TurnQueueModelTests.seededWalk") { try seededWalk() },
    ]

    private static let first = QueuedEvent(node: 1, handler: 1, payload: [10])
    private static let second = QueuedEvent(node: 1, handler: 2, payload: [20])
    private static let third = QueuedEvent(node: 2, handler: 0, payload: [])
    private static let answerA = answer(7)
    private static let answerB = answer(8)
    private static func answer(_ id: UInt64, payload: [UInt8] = [32]) -> QueuedEvent {
        QueuedEvent(node: Wire.effectNode, handler: 0, payload: payload,
                    service: ServiceDelivery(request: ServiceRequest(id: id), .last(.ok), handles: [], timer: false))
    }
    private static let ack = QueuedEvent(node: UInt32.max, handler: 0, payload: [254])

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let queue = TurnQueue(), steps = Steps()
        var observed: ItfValue?
        let fields = Set(["applying", "collecting", "performing", "queued", "given", "retired", "reply"])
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
                let reply = try perform(step, on: queue, steps)
                observed = .record([
                    "applying": .bool(queue.applying),
                    "performing": .bool(queue.performing),
                    "collecting": .bool(queue.collecting),
                    "queued": .list(queue.queued.map(steps.encode)),
                    "given": .list(queue.given.map(steps.encode)),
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

    /// The steps of a trace, by the names that the model has for them, and its
    /// two windows.
    @MainActor
    private final class Steps {
        private static let windows = [NSObject(), NSObject()]
        private var names: [ObjectIdentifier: Int] = [:]
        private var made: [InputStep] = []

        private static func window(_ number: Int) -> ObjectIdentifier { ObjectIdentifier(windows[number - 1]) }

        func event(_ decoded: QueuedEvent) -> QueuedEvent {
            var event = decoded
            let number = Int(decoded.recipient)
            guard decoded.node == UInt32.max, 2...4 ~= number else {
                if decoded.node <= 2 { event.window = Self.window(Int(decoded.node)) }
                return event
            }
            let step = InputStep(waits: number < 4, givesKey: number == 4) {}
            names[ObjectIdentifier(step)] = number
            made.append(step)
            return QueuedEvent(step, in: Self.window(number == 3 ? 2 : 1))
        }

        func gesture(_ decoded: QueuedEvent) throws -> InputStep {
            try require(made.last { $0.waits && names[ObjectIdentifier($0)] == Int(decoded.recipient) }, "No such gesture waits.")
        }

        func encode(_ event: QueuedEvent) -> ItfValue {
            let handler = event.step.flatMap { names[ObjectIdentifier($0)] } ?? Int(event.recipient)
            return .tuple([.int(Int(event.node)), .int(handler), .list(event.payload.map { .int(Int($0)) })])
        }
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
        return n == Wire.effectNode && h != 0 ? answer(UInt64(h), payload: bytes) : QueuedEvent(node: n, handler: h, payload: bytes)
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

    private static func perform(_ state: ItfTrace.State, on queue: TurnQueue, _ steps: Steps) throws -> ItfValue {
        guard state.picks.count == (["send", "enqueue", "answerNext", "place", "release", "forget"].contains(state.action) ? 1 : 0) else {
            throw ItfProblem("Unexpected MBT picks for \(state.action)")
        }
        switch state.action {
        case "init": break
        case "send": return reply(queue.send(steps.event(try decodeEvent(state.picks["event"]))))
        case "enqueue": queue.enqueue(steps.event(try decodeEvent(state.picks["event"])))
        case "answerNext": queue.answerNext(try decodeEvent(state.picks["event"]))
        case "place": queue.place(steps.event(try decodeEvent(state.picks["event"])))
        case "release": queue.release(try steps.gesture(try decodeEvent(state.picks["gesture"])))
        case "beginKey": queue.beginKey()
        case "endKey": queue.endKey()
        case "forget":
            guard let node = state.picks["node"]?.int.flatMap(UInt32.init(exactly:)) else {
                throw ItfProblem("Invalid node in forget")
            }
            _ = queue.forget(node: node)
        case "sendDirect": return reply(queue.sendDirect())
        case "collect": queue.collect()
        case "settle": queue.settle()
        case "beginApply": queue.beginApply()
        case "endApply": queue.endApply()
        case "beginStep": queue.beginStep()
        case "endStep": queue.endStep()
        case "acknowledge": queue.acknowledge()
        case "retire": queue.retire()
        case "drain":
            return queue.drain().map { .variant("Drained", steps.encode($0)) } ?? tag("Empty")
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

    private static func turn(_ queue: TurnQueue) {
        queue.beginApply()
        queue.endApply()
    }

    private static func nothingOvertakesTest() throws {
        let queue = TurnQueue()
        queue.enqueue(first)
        try check(queue.send(second) == .queued, "An event overtook one that waited for its turn.")
        try check(queue.sendDirect() == .deferred, "A direct turn overtook events that waited.")
        try check(queue.drain() == first, "The first arrival did not drain first.")
        turn(queue)
        try check(queue.send(third) == .queued, "An event overtook the queue between two turns.")
        try check(queue.drain() == second, "The second arrival did not drain second.")
        turn(queue)
        try check(queue.drain() == third, "The last arrival did not drain last.")
        turn(queue)
        try check(queue.drain() == nil && queue.sendDirect() == .run, "An empty queue held back a direct turn.")
    }

    private static func nestedLoopRunsNothingTest() throws {
        let queue = TurnQueue()
        try check(queue.send(first) == .run, "Idle send did not run.")
        queue.beginApply()
        try check(queue.send(second) == .queued && queue.drain() == nil, "A turn started inside another.")
        try check(queue.send(third) == .queued && queue.drain() == nil && queue.queued == [second, third],
                  "A drain during a turn changed the queue.")
        queue.endApply()
        try check(queue.drain() == second, "The first arrival did not drain after the turn.")
    }

    private static func stepKeepsItsPlaceTest() throws {
        let queue = TurnQueue()
        let step = QueuedEvent(InputStep {})
        queue.enqueue(step)
        queue.enqueue(third)
        try check(queue.drain() == step, "The step did not drain first.")
        queue.beginStep()
        try check(queue.send(first) == .run, "A step's own event waited behind later input.")
        queue.beginApply()
        try check(queue.send(second) == .queued, "An event of a step's turn did not wait.")
        queue.endApply()
        try check(queue.drain() == nil && queue.send(first) == .run, "Later input ran inside a step.")
        turn(queue)
        queue.endStep()
        try check(queue.send(first) == .queued && queue.drain() == third, "The step changed the order behind it.")
    }

    private static func clickDuringAnswersTest() throws {
        let queue = TurnQueue()
        queue.enqueue(answerA)
        try check(queue.drain() == answerA, "The answer did not drain.")
        queue.collect()
        queue.enqueue(first)
        queue.enqueue(answerB)
        queue.settle()
        turn(queue)
        try check(queue.drain() == first, "A later answer overtook a click.")
        turn(queue)
        try check(queue.drain() == answerB, "The click dropped a later answer.")
        queue.collect()
        try check(queue.drain() == nil && queue.collecting, "An empty queue ended the turn that answers share.")
        queue.settle()
        turn(queue)
        try check(queue.drain() == nil && queue.send(first) == .run, "The last answer held back the next event.")
    }

    private static func answersOfTheTurnComeFirstTest() throws {
        let queue = TurnQueue(), windows = [NSObject(), NSObject()].map { ObjectIdentifier($0) }
        let gesture = QueuedEvent(InputStep(waits: true) {}, in: windows[1])
        var held = third, click = first, later = second
        (held.window, click.window, later.window) = (windows[1], windows[0], windows[0])
        queue.enqueue(gesture)
        queue.enqueue(held)
        try check(queue.send(click) == .run, "A gesture held back another window.")
        queue.beginApply()
        try check(queue.send(later) == .queued, "An event ran inside a turn.")
        queue.answerNext(answerA)
        queue.answerNext(answerB)
        try check(queue.removeServiceEvents(for: ServiceRequest(id: 8)) == [answerB], "A cancelled answer stayed.")
        queue.answerNext(answerB)
        queue.endApply()
        try check(queue.queued == [gesture, held, answerA, answerB, later], "The answers of a turn have another place.")
        for answer in [answerA, answerB] {
            try check(queue.drain() == answer, "Later input overtook the answer of a turn before it.")
            queue.collect()
        }
        queue.settle()
        turn(queue)
        try check(queue.drain() == later, "The answers lost the input behind them.")
    }

    private static func answersShareATurnTest() throws {
        let queue = TurnQueue()
        queue.enqueue(answerA)
        queue.enqueue(answerB)
        try check(queue.drain() == answerA, "The first answer did not drain first.")
        queue.collect()
        try check(queue.drain() == answerB, "The second answer could not join the first.")
        queue.collect()
        queue.settle()
        turn(queue)
        try check(queue.send(first) == .run, "A settled group held back the next event.")
    }

    private static func gestureDuringTheTurnOfAStepTest() throws {
        let queue = TurnQueue(), step = QueuedEvent(InputStep {}), gesture = QueuedEvent(InputStep {})
        queue.enqueue(step)
        queue.enqueue(first)
        try check(queue.drain() == step, "The step did not come first.")
        queue.beginStep()
        queue.beginApply()
        try check(queue.mustWait(), "A gesture ran inside a turn.")
        queue.arrive(gesture)
        queue.endApply()
        queue.endStep()
        try check(queue.drain() == first && queue.drain() == gesture, "A gesture during a turn overtook older input.")
    }

    private static func answersPassAGestureTest() throws {
        let queue = TurnQueue(), window = NSObject()
        let gesture = InputStep(waits: true) {}, click = QueuedEvent(gesture, in: ObjectIdentifier(window))
        var later = first
        later.window = ObjectIdentifier(window)
        queue.enqueue(click)
        try check(queue.drain() == nil && queue.send(later) == .queued, "Input passed a gesture of its window.")
        try check(queue.send(third) == .run, "A gesture held back another window.")
        turn(queue)
        queue.enqueue(answerA)
        queue.enqueue(answerB)
        for answer in [answerA, answerB] {
            try check(queue.drain() == answer, "A gesture held back the answer that brings its row.")
            queue.collect()
        }
        queue.settle()
        queue.beginApply()
        queue.release(gesture)
        queue.endApply()
        try check(queue.drain() == click, "The gesture lost its place to the input behind it.")
        queue.beginStep()
        queue.endStep()
        try check(queue.drain() == later && queue.isEmpty, "The input behind the gesture was lost.")
    }

    private static func keyActsAsIfPressedNowTest() throws {
        let queue = TurnQueue()
        let keys = (0..<2).map { _ in QueuedEvent(InputStep(givesKey: true) {}) }
        for key in keys { queue.enqueue(key) }
        try check(queue.drain() == keys[0], "The first key did not come first.")
        queue.beginKey()
        try check(queue.send(first) == .run, "What a key does waited behind the next key.")
        turn(queue)
        queue.enqueue(second)
        try check(queue.send(first) == .queued, "What a key does came out of order.")
        for event in [second, first] {
            try check(queue.drain() == event, "What a key does came out of order.")
            turn(queue)
        }
        try check(queue.drain() == nil && queue.hasReady, "The next key came before the first had done.")
        queue.endKey()
        try check(queue.drain() == keys[1], "The next key was lost.")
    }

    private static func removedNodeForgottenTest() throws {
        let queue = TurnQueue()
        try check(queue.send(first) == .run, "Idle send did not run.")
        queue.beginApply()
        _ = queue.send(second)
        _ = queue.send(third)
        try check(queue.forget(node: 1) == [second] && queue.queued == [third],
                  "An event stayed for a node that left.")
        queue.endApply()
        try check(queue.drain() == third, "Forgetting a node took another node's event.")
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

    private static func drainedAfterMountTest() throws {
        let queue = TurnQueue()
        try check(queue.sendDirect() == .run, "Direct mount did not run.")
        turn(queue)
        queue.acknowledge()
        try check(queue.send(first) == .queued, "An event overtook the mount acknowledgment.")
        try check(queue.drain() == ack, "The mount acknowledgment did not drain first.")
        turn(queue)
        try check(queue.drain() == first, "The event after the mount was lost.")
    }

    /// A gesture that waits for its row holds its window and nothing else.
    /// Whatever happens, each window hears its input in order and loses none.
    private static func heldWindows() throws {
        var seed: UInt64 = 57
        func draw(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(UInt32(truncatingIfNeeded: seed >> 32) % UInt32(bound))
        }
        let windows = [NSObject(), NSObject()].map { ObjectIdentifier($0) }
        var held = 0, passed = 0
        for _ in 0..<200 {
            let queue = TurnQueue()
            var arrived: [[UInt32]] = [[], [], []], heard: [[UInt32]] = [[], [], []]
            var numbers: [ObjectIdentifier: UInt32] = [:], waiting: [InputStep] = []
            var next: UInt32 = 0
            func add(waits: Bool) {
                let lane = draw(waits ? 2 : 3)
                next += 1
                arrived[lane].append(next)
                if waits {
                    let step = InputStep(waits: true) {}
                    numbers[ObjectIdentifier(step)] = next
                    waiting.append(step)
                    queue.place(QueuedEvent(step, in: windows[lane]))
                } else {
                    var event = QueuedEvent(node: next, handler: 0, payload: [])
                    event.window = lane < 2 ? windows[lane] : nil
                    let blocked = waiting.contains { step in arrived[lane].contains(numbers[ObjectIdentifier(step)] ?? 0) }
                    if queue.mustWait(in: event.window) { _ = queue.send(event) } else { heard[lane].append(next) }
                    if blocked { held += 1 } else if !waiting.isEmpty { passed += 1 }
                }
            }
            func hear() throws {
                while let event = queue.drain() {
                    let number = event.step.flatMap { numbers[ObjectIdentifier($0)] } ?? event.node
                    try check(!waiting.contains { $0 === event.step }, "A gesture ran before its row came.")
                    heard[event.window.map { $0 == windows[0] ? 0 : 1 } ?? 2].append(number)
                }
            }
            for _ in 0..<20 {
                switch draw(4) {
                case 0: add(waits: true)
                case 1 where !waiting.isEmpty: queue.release(waiting.remove(at: draw(waiting.count)))
                default: add(waits: false)
                }
                if draw(2) == 0 { try hear() }
                for lane in 0..<3 {
                    try check(Array(arrived[lane].prefix(heard[lane].count)) == heard[lane], "Input was heard out of order: \(heard[lane]).")
                }
            }
            try hear()
            try check(heard[2] == arrived[2], "A gesture held back what belongs to no window.")
            for step in waiting { queue.release(step) }
            waiting = []
            try hear()
            try check(heard == arrived && queue.queued.isEmpty, "Input was lost.")
        }
        try check(held > 100 && passed > 100, "The walk held back \(held) events and let \(passed) pass.")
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
                for event in expected {
                    try check(queue.drain() == event, "The drain did not follow the queue.")
                    turn(queue)
                }
                try check(queue.drain() == nil, "A turn left queued events.")
                expected.removeAll()
            }
            queue.retire()
            try check(queue.queued.isEmpty && queue.send(first) == .dropped, "Retirement left live events.")
        }
    }
}
