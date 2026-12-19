// Spec mode's effects: HTTP requests, timers and intervals the app issues
// are held by default. Spec steps answer them and move the virtual clock
// that determines when timers and HTTP timeouts are due. Worker jobs and file
// operations stay real: `await-work` waits for them.
//
// Everything here is main-thread state, and an answer enters the engine
// through `Host.answer` from a step, never from inside a turn.

/// One effect the app issued in this window, in issue order.
@MainActor
final class HeldEffect {
    enum Kind { case http(HttpRequest), timer(UInt32), interval(UInt32) }
    enum State { case pending, answered, cancelled, denied, live }
    let number: Int
    let id: UInt32
    let kind: Kind
    /// The virtual time it was issued at, for timers and HTTP timeouts.
    let issuedAt: Int64
    var state = State.pending

    init(number: Int, id: UInt32, kind: Kind, issuedAt: Int64) {
        self.number = number
        self.id = id
        self.kind = kind
        self.issuedAt = issuedAt
    }

    var kindName: String {
        switch kind {
        case .http: return "http"
        case .timer: return "timer"
        case .interval: return "interval"
        }
    }

    var stateName: String {
        switch state {
        case .pending: return "pending"
        case .answered: return "answered"
        case .cancelled: return "cancelled"
        case .denied: return "denied"
        case .live: return "live"
        }
    }

    var ms: UInt32 {
        switch kind {
        case .http(let request): return request.timeoutMs
        case .timer(let ms), .interval(let ms): return ms
        }
    }
}

enum LiveEffects {
    case none, all, httpOnly, timeOnly

    func includes(_ kind: HeldEffect.Kind) -> Bool {
        switch (self, kind) {
        case (.all, _), (.httpOnly, .http), (.timeOnly, .timer), (.timeOnly, .interval):
            return true
        default:
            return false
        }
    }
}

/// The held effects of one window, and the answer staged for the next
/// HTTP request `run-effect` answers.
@MainActor
final class HeldEffects {
    var live: LiveEffects = .none
    private(set) var issued: [HeldEffect] = []
    var staged: (url: String, payload: [UInt8])?

    func hold(id: UInt32, _ kind: HeldEffect.Kind, at now: Int64) -> HeldEffect? {
        // Every HTTP request takes an ordinal, whether it is denied,
        // held or sent live. Grant changes must leave later numbers alone.
        // A timer or interval sent live never needs a grant or an ordinal.
        let runsLive = live.includes(kind)
        if runsLive {
            guard case .http = kind else { return nil }
        }
        let effect = HeldEffect(number: issued.count + 1, id: id, kind: kind, issuedAt: now)
        if runsLive { effect.state = .live }
        issued.append(effect)
        return runsLive ? nil : effect
    }

    /// Denial takes a number even though the request cannot run. There
    /// is no staged reply to consume and a subsequent cancel leaves it denied.
    func deny(id: UInt32, request: HttpRequest, at now: Int64) {
        let effect = HeldEffect(number: issued.count + 1, id: id, kind: .http(request), issuedAt: now)
        effect.state = .denied
        issued.append(effect)
    }

    func cancelHeld(id: UInt32) -> Bool {
        guard let effect = issued.first(where: { $0.id == id && $0.state == .pending }) else { return false }
        effect.state = .cancelled
        return true
    }

    func advanceTime(_ ms: Int64, steps: SpecSteps, deliver: (HeldEffect, Int64) -> Void) -> Bool {
        let (now, overflow) = steps.clock.addingReportingOverflow(ms)
        guard ms >= 0, !overflow else { return false }
        steps.clock = now
        let due = issued.filter { effect in
            guard effect.state == .pending else { return false }
            switch effect.kind {
            case .timer: break
            case .http(let request) where request.timeoutMs > 0: break
            default: return false
            }
            let (deadline, overflow) = effect.issuedAt.addingReportingOverflow(Int64(effect.ms))
            return !overflow && deadline <= now
        }
        for effect in due where effect.state == .pending {
            effect.state = .answered
            deliver(effect, now)
        }
        return true
    }

    func fireTimer(_ ms: UInt32, deliver: (HeldEffect) -> Void) -> Bool {
        guard let effect = issued.first(where: {
            if case .timer(ms) = $0.kind { return $0.state == .pending }
            return false
        }) else { return false }
        effect.state = .answered
        deliver(effect)
        return true
    }

    func tickInterval(_ ms: UInt32, deliver: (HeldEffect) -> Void) -> Bool {
        let intervals = issued.filter {
            if case .interval(ms) = $0.kind { return $0.state == .pending }
            return false
        }
        for effect in intervals where effect.state == .pending { deliver(effect) }
        return !intervals.isEmpty
    }

