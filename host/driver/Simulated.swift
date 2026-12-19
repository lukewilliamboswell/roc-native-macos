// Spec mode's effects: HTTP requests, timers and intervals the app issues
// are held instead of performed, and answered only by the spec's steps
// (`stub-http`, `fail-http`, `run-effect`, `tick-interval`, `fire-timer`),
// on a virtual clock that only `advance-time` moves. Worker jobs and file
// operations stay real: `await-work` waits for them.
//
// Everything here is main-thread state, and an answer enters the engine
// through `Host.answer` from a step, never from inside a turn.

import AppKit

/// One effect the app issued in this window, in issue order.
@MainActor
final class HeldEffect {
    enum Kind { case http(HttpRequest), timer(UInt32), interval(UInt32) }
    enum State { case pending, answered, cancelled }
    let number: Int
    let id: UInt32
    let kind: Kind
    /// The virtual time it was issued at, for an HTTP request's timeout.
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
        }
    }

    var ms: UInt32 {
        switch kind {
        case .http(let request): return request.timeoutMs
        case .timer(let ms), .interval(let ms): return ms
        }
    }
}

/// The held effects of one window, and the answer staged for the next
/// HTTP request `run-effect` answers.
@MainActor
final class HeldEffects {
    var issued: [HeldEffect] = []
    var staged: (url: String, payload: [UInt8])?
}

extension Host {
    /// In spec mode, hold an HTTP request, timer or interval instead of
    /// performing it; whether it was held.
    func hold(id: UInt32, kind: UInt16, _ what: HeldEffect.Kind) -> Bool {
        guard let held, let steps = specSteps, serviceTable[kind]?.holds(kind) == true else { return false }
        held.issued.append(HeldEffect(number: held.issued.count + 1, id: id, kind: what, issuedAt: steps.clock))
        trace("HELD \(id) as effect #\(held.issued.count)")
        return true
    }

    /// CANCEL of a held effect; whether it was one.
    func cancelHeld(id: UInt32) -> Bool {
        guard let effect = held?.issued.first(where: { $0.id == id && $0.state == .pending }) else { return false }
        effect.state = .cancelled
        return true
    }

    /// A timer's or interval's tick at the virtual time.
    func tick(_ id: UInt32, at now: Int64, last: Bool) {
        answer(id, timerPayload(at: now), last: last, timer: true)
    }

    /// The effect steps, or nil for a verb that is not one.
    func performEffect(_ line: SpecSteps.Line) -> Performed? {
        guard let held, let steps = specSteps else { return nil }
        let f = line.fields
        switch line.verb {
        case "run-effect":
            guard let k = Int(f.first ?? ""), k >= 1, k <= held.issued.count else { return .failed("there is no effect #\(f.first ?? "") yet: the app has issued \(held.issued.count)", nil) }
            let effect = held.issued[k - 1]
            guard effect.state == .pending else { return .failed("effect #\(k), a \(effect.kindName), is \(effect.stateName), not pending", nil) }
            switch effect.kind {
            case .http(let request):
                guard let staged = held.staged else { return .failed("effect #\(k) is an HTTP request, and no stub-http or fail-http has staged its answer", nil) }
                if !staged.url.isEmpty && staged.url != request.url { return .failed("the staged answer is for \(staged.url), and effect #\(k) requests \(request.url)", nil) }
                held.staged = nil
                effect.state = .answered
                answer(effect.id, staged.payload, last: true)
            case .timer:
                effect.state = .answered
                tick(effect.id, at: steps.clock, last: true)
            case .interval(let ms):
                return .failed("effect #\(k) is an interval; tick it with (tick-interval \(ms))", nil)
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
            emit("|work \(work.jobs.count)")
            emit("|files \(files.jobs.count)")
        default:
            return nil
        }
        return .next
    }

    /// Whether no worker job or file operation is in flight.
    /// (A cancelled job that runs to its end still holds its worker.)
    var workDone: Bool { work.jobs.isEmpty && work.queue.isEmpty && !work.slots.contains { $0.job != nil } && files.jobs.isEmpty }
}
