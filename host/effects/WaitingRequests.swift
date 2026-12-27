import HostCore
import HostObserve

/// The posts of the page that wait for a request slot, by the ticket that the
/// engine gave each. The engine decides when one is sent. The host keeps the
/// whole request until then, so that its bytes are encoded once.
@MainActor
package final class WaitingRequests {
    struct Waiting {
        let kind: UInt16
        let progressMS: UInt32
        let handles: [UInt64]
        let body: [UInt8]
        /// What the request is, by the turn that posted it.
        let key: UInt64
        let since: UInt64
        let observation: EffectObservation?
        /// Holds a quit from the turn of the post on, when it saves something.
        let claim: InFlightClaim?
        /// For a copy, its place among the others. Something else can be copied while
        /// it waits.
        let copy: Clipboard.Ask?
        /// Where the person was when the page posted it. A panel opens there.
        weak var window: WindowHost?
    }

    /// How long one can wait before the log says so.
    nonisolated static let patience: UInt64 = 10

    private var waiting: [UInt64: Waiting] = [:]
    private let requests: Requests
    private let say: (String) -> Void
    private let later: @Sendable (@escaping @Sendable () -> Void) -> Void
    private var looks = false
    private(set) var saves = 0
    /// The last ticket that waited.
    private(set) var latest: UInt64 = 0
    /// The one that starts now, for its service.
    var starting: (ticket: UInt64, request: Waiting)?
    /// The last ticket that the log has named.
    private var told: UInt64 = 0

    init(_ requests: Requests, say: @escaping (String) -> Void,
         later: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { MainActorHop.post(after: Double(WaitingRequests.patience)) { [body = $0] in body() } }) {
        self.requests = requests
        self.say = say
        self.later = later
    }

    var count: Int { waiting.count }
    var tickets: [UInt64] { waiting.keys.sorted() }
    /// Whether one of them holds a quit whose claim has this number or a later one.
    func hasSaves(since first: UInt64) -> Bool { saves != 0 && waiting.values.contains { $0.copy == nil && $0.claim.map { $0.id >= first } == true } }

    /// The request of a ticket, before it has an id. No id is as large.
    static func request(_ ticket: UInt64) -> ServiceRequest { ServiceRequest(id: ticket | 1 << 63) }

    func contains(_ request: ServiceRequest) -> Bool { request.id >> 63 == 1 && waiting[request.id & ~(1 << 63)] != nil }

    /// The requests that began to wait after this ticket, besides those of some kinds.
    func open(since ticket: UInt64, besides kinds: Set<UInt16> = []) -> Set<ServiceRequest> {
        guard ticket < latest else { return [] }
        return waiting.reduce(into: []) { if $1.key > ticket, !kinds.contains($1.value.kind) { $0.insert(Self.request($1.key)) } }
    }

    func add(_ ticket: UInt64, _ request: Waiting) {
        guard ticket > latest else { fatal("the engine used the ticket \(ticket) again") }
        latest = ticket
        waiting[ticket] = request
        if request.claim != nil { saves += 1 }
        lookLater()
    }

    func take(_ ticket: UInt64) -> Waiting {
        guard let request = waiting.removeValue(forKey: ticket) else { fatal("the engine names ticket \(ticket), for which no request waits") }
        if request.claim != nil { saves -= 1 }
        return request
    }

    func drop(_ ticket: UInt64) {
        let request = take(ticket)
        request.observation?.requestCancelled()
        request.claim?.end()
    }

    /// The app is certain to end, so no turn comes that could send one.
    func letQuit() {
        for request in waiting.values { request.claim?.end() }
    }

    func teardown() {
        for request in waiting.values {
            request.observation?.requestTornDown()
            request.claim?.end()
        }
        waiting.removeAll()
        saves = 0
    }

    private func lookLater() {
        guard !looks else { return }
        looks = true
        later { [weak self] in MainActorHop.post { self?.look() } }
    }

    /// Tickets rise in the order of the posts, so the smallest waits longest.
    private func look() {
        looks = false
        guard let first = waiting.min(by: { $0.key < $1.key }) else { return }
        if first.key > told, HostClock.elapsed(from: first.value.since, to: HostClock.now()) >= Self.patience * 1_000_000_000 {
            told = first.key
            say(Self.sentence(first.value.kind, behind: waiting.count - 1, inFlight: requests.slotsByKind()))
        }
        lookLater()
    }

    static func sentence(_ kind: UInt16, behind: Int, inFlight: [UInt16: Int]) -> String {
        let others = inFlight.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { "\(ServicePolicy.name(of: $0.key)) (\($0.value))" }.joined(separator: ", ")
        let more = behind == 0 ? "" : " \(behind) more wait\(behind == 1 ? "s" : "") behind it."
        return "A request that the app posted (\(ServicePolicy.name(of: kind))) has waited \(patience) seconds, because as many are in flight as the app may have: \(others).\(more)"
    }
}
