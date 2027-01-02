import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport

@MainActor
enum EffectRecordsModelTests {
    static let model = "effect_records"
    static let cases: [Case] = [
        Case("EffectRecordsModelTests.threadedCapture") { try threadedCapture() },
    ]

    @MainActor private final class Completion {
        var delivered = false
        var startedAsExpected = false
    }

    private struct Flight {
        var records = EffectRecords()
        var rows: [ItfValue] = []

        mutating func apply(_ action: EffectRecords.Action) {
            if let row = records.apply(action) {
                rows.append(.text(row.rawValue))
            }
        }

        var value: ItfValue {
            .record(["phase": .text(records.phase.rawValue), "rows": .list(rows)])
        }
    }

    // The posted outcome and crossing state constrain the model's input.
    // The recorder itself owns the phase and the author-facing row stream.
    private static func projection(_ state: ItfValue) throws -> ItfValue {
        guard case .record(let fields) = state, case .list(let flights) = fields["state"], flights.count == 3 else {
            throw ItfProblem("Expected three effect slots")
        }
        return .list(try flights.map { flight in
            guard case .record(let fields) = flight, let phase = fields["phase"], let rows = fields["rows"] else {
                throw ItfProblem("Expected effect phase and rows")
            }
            return .record(["phase": phase, "rows": rows])
        })
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var flights = Array(repeating: Flight(), count: 3)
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
                try perform(step, index: index, flights: &flights)
                observed = .list(flights.map(\.value))
                guard observed == state else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private static func perform(_ step: ItfTrace.State, index: Int, flights: inout [Flight]) throws {
        if index == 0 {
            guard step.action == "init", step.picks.isEmpty else { throw ItfProblem("Expected init at step 0") }
            return
        }
        guard let action = EffectRecords.Action(rawValue: step.action),
              let id = step.picks["id"]?.int, (1...flights.count).contains(id) else {
            throw ItfProblem("Expected an effect action and a valid slot")
        }
        var keys: Set<String> = ["id"]
        switch action {
        case .wait, .effect:
            keys.insert("kind")
            guard let kind = step.picks["kind"]?.int, UInt16(exactly: kind) != nil else {
                throw ItfProblem("Invalid service kind")
            }
        case .resultPosted, .resultDelivered, .finishHttp, .complete, .workerReplied:
            keys.insert("outcome")
            guard let outcome = step.picks["outcome"]?.int, ObserveOutcome(rawValue: Int64(outcome)) != nil else {
                throw ItfProblem("Invalid outcome code")
            }
        default: break
        }
        guard Set(step.picks.keys) == keys else { throw ItfProblem("Unexpected MBT picks for \(step.action)") }
        flights[id - 1].apply(action)
    }

    private static func threadedCapture() throws {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let supplied = ProcessInfo.processInfo.environment["ROC_EFFECT_RECORDS_TEST_CAPTURE"]
        let recording = try Observe(options: .init(lossless: true, destination: supplied ?? temporary),
                                    onFailure: { print($0) }, onLimit: {})
        defer {
            recording.writer.stop()
            if supplied == nil { try? FileManager.default.removeItem(atPath: temporary) }
        }
        let tick = ObserveTick(recording, window: recording.nextID())
        let asked = tick.beginTurn()
        let dropped = EffectObservation(recording, id: 1, kind: 13)
        dropped.step(.startWork)
        let accepted = EffectObservation(recording, id: 2, kind: 13)
        accepted.step(.startWork)
        let waiting = EffectObservation(recording, id: 3, kind: 13)
        waiting.step(.startWork)
        waiting.step(.cancelEffect, outcome: .cancelled)
        tick.finishTurn(asked, engineDone: recording.now(), event: nil, handles: false, bytes: 0, layout: false)

        let posted = DispatchSemaphore(value: 0)
        let producerDone = DispatchGroup()
        let completion = Completion()
        producerDone.enter()
        Thread {
            recording.registerThread("capture-file")
            let neverStarted = waiting.begin() == nil
            let late = dropped.begin()?.finish(.ok)
            let result = accepted.begin()?.finish(.failed)
            MainActorHop.post {
                completion.startedAsExpected = neverStarted && late != nil
                if let result { accepted.accept(result) }
                let payload = Wire.serviceAnswer(tag: 13, [], handleCount: 0, last: true)
                accepted.answered(.last(.failed), bytes: payload.count)
                let answer = tick.beginTurn()
                accepted.step(.send)
                let event = QueuedEvent(node: Wire.effectNode, handler: 0, payload: payload,
                                        service: ServiceDelivery(request: ServiceRequest(id: 2), .last(.failed), handles: [], timer: false))
                tick.finishTurn(answer, engineDone: recording.now(), event: event, handles: false, answers: 1, bytes: 0, layout: false)
                completion.delivered = true
            }
            recording.threadExit()
            posted.signal()
            producerDone.leave()
        }.start()
        posted.wait()
        dropped.step(.cancelEffect, outcome: .cancelled)
        try MainLoop.wait { completion.delivered }
        producerDone.wait()
        tick.finish()
        try check(completion.startedAsExpected, "A cancelled request started, or one that ran did not.")
        try check(recording.writer.stop() == .complete, "Effect capture did not finish.")

        let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
        let crossings = try db.prepare("""
            SELECT action, name FROM transitions JOIN threads ON transitions.thread_id = threads.id
             WHERE model = 'effect_records' AND action IN ('resultPosted', 'resultDelivered', 'cancelEffect')
             ORDER BY seq
            """)
        for (action, thread) in [("cancelEffect", "ui"), ("resultPosted", "capture-file"), ("resultPosted", "capture-file"),
                                 ("cancelEffect", "ui"), ("resultDelivered", "ui")] {
            try check(try crossings.step() && crossings.text(0) == action && crossings.text(1) == thread,
                      "The result crossing lost its thread or order.")
        }
        try check(try !crossings.step(), "Unexpected result crossing.")

        let rows = try db.prepare("""
            SELECT effect_id, event, coalesce(outcome, '') FROM effects ORDER BY id
            """)
        for (id, event, outcome) in [
            (1, "requested", ""), (1, "queued", ""), (2, "requested", ""), (2, "queued", ""),
            (3, "requested", ""), (3, "queued", ""), (3, "cancelled", "cancelled"),
            (1, "started", ""), (2, "started", ""),
            (1, "cancelled", "cancelled"), (2, "completed", "failed"), (2, "delivered", ""),
        ] {
            try check(try rows.step() && rows.integer(0) == Int64(id) && rows.text(1) == event && rows.text(2) == outcome,
                      "The recorded effect rows differ after the crossing.")
        }
        try check(try !rows.step(), "The cancel race produced an extra effect row.")
    }
}
