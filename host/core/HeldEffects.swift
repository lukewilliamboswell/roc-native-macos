import Foundation

/// Mount facts and held effects read the same clock across spec reloads.
package final class SpecClock {
    package var now: Int64 = 0
}

/// One effect the app issued in this window, in issue order.
@MainActor
package final class HeldEffect {
    package enum Kind {
        case http(HttpRequest), timer(UInt32), interval(UInt32)

        /// The service has already decoded the body and checked its grant.
        package var service: UInt16 {
            switch self {
            case .http(let request): return request.upload == nil ? 1 : 12
            case .timer: return 3
            case .interval: return 4
            }
        }
    }
    package enum State { case pending, answered, cancelled, denied, live }
    package let number: Int
    package let id: UInt64
    package let kind: Kind
    /// The virtual time it was issued at, for timers and HTTP timeouts.
    let issuedAt: Int64
    package fileprivate(set) var state = State.pending

    init(number: Int, id: UInt64, kind: Kind, issuedAt: Int64) {
        self.number = number
        self.id = id
        self.kind = kind
        self.issuedAt = issuedAt
    }

    package var kindName: String {
        switch kind {
        case .http(let request): return request.upload == nil ? "http" : "upload"
        case .timer: return "timer"
        case .interval: return "interval"
        }
    }

    package var stateName: String {
        switch state {
        case .pending: return "pending"
        case .answered: return "answered"
        case .cancelled: return "cancelled"
        case .denied: return "denied"
        case .live: return "live"
        }
    }

    package var ms: UInt32 {
        switch kind {
        case .http(let request): return request.timeoutMs
        case .timer(let ms), .interval(let ms): return ms
        }
    }
}

package enum LiveEffects: CaseIterable {
    case none, all, httpOnly, timeOnly, entropyOnly, tcpOnly, cmdOnly

    func includes(_ kind: HeldEffect.Kind) -> Bool {
        switch (self, kind) {
        case (.all, _), (.httpOnly, .http), (.timeOnly, .timer), (.timeOnly, .interval):
            return true
        default:
            return false
        }
    }
}

/// The answer that a spec staged for an HTTP request.
package enum StagedHttp {
    case failure(HttpFailure)
    case response(status: Int, headers: [String: String], body: Data)
}

