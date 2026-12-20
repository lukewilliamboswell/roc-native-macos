import Foundation

/// Mount facts and held effects read the same clock across spec reloads.
final class SpecClock {
    var now: Int64 = 0
}

/// One effect the app issued in this window, in issue order.
@MainActor
final class HeldEffect {
    enum Kind {
        case http(HttpRequest), timer(UInt32), interval(UInt32)

        /// The service has already decoded the body and checked its grant.
        var service: UInt16 {
            switch self {
            case .http: return 1
            case .timer: return 3
            case .interval: return 4
            }
        }
    }
    enum State { case pending, answered, cancelled, denied, live }
    let number: Int
    let id: UInt32
    let kind: Kind
    /// The virtual time it was issued at, for timers and HTTP timeouts.
    let issuedAt: Int64
    fileprivate(set) var state = State.pending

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
    /// An already framed service reply. Deliveries run synchronously:
    /// one can cancel a later member of a timer snapshot.
    struct Delivery {
        let id: UInt32
        let number: Int
        let payload: [UInt8]
        let last: Bool
        let timer: Bool

        fileprivate init(_ effect: HeldEffect, tag: UInt16, body: [UInt8], last: Bool, timer: Bool) {
            id = effect.id
            number = effect.number
            payload = Wire.serviceAnswer(tag: tag, body, handleCount: 0, last: last)
            self.last = last
            self.timer = timer
        }
    }

    let clock: SpecClock
    var live: LiveEffects = .none
    private(set) var issued: [HeldEffect] = []
    private(set) var staged: (url: String, payload: [UInt8])?

    init(clock: SpecClock = SpecClock()) { self.clock = clock }

    func stage(url: String, payload: [UInt8]) -> String? {
        guard staged == nil else { return "an answer is already staged, and no run-effect has used it" }
        guard !payload.isEmpty else { return "a service answer has no tag" }
        staged = (url, payload)
        return nil
    }

    func hold(id: UInt32, _ kind: HeldEffect.Kind) -> HeldEffect? {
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
    func deny(id: UInt32, request: HttpRequest) {
        let effect = HeldEffect(number: issued.count + 1, id: id, kind: .http(request), issuedAt: clock.now)
        effect.state = .denied
        issued.append(effect)
    }

    func cancelHeld(id: UInt32) -> Bool {
        guard let effect = issued.first(where: { $0.id == id && $0.state == .pending }) else { return false }
        effect.state = .cancelled
        return true
    }

    func cancelAll() {
        for effect in issued where effect.state == .pending { effect.state = .cancelled }
    }

    /// All operations return a diagnostic on refusal. Successful answers
    /// are delivered in issuance order, after updating that effect's state.
    func advanceTime(by delta: Int64, deliver: (Delivery) -> Void) -> String? {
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

    func fireTimer(ms: UInt32, deliver: (Delivery) -> Void) -> String? {
        // Unlike an interval, a one-shot may be due immediately.
        guard let effect = issued.first(where: {
            if case .timer(ms) = $0.kind { return $0.state == .pending }
            return false
        }) else { return "no timer of \(ms) ms is pending" }
        effect.state = .answered
        deliver(tick(effect, last: true))
        return nil
    }

    func tickInterval(ms: UInt32, deliver: (Delivery) -> Void) -> String? {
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

    func runEffect(index number: Int, spelling: String? = nil, deliver: (Delivery) -> Void) -> String? {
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
            reply = Delivery(effect, tag: UInt16(staged.payload[0]), body: Array(staged.payload.dropFirst()), last: true, timer: false)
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
