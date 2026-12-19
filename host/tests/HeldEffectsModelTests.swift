import Foundation

@MainActor
enum HeldEffectsModelTests {
    static let model = "held_effects"
    static let cases = [
        Case("HeldEffectsModelTests.zeroMsTimerDuringAdvanceTest") { try zeroMsTimerDuringAdvanceTest() },
        Case("HeldEffectsModelTests.cancelLaterDueTimerTest") { try cancelLaterDueTimerTest() },
        Case("HeldEffectsModelTests.timeoutAndTimerSameInstantTest") { try timeoutAndTimerSameInstantTest() },
        Case("HeldEffectsModelTests.liveHttpReservesNumberTest") { try liveHttpReservesNumberTest() },
        Case("HeldEffectsModelTests.clockOverflow") { try clockOverflow() },
    ]

    @MainActor
    private final class Run {
        let held = HeldEffects()
        let steps = SpecSteps("roc-spec 1")
        var delivered: [Int] = []
        var answers: [Int: Int] = [:]
        var advancing = false
        var initialCount = 0

        func hold(_ kind: HeldEffect.Kind) {
            _ = held.hold(id: UInt32(held.issued.count + 1), kind, at: steps.clock)
        }

        func record(_ effect: HeldEffect) {
            delivered.append(effect.number)
            answers[effect.number, default: 0] += 1
        }

        func begin(advancing: Bool = false) {
            self.advancing = advancing
            initialCount = held.issued.count
            delivered = []
        }

        func advance(_ ms: Int64, issue: Bool = false, cancel: UInt32 = 0) throws {
            begin(advancing: true)
            let advanced = held.advanceTime(ms, steps: steps) { effect, _ in
                record(effect)
                if delivered.count == 1 {
                    if issue { hold(.timer(0)) }
                    if cancel > 0 { _ = held.cancelHeld(id: cancel) }
                }
            }
            try check(advanced, "Expected the virtual clock to advance.")
        }

        var state: ItfValue {
            let live: String
            switch held.live {
            case .none: live = "None"
            case .all: live = "All"
            case .httpOnly: live = "HttpOnly"
            case .timeOnly: live = "TimeOnly"
            }
            return .record(["state": .record([
                "clock": .number(String(steps.clock)), "live": .text(live),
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
                switch picks.removeValue(forKey: "mode") {
                case .text("None"): held.live = .none
                case .text("All"): held.live = .all
                case .text("HttpOnly"): held.live = .httpOnly
                case .text("TimeOnly"): held.live = .timeOnly
                default: throw ItfProblem("Invalid live mode")
                }
            case "hold":
                let ms: UInt32 = try int("delay")
                switch picks.removeValue(forKey: "kind") {
                case .text("http"): hold(.http(request(timeout: ms)))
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
                _ = try held.fireTimer(int("period"), deliver: record)
            case "tickInterval":
                _ = try held.tickInterval(int("interval"), deliver: record)
            case "runEffect":
                let number: Int = try int("number")
                let effect = held.issued[number - 1]
                if case .http = effect.kind, effect.state == .pending { held.staged = ("", [7]) }
                _ = held.runEffect(number) { effect, _ in record(effect) }
            default:
                throw ItfProblem("Unknown held-effect action \(step.action)")
            }
            try check(picks.isEmpty, "Unexpected picks in \(step.action): \(picks.keys.sorted())")
        }
    }

    private static func request(timeout: UInt32) -> HttpRequest {
        var bytes: [UInt8] = []
        Wire.putStr(&bytes, "GET")
        Wire.putStr(&bytes, "http://localhost/")
        Wire.putU32(&bytes, 0)
        Wire.putStr(&bytes, "")
        Wire.putU32(&bytes, timeout)
        bytes += [1, 1]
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
                run.held.deny(id: 1, request: http, at: 0)
            } else {
                try check(run.held.hold(id: 1, .http(http), at: 0) == nil, "A live request was held.")
            }
            run.hold(.timer(2))
            try check(run.held.issued.map(\.stateName) == [denied ? "denied" : "live", "pending"],
                      "The first request must take the same number under either grant.")
            try check(!run.held.cancelHeld(id: 1), "Cancelling a live request must reach the live handler.")
            try run.advance(2)
            try check(run.delivered == [2], "Only the timer should answer, always as effect 2.")
        }
    }

    private static func clockOverflow() throws {
        let run = Run()
        run.steps.clock = .max - 1
        run.hold(.timer(1))
        run.hold(.http(request(timeout: 2)))
        let advanced = run.held.advanceTime(2, steps: run.steps) { effect, _ in run.record(effect) }
        try check(!advanced && run.steps.clock == .max - 1 && run.delivered.isEmpty,
                  "A clock overflow must fail without changing the clock or delivering effects.")
        try run.advance(1)
        try check(run.steps.clock == .max && run.delivered == [1], "Only deadlines within range are due.")
        try run.advance(0)
        try check(run.delivered.isEmpty, "The timeout beyond the clock range must stay pending.")
    }
}