/// The held effects of one window, and the answer staged for the next
/// HTTP request `run-effect` answers.
@MainActor
package final class HeldEffects {
    /// An answer for one request. Deliveries run synchronously:
    /// one can cancel a later member of a timer snapshot.
    package struct Delivery {
        package let id: UInt64
        let number: Int
        package let content: Content
        package let last: Bool
        package let timer: Bool

        package enum Content {
            case frame([UInt8])
            /// For the HTTP service, which answers it as it answers a transfer.
            case http(StagedHttp, HttpRequest)
        }

        fileprivate init(_ effect: HeldEffect, tag: UInt16, body: [UInt8], last: Bool, timer: Bool) {
            self.init(effect, .frame(Wire.serviceAnswer(tag: tag, body, handleCount: 0, last: last)), last: last, timer: timer)
        }

        fileprivate init(_ effect: HeldEffect, _ content: Content, last: Bool, timer: Bool) {
            id = effect.id
            number = effect.number
            self.content = content
            self.last = last
            self.timer = timer
        }
    }

    let clock: SpecClock
    package var live: LiveEffects = .none
    package private(set) var issued: [HeldEffect] = []
    private(set) var staged: (url: String, answer: StagedHttp)?

    /// The last request for a job or digests, and the last one that a step waited for.
    private var lastWork: UInt64 = 0, lastAwaited: UInt64 = 0
    /// The app asked for work before `hold-answers`, and no step waited for it. It
    /// depends on the Mac whether such a request is still open.
    package private(set) var holdCameLate = false

    package init(clock: SpecClock = SpecClock()) { self.clock = clock }

    /// 8 and 184 are the jobs, and 13 is digests (docs/wire-numbers.adoc).
    package func asked(id: UInt64, kind: UInt16) {
        if [8, 13, 184].contains(kind) { lastWork = id }
    }

    package func awaitedWork() { lastAwaited = lastWork }

    package func holdBegins() { holdCameLate = lastWork > lastAwaited }

    package func stage(url: String, _ answer: StagedHttp) -> String? {
        guard staged == nil else { return "an answer is already staged, and no run-effect has used it" }
        staged = (url, answer)
        return nil
    }

    package func hold(id: UInt64, _ kind: HeldEffect.Kind) -> HeldEffect? {
        // Every HTTP request takes an ordinal, whether it is denied,
        // held or sent live. Grant changes must leave later numbers alone.
        // A timer or interval sent live never needs a grant or an ordinal.
        let runsLive = live.includes(kind)
        if runsLive {
            guard case .http = kind else { return nil }
        }
        let effect = HeldEffect(number: issued.count + 1, id: id, kind: kind, issuedAt: clock.now)
        if runsLive { effect.state = .live }
        issued.append(effect)
        return runsLive ? nil : effect
    }

    /// Denial takes a number even though the request cannot run. There
    /// is no staged reply to consume and a subsequent cancel leaves it denied.
    package func deny(id: UInt64, request: HttpRequest) {
        let effect = HeldEffect(number: issued.count + 1, id: id, kind: .http(request), issuedAt: clock.now)
        effect.state = .denied
        issued.append(effect)
    }

    package func cancelHeld(id: UInt64) -> Bool {
        guard let effect = issued.first(where: { $0.id == id && $0.state == .pending }) else { return false }
        effect.state = .cancelled
        return true
    }

    package func cancelAll() {
        for effect in issued where effect.state == .pending { effect.state = .cancelled }
    }

    /// All operations return a diagnostic on refusal. Successful answers
    /// are delivered in issuance order, after updating that effect's state.
    package func advanceTime(by delta: Int64, deliver: (Delivery) -> Void) -> String? {
        guard delta >= 0 else { return "advance-time needs a non-negative number of milliseconds" }
        let (now, overflow) = clock.now.addingReportingOverflow(delta)
        guard !overflow else { return "advance-time would overflow the virtual clock" }
        clock.now = now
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
            if case .http = effect.kind {
                deliver(Delivery(effect, tag: 7, body: [], last: true, timer: false))
            } else {
                deliver(tick(effect, last: true))
            }
        }
        return nil
    }

    package func fireTimer(ms: UInt32, deliver: (Delivery) -> Void) -> String? {
        // Unlike an interval, a one-shot may be due immediately.
        guard let effect = issued.first(where: {
            if case .timer(ms) = $0.kind { return $0.state == .pending }
            return false
        }) else { return "no timer of \(ms) ms is pending" }
        effect.state = .answered
        deliver(tick(effect, last: true))
        return nil
    }

    package func tickInterval(ms: UInt32, deliver: (Delivery) -> Void) -> String? {
        let intervals = issued.filter {
            if case .interval(ms) = $0.kind { return $0.state == .pending }
            return false
        }
        guard ms > 0, !intervals.isEmpty else { return "no interval of \(ms) ms is live" }
        for effect in intervals where effect.state == .pending { deliver(tick(effect, last: false)) }
        return nil
    }

    private func tick(_ effect: HeldEffect, last: Bool) -> Delivery {
        var body: [UInt8] = []
        Wire.putI64(&body, clock.now)
        return Delivery(effect, tag: 5, body: body, last: last, timer: true)
    }

    package func runEffect(index number: Int, spelling: String? = nil, deliver: (Delivery) -> Void) -> String? {
        guard number >= 1, number <= issued.count else {
            return "there is no effect #\(spelling ?? String(number)) yet: the app has issued \(issued.count)"
        }
        let effect = issued[number - 1]
        guard effect.state == .pending else {
            return "effect #\(number), a \(effect.kindName), is \(effect.stateName), not pending"
        }
        let reply: Delivery
        switch effect.kind {
        case .http(let request):
            guard let staged else { return "effect #\(number) is an HTTP request, and no stub-http or fail-http has staged its answer" }
            if !staged.url.isEmpty && staged.url != request.url {
                return "the staged answer is for \(staged.url), and effect #\(number) requests \(request.url)"
            }
            self.staged = nil
            reply = Delivery(effect, .http(staged.answer, request), last: true, timer: false)
        case .timer:
            reply = tick(effect, last: true)
        case .interval(let ms):
            return "effect #\(number) is an interval; tick it with (tick-interval \(ms))"
        }
        effect.state = .answered
        deliver(reply)
        return nil
    }
}