    func runEffect(_ number: Int, deliver: (HeldEffect, [UInt8]?) -> Void) -> String? {
        let effect = issued[number - 1]
        guard effect.state == .pending else {
            return "effect #\(number), a \(effect.kindName), is \(effect.stateName), not pending"
        }
        let payload: [UInt8]?
        switch effect.kind {
        case .http(let request):
            guard let staged else { return "effect #\(number) is an HTTP request, and no stub-http or fail-http has staged its answer" }
            if !staged.url.isEmpty && staged.url != request.url {
                return "the staged answer is for \(staged.url), and effect #\(number) requests \(request.url)"
            }
            self.staged = nil
            payload = staged.payload
        case .timer:
            payload = nil
        case .interval(let ms):
            return "effect #\(number) is an interval; tick it with (tick-interval \(ms))"
        }
        effect.state = .answered
        deliver(effect, payload)
        return nil
    }
}

extension Host {
    /// Whether spec mode held the effect instead of letting its handler run it.
    func hold(id: UInt32, kind: UInt16, _ what: HeldEffect.Kind) -> Bool {
        guard let held, let steps = specSteps, serviceTable[kind]?.holds(kind) == true,
              let effect = held.hold(id: id, what, at: steps.clock) else { return false }
        trace("HELD \(id) as effect #\(effect.number)")
        return true
    }

    func cancelHeld(id: UInt32) -> Bool { held?.cancelHeld(id: id) ?? false }

    /// A timer's or interval's tick at the virtual time.
    func tick(_ id: UInt32, at now: Int64, last: Bool) {
        answer(id, timerPayload(at: now), last: last, timer: true)
    }

    /// The effect steps, or nil for a verb that is not one.
    func performEffect(_ line: SpecSteps.Line) -> Performed? {
        guard let held, let steps = specSteps else { return nil }
        let f = line.fields
        switch line.verb {
        case "advance-time":
            guard f.count == 1, let ms = Int64(f[0]), ms >= 0 else {
                return .failed("advance-time needs a non-negative 64-bit integer", nil)
            }
            let advanced = held.advanceTime(ms, steps: steps) { effect, now in
                switch effect.kind {
                case .http: answer(effect.id, [7], last: true)
                case .timer: tick(effect.id, at: now, last: true)
                case .interval: fatal("advance-time selected an interval")
                }
            }
            if !advanced { return .failed("advance-time would overflow the virtual clock", nil) }
        case "run-effect":
            guard let k = Int(f.first ?? ""), k >= 1, k <= held.issued.count else { return .failed("there is no effect #\(f.first ?? "") yet: the app has issued \(held.issued.count)", nil) }
            if let problem = held.runEffect(k, deliver: { effect, payload in
                if let payload { answer(effect.id, payload, last: true) }
                else { tick(effect.id, at: steps.clock, last: true) }
            }) {
                return .failed(problem, nil)
            }
        case "await-work":
            return .awaitWork
        case "metrics":
            // The work record's bytes, which the tool decodes (Spec.roc).
            let digits = Array("0123456789abcdef".utf8)
            var hex: [UInt8] = []
            for b in engine.workRecord {
                hex.append(digits[Int(b >> 4)])
                hex.append(digits[Int(b & 15)])
            }
            emit("@\(line.k) obs")
            emit("|work \(String(decoding: hex, as: UTF8.self))")
            // The page heap's counts so far (Runtime.swift).
            emit("|heap allocations \(pageHeap.allocations)")
            emit("|heap reallocations \(pageHeap.reallocations)")
            emit("|heap deallocations \(pageHeap.deallocations)")
            emit("|heap allocated_bytes \(pageHeap.bytes)")
        case "effects":
            emit("@\(line.k) obs")
            for effect in held.issued {
                emit("|effect \(effect.number) \(effect.kindName) \(effect.stateName) \(effect.ms)")
                if case .http(let request) = effect.kind {
                    emit("|request \(effect.number) method \(SpecSteps.escape(request.method))")
                    emit("|request \(effect.number) url \(SpecSteps.escape(request.url))")
                    emit("|request \(effect.number) body \(SpecSteps.escape(request.body))")
                    emit("|request \(effect.number) timeout \(request.timeoutMs)")
                }
            }
            emit("|work \(serviceTable[8]?.jobsInFlight ?? 0)")
            emit("|files \(files.jobs.count)")
        default:
            return nil
        }
        return .next
    }
}
