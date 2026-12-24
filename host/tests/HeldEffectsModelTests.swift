import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum HeldEffectsModelTests {
    static let model = "held_effects"
    static let cases: [Case] = [
        Case("HeldEffectsModelTests.fireImmediateTimerTest") { try fireImmediateTimerTest() },
        Case("HeldEffectsModelTests.zeroMsTimerDuringAdvanceTest") { try zeroMsTimerDuringAdvanceTest() },
        Case("HeldEffectsModelTests.cancelLaterDueTimerTest") { try cancelLaterDueTimerTest() },
        Case("HeldEffectsModelTests.timeoutAndTimerSameInstantTest") { try timeoutAndTimerSameInstantTest() },
        Case("HeldEffectsModelTests.liveHttpReservesNumberTest") { try liveHttpReservesNumberTest() },
        Case("HeldEffectsModelTests.stagedMismatchRejectedTest") { try stagedMismatchRejectedTest() },
        Case("HeldEffectsModelTests.envelopesAndRefusals") { try envelopesAndRefusals() },
        Case("HeldEffectsModelTests.clockOverflow") { try clockOverflow() },
    ]

    @MainActor
    private final class Run {
        let held = HeldEffects()
        var stages: [String] = []
        var uses: [ItfValue] = []
        var replies: [HeldEffects.Delivery] = []
        var delivered: [Int] = []
        var answers: [Int: Int] = [:]
        var advancing = false
        var initialCount = 0

        func hold(_ kind: HeldEffect.Kind) {
            _ = held.hold(id: UInt64(held.issued.count + 1), kind)
        }

        func record(_ effect: HeldEffects.Delivery) {
            replies.append(effect)
            if case .http(.response(_, _, let body), _) = effect.content, let serial = body.first {
                uses.append(.record(["serial": .int(Int(serial)), "effect": .int(effect.number)]))
            }
            delivered.append(effect.number)
            answers[effect.number, default: 0] += 1
        }

        @discardableResult
        func stage(_ url: String) -> String? {
            // The body is the stage's serial. The replay reads it back from the
            // delivered answer, independently of issue order.
            let problem = held.stage(url: url, .response(status: 200, headers: [:], body: Data([UInt8(stages.count + 1)])))
            if problem == nil { stages.append(url) }
            return problem
        }

        func begin(advancing: Bool = false) {
            self.advancing = advancing
            initialCount = held.issued.count
            delivered = []
            replies = []
        }

        func advance(_ ms: Int64, issue: Bool = false, cancel: UInt64 = 0) throws {
            begin(advancing: true)
            let problem = held.advanceTime(by: ms) { effect in
                record(effect)
                if delivered.count == 1 {
                    if issue { hold(.timer(0)) }
                    if cancel > 0 { _ = held.cancelHeld(id: cancel) }
                }
            }
            try check(problem == nil, "Expected the virtual clock to advance.")
        }

        /// The model's name for a mode, for reading a trace and for comparing with it.
        private static func name(of live: LiveEffects) -> String {
            switch live {
            case .none: "None"
            case .all: "All"
            case .entropyOnly: "EntropyOnly"
            case .httpOnly: "HttpOnly"
            case .tcpOnly: "TcpOnly"
            case .cmdOnly: "CmdOnly"
            case .timeOnly: "TimeOnly"
            }
        }

        var state: ItfValue {
            return .record(["state": .record([
                "clock": .number(String(held.clock.now)), "live": .text(Self.name(of: held.live)),
                "staged": .text(held.staged?.url ?? "-"), "stages": .list(stages.map(ItfValue.text)),
                "uses": .list(uses),
                "delivered": .list(delivered.map(ItfValue.int)), "advancing": .bool(advancing),
                "initialCount": .int(initialCount),
                "effects": .list(held.issued.map { effect in
                    .record([
                        "id": .int(Int(effect.id)), "kind": .text(effect.kindName),
                        "issuedAt": .number(String(effect.issuedAt)), "ms": .int(Int(effect.ms)),
                        "state": .text(effect.stateName), "answers": .int(answers[effect.number, default: 0]),
                    ])
                }),
            ])])
        }

        func perform(_ step: ItfTrace.State) throws {
            var picks = step.picks
            func int<T: FixedWidthInteger>(_ key: String, as: T.Type = T.self) throws -> T {
                guard let value = picks.removeValue(forKey: key)?.int, let converted = T(exactly: value) else {
                    throw ItfProblem("Missing or invalid \(key) in \(step.action)")
                }
                return converted
            }

            begin()
            switch step.action {
            case "init", "start":
                let mode = picks.removeValue(forKey: "mode")
                guard let live = LiveEffects.allCases.first(where: { mode == .text(Self.name(of: $0)) }) else {
                    throw ItfProblem("Invalid live mode")
                }
                held.live = live
            case "hold":
                let ms: UInt32 = try int("delay")
                switch picks.removeValue(forKey: "kind") {
                case .text("http"):
                    let suffix = held.issued.count % 2 == 0 ? "" : "second"
                    hold(.http(request(timeout: ms, url: "http://localhost/" + suffix)))
                case .text("timer"): hold(.timer(ms))
                case .text("interval"): hold(.interval(ms))
                default: throw ItfProblem("Invalid kind")
                }
            case "advanceTime":
                guard case .bool(let issue) = picks.removeValue(forKey: "issue") else {
                    throw ItfProblem("Invalid issue choice")
                }
                try advance(int("delta"), issue: issue, cancel: int("cancel"))
            case "cancelHeld":
                _ = try held.cancelHeld(id: int("id"))
            case "fireTimer":
                _ = try held.fireTimer(ms: int("period"), deliver: record)
            case "tickInterval":
                _ = try held.tickInterval(ms: int("interval"), deliver: record)
            case "stage":
                guard case .text(let url) = picks.removeValue(forKey: "url") else { throw ItfProblem("Invalid stage URL") }
                stage(url)
            case "runEffect":
                _ = try held.runEffect(index: int("number"), deliver: record)
            default:
                throw ItfProblem("Unknown held-effect action \(step.action)")
            }
            try check(picks.isEmpty, "Unexpected picks in \(step.action): \(picks.keys.sorted())")
        }
    }

    private static func request(timeout: UInt32, url: String = "http://localhost/") -> HttpRequest {
        var bytes: [UInt8] = []
        Wire.putStr(&bytes, "GET")
        Wire.putStr(&bytes, url)
        Wire.putU32(&bytes, 0)
        Wire.putStr(&bytes, "")
        Wire.putU32(&bytes, timeout)
        bytes += [1, 1]
        Wire.putU64(&bytes, 1 << 20)
        var reader = Reader(bytes)
        return HttpRequest(&reader, progressMS: 0)
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Run()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                let starts = ["init", "start"].contains(step.action)
                try check(starts == (index == 0), "Expected an initial action only at step 0.")
                let stopped = ReplayFailure(model: model, trace: file.path, step: index,
                                            problem: "Swift stopped during \(step.action)",
                                            expected: expected, observed: run.state, stopped: true)
                try report(.step(stopped.description))
                try run.perform(step)
                try check(run.state == step.values, "State differs after \(step.action)")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.state)
            }
        }
        return trace.states.count - 1
    }

    private static func fireImmediateTimerTest() throws {
        let run = Run()
        run.hold(.timer(0))
        try check(run.held.fireTimer(ms: 0, deliver: run.record) == nil && run.delivered == [1],
                  "An immediate one-shot timer should fire once.")
        try check(run.held.fireTimer(ms: 0, deliver: run.record) == "no timer of 0 ms is pending",
                  "An immediate one-shot timer fired twice.")
    }

    private static func zeroMsTimerDuringAdvanceTest() throws {
        let run = Run()
        run.hold(.timer(1))
        try run.advance(1, issue: true)
        let created = run.held.issued.last
        try check(run.delivered == [1] && created?.state == .pending && created?.issuedAt == 1,
                  "A newly issued timer must use the updated clock and wait.")
        try run.advance(0)
        try check(run.delivered == [2], "The waiting timer must fire on the next advance.")
    }

    private static func cancelLaterDueTimerTest() throws {
        let run = Run()
        run.hold(.timer(1))
        run.hold(.timer(1))
        try run.advance(1, cancel: 2)
        try check(run.delivered == [1] && run.held.issued.last?.state == .cancelled,
                  "A cancellation during one delivery must prevent a later one.")
    }

    private static func timeoutAndTimerSameInstantTest() throws {
        for kinds: [HeldEffect.Kind] in [[.http(request(timeout: 2)), .timer(2)], [.timer(2), .http(request(timeout: 2))]] {
            let run = Run()
            for kind in kinds { run.hold(kind) }
            try run.advance(1)
            try check(run.delivered.isEmpty, "No due effect should fire early.")
            try run.advance(1)
            try check(run.delivered == [1, 2], "The HTTP timeout and timer must fire in issue order.")
        }
    }

    private static func liveHttpReservesNumberTest() throws {
        for denied in [false, true] {
            let run = Run()
            run.held.live = .httpOnly
            let http = request(timeout: 2)
            if denied {
                run.held.deny(id: 1, request: http)
            } else {
                try check(run.held.hold(id: 1, .http(http)) == nil, "A live request was held.")
            }
            run.hold(.timer(2))
            try check(run.held.issued.map(\.stateName) == [denied ? "denied" : "live", "pending"],
                      "The first request must take the same number under either grant.")
            try check(!run.held.cancelHeld(id: 1), "Cancelling a live request must reach the live handler.")
            try run.advance(2)
            try check(run.delivered == [2], "Only the timer should answer, always as effect 2.")
        }
    }

    private static func stagedMismatchRejectedTest() throws {
        let run = Run()
        let first = "http://localhost/", second = first + "second"
        run.hold(.http(request(timeout: 2)))
        run.hold(.http(request(timeout: 2, url: second)))
        let held = run.held
        try check(held.runEffect(index: 1, deliver: run.record) ==
                  "effect #1 is an HTTP request, and no stub-http or fail-http has staged its answer",
                  "An HTTP request ran without a staged reply.")
        try check(run.stage(second) == nil, "The first staged reply was rejected.")
        try check(run.stage("") == "an answer is already staged, and no run-effect has used it",
                  "A second stage replaced the first.")
        try check(held.runEffect(index: 1, deliver: run.record) ==
                  "the staged answer is for \(second), and effect #1 requests \(first)",
                  "A URL mismatch was accepted.")
        try check(held.staged?.url == second && run.delivered.isEmpty, "A mismatch consumed the reply.")
        try check(held.runEffect(index: 2, deliver: run.record) == nil, "The matching request failed.")
        guard case .http(.response(status: 200, headers: [:], let body), let asked) = run.replies.first?.content, body == Data([1]), asked.url == second else {
            throw CheckFailure(message: "The staged answer or its request changed.", file: #filePath, line: #line)
        }
        try check(held.runEffect(index: 1, deliver: run.record) != nil && held.staged == nil, "A reply was reused.")
        try check(held.stage(url: "", .failure(.timeout)) == nil && held.runEffect(index: 1, deliver: run.record) == nil,
                  "A failure cannot answer a matching request.")
        guard run.delivered == [2, 1], case .http(.failure(.timeout), _) = run.replies.last?.content else {
            throw CheckFailure(message: "The failure did not answer exactly once.", file: #filePath, line: #line)
        }
    }

    private static func envelopesAndRefusals() throws {
        let run = Run()
        let held = run.held
        run.hold(.interval(10))
        run.hold(.timer(10))
        try check(held.runEffect(index: 3, spelling: "0003", deliver: run.record) ==
                  "there is no effect #0003 yet: the app has issued 2", "The original index spelling was lost.")
        for number in [Int.min, -1, 0, 3, Int.max] {
            try check(held.runEffect(index: number, deliver: run.record) ==
                      "there is no effect #\(number) yet: the app has issued 2", "An invalid index was accepted.")
        }
        try check(held.advanceTime(by: -1, deliver: run.record) ==
                  "advance-time needs a non-negative number of milliseconds" && held.clock.now == 0,
                  "A negative advance changed the clock.")
        try check(held.runEffect(index: 1, deliver: run.record) == "effect #1 is an interval; tick it with (tick-interval 10)",
                  "An interval was consumed by run-effect.")
        try check(held.tickInterval(ms: 0, deliver: run.record) != nil &&
                  held.fireTimer(ms: 99, deliver: run.record) != nil && run.replies.isEmpty, "Missing effects delivered.")
        try run.advance(9)
        try check(held.tickInterval(ms: 10, deliver: run.record) == nil &&
                  held.fireTimer(ms: 10, deliver: run.record) == nil, "A live tick failed.")
        let body: [UInt8] = [5, 0, 0, 0, 0, 0, 8, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0]
        let interval: [UInt8] = [32, 0], timer: [UInt8] = [32, 1]
        let frames: [[UInt8]] = [interval + body, timer + body]
        try check(run.replies.map { if case .frame(let bytes, _) = $0.content { bytes } else { [] } } == frames &&
                  run.replies.map { reply -> AnswerEnd? in if case .frame(_, let end) = reply.content { end } else { nil } } == [.update, .last(.ok)] &&
                  run.replies.map(\.id) == [1, 2] && run.replies.allSatisfy(\.timer), "Incorrect timer frame.")
        held.cancelAll()
        try check(held.issued.map(\.stateName) == ["cancelled", "answered"], "Teardown changed a completed effect.")
    }

    private static func clockOverflow() throws {
        let run = Run()
        run.held.clock.now = .max - 1
        run.hold(.timer(1))
        run.hold(.http(request(timeout: 2)))
        let problem = run.held.advanceTime(by: 2, deliver: run.record)
        try check(problem == "advance-time would overflow the virtual clock" && run.held.clock.now == .max - 1 && run.delivered.isEmpty,
                  "A clock overflow must fail without changing the clock or delivering effects.")
        try run.advance(1)
        try check(run.held.clock.now == .max && run.delivered == [1], "Only deadlines within range are due.")
        try run.advance(0)
        try check(run.delivered.isEmpty, "The timeout beyond the clock range must stay pending.")
    }
}
