// Platform services and request ownership, on the main actor.

import AppKit
import HostCore
import HostObserve

/// A kind of request, with what its answer waits for.
package enum ServiceKind: Equatable, Sendable {
    /// Work, a time or an event.
    case byItself(UInt16)
    /// A person, who can take as long as they like.
    case byPerson(UInt16)

    var number: UInt16 {
        switch self {
        case .byItself(let number), .byPerson(let number): number
        }
    }
}

@MainActor
package protocol ServiceHandler: RequestOwner {
    /// The request kinds this handler serves.
    var kinds: [ServiceKind] { get }
    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader)
    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?)
    /// Whether the kind is a subscription that can answer more than once.
    func allowsUpdates(_ kind: UInt16) -> Bool
    /// Whether it is one that can go on for good. The engine gives those slots of
    /// their own.
    func isSubscription(_ kind: UInt16) -> Bool
    /// What holds a quit while a request with this body waits for a slot, if it
    /// saves something.
    func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim?
    /// The place among the copies of one with this kind, from the turn that asks for it.
    func copyAsk(_ kind: UInt16) -> Clipboard.Ask?
    /// The app is about to end: start nothing that still waits.
    func stopStarting()
    /// Quit or reload: stop everything in flight.
    func teardown()
    /// The worker pool hears that every command of a batch has run.
    func batchApplied()
    /// The optional worker pool receives releases after applying a batch.
    func releaseStates(_ tokens: [UInt64])
    var jobsInFlight: Int { get }
    /// What the jobs do, for a message, after a look at where each one is.
    func updatedJobSummary() -> String
    /// Add and clear the work counted since the last call that no update caused.
    func takeWork(into work: inout WorkCounters)
    /// Whether nothing goes on but by the clock.
    func isAtRest() -> Bool
    /// How many jobs compute, once nothing else changes until the clock moves. Nil before.
    func computing() -> Int?
    /// From now on note whether one of those that compute answers.
    func watchComputing()
    var watchedEnded: Bool { get }
    /// What the page waits for, if all of it are jobs that rest. Nil otherwise.
    var restingWork: RestingWork? { get }
    /// Whether a job gives way to others after its slice in this program.
    var givesWay: Bool { get }
    /// The clock of the waits and timeouts of jobs, in nanoseconds.
    func clock() -> UInt64
    /// From now on the clock of the waits and timeouts of jobs moves only by
    /// `moveClock`, which answers false when that is too far.
    func holdClock()
    func moveClock(by milliseconds: UInt64) -> Bool
    /// End what is past its deadline.
    func endOverdue()
    /// The open requests of this service whose answers a spec holds, in any order.
    /// Nil when it holds none here.
    func heldRequests() -> [HeldRequest]?
    /// Give the page the answer of one that is ready, and keep the others held.
    func giveHeld(_ request: ServiceRequest, host: Host) async -> HeldRequest.End
    /// Whether a spec holds this kind for its steps to answer.
    func holds(_ kind: UInt16) -> Bool
    /// Answer an HTTP request that a spec held.
    func answerHeld(_ request: ServiceRequest, _ asked: HttpRequest, with staged: StagedHttp)
    /// Handle a service's spec setup line or step. Return nil for another
    /// handler's verb. Setup accepts .next or .failed.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed?
}

/// Jobs that hold up nothing, because each is a stream's with nothing for the page
/// now, or jobs that only the held clock can bring to an end.
package enum RestingWork { case streams, waitsForClock }

/// A request that waits for a spec to give its answer.
package struct HeldRequest {
    package enum State { case ready, underWay, waitsForClock }
    /// Nothing waits for one that is gone: it was cancelled or its time ran out.
    package enum End { case given, gone, late }

    let request: ServiceRequest
    /// What a message calls it.
    let name: String
    let state: State

    package init(request: ServiceRequest, name: String, state: State) {
        (self.request, self.name, self.state) = (request, name, state)
    }
}

extension ServiceHandler {
    package func heldRequests() -> [HeldRequest]? { nil }
    package func giveHeld(_ request: ServiceRequest, host: Host) async -> HeldRequest.End { .gone }
    package func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        fatal("effect kind \(Int(kind)) is not supported by this host")
    }
    package func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        fatal("service command kind \(Int(kind)) is not supported by this host")
    }
    package func allowsUpdates(_ kind: UInt16) -> Bool { false }
    package func isSubscription(_ kind: UInt16) -> Bool { allowsUpdates(kind) }
    package func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? { nil }
    package func copyAsk(_ kind: UInt16) -> Clipboard.Ask? { nil }

    package func cancel(_ id: UInt64) -> Bool { false }
    package func stopStarting() {}
    package func teardown() {}
    package func batchApplied() {}
    package func releaseStates(_ tokens: [UInt64]) {}
    package var jobsInFlight: Int { 0 }
    package func updatedJobSummary() -> String { "" }
    package func takeWork(into work: inout WorkCounters) {}
    package func isAtRest() -> Bool { true }
    package func computing() -> Int? { 0 }
    package func watchComputing() {}
    package var watchedEnded: Bool { false }
    package var restingWork: RestingWork? { nil }
    package var givesWay: Bool { false }
    package func clock() -> UInt64 { HostClock.now() }
    package func holdClock() {}
    package func moveClock(by milliseconds: UInt64) -> Bool { true }
    package func endOverdue() {}
    package func holds(_ kind: UInt16) -> Bool { false }
    package func answerHeld(_ request: ServiceRequest, _ asked: HttpRequest, with staged: StagedHttp) {}
    package func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? { nil }
}

/// Dependencies available to a handler without an engine or page reference.
@MainActor
package struct ServiceContext {
    package let requests: Requests
    package let pageHandles: HandleTable
    package var grants: GrantTable = .empty
    var probes: Probes = .empty
    package var post: (@escaping @MainActor @Sendable () -> Void) -> Void = { _ in }
    /// As `post`, for work that only answers requests or starts jobs. Answers
    /// around it can share a turn with it.
    package var postAnswer: (@escaping @MainActor @Sendable () -> Void) -> Void = { _ in }
    var deliver: (ServiceRequest, UInt16, [UInt8], [UnsafeMutableRawPointer], AnswerEnd, Bool) -> Void = { _, _, _, _, _, _ in }
    /// Give an update of a subscription a turn of its own.
    var deliverAlone: (ServiceRequest, UInt16, [UInt8], [UnsafeMutableRawPointer]) -> Void = { _, _, _, _ in }
    /// Give answers from a timer of the run loop. They share a turn, which ends
    /// with the body.
    package var fromTimer: (() -> Void) -> Void = { $0() }
    /// Give answers that share a turn, also in a spec, where the others have one each.
    package var together: (() -> Void) -> Void = { $0() }
    /// End the turn that answers share, which gives back the handles that they
    /// let go.
    package var closeAnswers: () -> Void = {}
    package var hold: (UInt64, HeldEffect.Kind) -> Bool = { _, _ in false }
    package var denyHTTP: (UInt64, HttpRequest, [UInt8]) -> Void = { _, _, _ in }
    package var canTurn: () -> Bool = { true }
    package var applying: () -> Bool = { false }
    package var say: (String) -> Void = { _ in }
    package var fileService: () -> FileService? = { nil }
    /// `Host.openFiles`, for files that go to no window.
    var openFiles: ([GivenFile], @escaping @Sendable () -> Void, @escaping @MainActor @Sendable (OpenedFiles) -> Void) -> FileJob? = { _, _, _ in nil }
    /// Bring the app forward, with a window that the person can see.
    var showWindow: () -> Void = {}
    /// `Host.givesQuitBack`.
    package var givesQuitBack: () -> Bool = { false }
    /// What held a quit while the request that starts now waited for a slot. The
    /// caller goes on holding it.
    package var takeQuitClaim: () -> InFlightClaim? = { nil }
    /// The only answer of a request, in the turn that made it.
    var answerNow: (_ request: ServiceRequest, _ tag: UInt16, _ body: [UInt8], _ outcome: ObserveOutcome) -> Void = { _, _, _, _ in }
    /// The place of a copy that waited for a slot.
    var takeCopyAsk: () -> Clipboard.Ask? = { nil }
    var clipboard: () -> Clipboard = { .current }
    var declarations: () -> Declarations? = { nil }
    package var specTime: () -> Int64? = { nil }

    package func answer(_ request: ServiceRequest, tag: UInt16, _ body: [UInt8],
                handles: [UnsafeMutableRawPointer] = [], _ end: AnswerEnd, timer: Bool = false) {
        deliver(request, tag, body, handles, end, timer)
    }

    package func answer(_ request: ServiceRequest, _ payload: [UInt8], _ end: AnswerEnd) {
        guard let tag = payload.first else { fatal("a service answer has no tag") }
        answer(request, tag: UInt16(tag), Array(payload.dropFirst()), end)
    }

    package func observe(_ id: UInt64) -> EffectObservation? {
        requests[id]?.observation as? EffectObservation
    }

    /// Post work for the request that owns `work`, as a wake of its own.
    package func post(for work: RequestWork?, _ body: @escaping @MainActor @Sendable () -> Void) {
        post {
            work?.count(.mainWake)
            body()
        }
    }

    /// Post an answer for the request that owns `work`, as a wake of its own. It
    /// shares a turn with the answers around it.
    package func postAnswer(for work: RequestWork?, _ body: @escaping @MainActor @Sendable () -> Void) {
        postAnswer {
            work?.count(.mainWake)
            body()
        }
    }

    /// The main thread works for `request` now, outside the turn that made it.
    package func woke(_ request: ServiceRequest) {
        guard requests.contains(request) else { return }
        requests[request.id]?.work?.count(.mainWake)
    }

    package func resolve(_ token: UInt64) -> FileEntry {
        pageHandles.requested(token)
    }

    package func trace(_ line: @autoclosure () -> String) { probes.note(line) }
}

extension HandleTable {
    fileprivate func requested(_ token: UInt64) -> FileEntry {
        guard let entry = batchFile(token) else { fatal("a request names file token \(token), which the host does not hold") }
        return entry
    }

    /// An HTTP request (1), or one that sends a file (12), with that file.
    package func httpRequest(_ kind: UInt16, progressMS: UInt32, _ handles: [UInt64], _ r: inout Reader) -> (request: HttpRequest, file: FileEntry?) {
        guard handles.count == (kind == 12 ? 1 : 0) else { fatal("an HTTP request of kind \(Int(kind)) has \(handles.count) handles") }
        let file = handles.first.map(requested)
        return (HttpRequest(&r, progressMS: progressMS, sending: file.map { ($0.name, $0.mime) }), file)
    }
}

/// Window access is weak because the window can be reused at reload.
@MainActor
final class ServiceWindow {
    private weak var fixedOwner: WindowHost?
    private weak var page: Host?
    var host: Host? { page ?? fixedOwner?.host }
    var owner: WindowHost? {
        get {
            // A question of a hidden window opens over one that the person sees.
            if let asked = page?.eventWindow, !asked.isHidden { return asked }
            return page?.activeWindow ?? fixedOwner
        }
        set { fixedOwner = newValue }
    }

    init(_ owner: WindowHost?) { fixedOwner = owner }
    init(host: Host) { page = host }
}

@MainActor
struct ServiceRegistry {
    var grants = GrantTable.empty
    private var factories: [(teardownOrder: Int, make: @MainActor (ServiceContext, ServiceWindow) -> ServiceHandler)] = []

    /// Registration supplies the dispatch and spec-step order.
    mutating func register(teardownOrder: Int = .max, _ make: @escaping @MainActor (ServiceContext, ServiceWindow) -> ServiceHandler) {
        factories.append((teardownOrder, make))
    }

    mutating func register(teardownOrder: Int = .max, _ make: @escaping @MainActor (ServiceContext) -> ServiceHandler) {
        register(teardownOrder: teardownOrder) { context, _ in make(context) }
    }

    func build(context: ServiceContext, window: ServiceWindow) -> ServiceTable {
        let handlers = factories.map { $0.make(context, window) }
        var table: [UInt16: ServiceHandler] = [:]
        for handler in handlers {
            for kind in handler.kinds.map({ $0.number }) {
                guard table[kind] == nil else { fatal("effect kind \(Int(kind)) has more than one service handler") }
                table[kind] = handler
            }
        }
        let teardown = factories.indices.sorted { factories[$0].teardownOrder < factories[$1].teardownOrder }
        return ServiceTable(handlers: handlers, byKind: table, teardownHandlers: teardown.map { handlers[$0] })
    }

    /// Every app has these services, even when no optional object is linked.
    static var core: ServiceRegistry {
        var registry = ServiceRegistry()
        registry.register(teardownOrder: 0) { context, _ in TimerService(context) }
        registry.register(teardownOrder: 2, FileService.init)
        registry.register { context, _ in PasteboardService(context) }
        registry.register { context, _ in WorkspaceService(context) }
        registry.register { context, _ in PrintService(context) }
        registry.register { context, window in QuickLookService(context, window) }
        registry.register { context, _ in StorageService(context) }
        registry.register { context, _ in MediaService(context) }
        registry.register { _, window in AppLifecycleService(window) }
        registry.register { context, _ in OpenRequestService(context) }
        return registry
    }
}

@MainActor
final class ServiceTable {
    let handlers: [ServiceHandler]
    /// The kinds whose answer waits for a person.
    let personKinds: Set<UInt16>
    private let byKind: [UInt16: ServiceHandler]
    let teardownHandlers: [ServiceHandler]

    init(handlers: [ServiceHandler], byKind: [UInt16: ServiceHandler], teardownHandlers: [ServiceHandler]) {
        self.handlers = handlers
        var personKinds: Set<UInt16> = []
        for handler in handlers {
            for case .byPerson(let number) in handler.kinds { personKinds.insert(number) }
        }
        self.personKinds = personKinds
        self.byKind = byKind
        self.teardownHandlers = teardownHandlers
    }

    var keys: Dictionary<UInt16, ServiceHandler>.Keys { byKind.keys }

    subscript(kind: UInt16) -> ServiceHandler? { byKind[kind] }

}

extension Host {
    /// Both commands and effects use a bounded service body. A handler cannot
    /// consume the next batch opcode when its own operands are malformed.
    func serviceEnvelope(_ r: inout Reader) -> (handles: [UInt64], body: Reader) {
        let count = Int(r.u32())
        guard r.remaining >= 4, count <= (r.remaining - 4) / 8 else {
            fatal("command stream truncated")
        }
        let handles = (0..<count).map { _ in r.u64() }
        return (handles, Reader(r.raw(Int(r.u32()))))
    }

    /// The engine has no slot for a posted request yet. Keep it whole.
    func waitForSlot(ticket: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard !requests.closed else { return }
        let handler = serviceTable[kind], denied: Bool
        switch ServicePolicy.check(kind: kind, grants: grants) {
        case .stop: stopForGrant(kind)
        case .deny: denied = true
        case .run where handler != nil: denied = false
        case .run, .unknown: fatal("effect kind \(Int(kind)) is not supported by this host")
        }
        guard handler?.isSubscription(kind) != true else { fatal("a subscription of kind \(Int(kind)) cannot wait for a slot") }
        validateServiceHandles(handles)
        let body = r.raw(r.remaining)
        // Only the engine can give a denied request the id that its answer needs, so it
        // waits as well. It has nothing to finish, so it holds no quit.
        let claim = denied ? nil : handler?.quitClaim(kind, handles: handles, Reader(body))
        waiting.add(ticket, .init(
            kind: kind, progressMS: progressMS, handles: handles, body: body, key: requests.nextKey(), since: HostClock.now(),
            observation: Observe.current.map { EffectObservation($0, ticket: ticket, kind: kind) },
            claim: claim, copy: denied ? nil : handler?.copyAsk(kind), window: eventWindow ?? activeWindow))
    }

    /// A slot is free for the request that waited longest.
    func sendWaiting(ticket: UInt64, id: UInt64) {
        guard !requests.closed else { return }
        let request = waiting.take(ticket), window = eventWindow
        waiting.starting = (ticket, request)
        // This turn is that of some answer, and the person asked in another window.
        if let asked = request.window, asked.host != nil { eventWindow = asked }
        defer {
            waiting.starting = nil
            eventWindow = window
        }
        var body = Reader(request.body)
        effect(id: id, kind: request.kind, progressMS: request.progressMS, handles: request.handles, &body)
        let waited = WaitingRequests.request(ticket)
        for (list, followed) in loads where followed.contains(waited) {
            loads[list] = followed.subtracting([waited]).union([ServiceRequest(id: id)])
        }
    }

    func dropWaiting(ticket: UInt64) {
        guard !requests.closed else { return }
        waiting.drop(ticket)
        // A held close or quit can go on.
        post {}
    }

    /// Whether a request that the page made is still to be answered, sent or not.
    func isOpen(_ request: ServiceRequest) -> Bool { requests.contains(request) || waiting.contains(request) }

    func effect(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard !requests.closed else { return }
        let decision = ServicePolicy.check(kind: kind, grants: grants)
        switch decision {
        case .unknown: fatal("effect kind \(Int(kind)) is not supported by this host")
        case .stop: stopForGrant(kind)
        case .run, .deny: break
        }
        validateServiceHandles(handles)
        let tick = observation, starting = tick?.startEffect()
        defer { if let starting { tick?.startedEffect(since: starting) } }
        if case .deny(let payload) = decision {
            requests.begin(id, kind: kind, handler: nil, allowsUpdates: false, key: waiting.starting?.request.key, ticket: waiting.starting?.ticket) { request in
                observe(id, kind, request)
            }
            guard kind == 1 || kind == 12 else { return answerDenied(id, payload) }
            let request = pageHandles.httpRequest(kind, progressMS: progressMS, handles, &r).request
            guard r.done else { fatal("effect kind \(Int(kind)) has trailing bytes") }
            denyHTTP(id: id, request: request, payload: payload)
            return
        }
        guard let handler = serviceTable[kind] else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        let watches = handler.allowsUpdates(kind), allowsUpdates = progressMS > 0 || watches
        requests.begin(id, kind: kind, handler: handler, allowsUpdates: allowsUpdates, watches: watches,
                       subscribes: handler.isSubscription(kind), key: waiting.starting?.request.key, ticket: waiting.starting?.ticket) { request in
            observe(id, kind, request, allowsUpdates: allowsUpdates)
        }
        held?.asked(id: id, kind: kind)
        requests[id]?.work?.count(.requestBytes, by: r.remaining)
        handler.start(id: id, kind: kind, progressMS: progressMS, handles: handles, &r)
        guard r.done else { fatal("effect kind \(Int(kind)) has trailing bytes") }
    }

    /// A request that waited goes on in the records of its wait.
    private func observe(_ id: UInt64, _ kind: UInt16, _ request: ServiceRequest, allowsUpdates: Bool = false) -> EffectObservation? {
        if let waited = waiting.starting?.request.observation { return EffectObservation(sending: waited, request: request, allowsUpdates: allowsUpdates) }
        return Observe.current.map { EffectObservation($0, id: id, kind: kind, request: request, allowsUpdates: allowsUpdates) }
    }

    private func stopForGrant(_ kind: UInt16) -> Never {
        if kind == 8 || kind == 184 || kind == 185 { fatal("a worker task needs Grants.workers in the app's grants") }
        if kind == 340 { fatal("Audio.send needs Grants.audio in the app's grants") }
        fatal("an audio subscription needs Grants.audio in the app's grants")
    }

    /// Keep the issued number in a spec, but never offer this request to a
    /// stub.
    func denyHTTP(id: UInt64, request: HttpRequest, payload: [UInt8]) {
        guard let ticket = self.request(id), let tag = payload.first else { fatal("missing HTTP denial") }
        // Each captured denial has one short trace, with its request id and
        // the ordinal in the spec. It contains no URL.
        let before = held?.issued.count ?? -1
        held?.deny(id: id, request: request)
        let denial: String?
        if tag == 253, let session = Observe.current {
            let instance = "denial-\(session.nextID())"
            denial = instance
            requests.recordEnd(ticket) { action in
                Observe.transition("service_requests", instance, action, [Int64(id)])
            }
            Observe.snapshot("service_requests", instance, [1, 1, Int64(id), Int64(before)])
            Observe.transition("service_requests", instance, "deny",
                               [Int64(id), 1, Int64(held?.issued.last?.number ?? 0)])
        } else {
            denial = nil
        }
        answerDenied(id, payload) {
            if let instance = denial {
                Observe.transition("service_requests", instance, "denialDelivered",
                                   [Int64(id), Int64(tag)])
            }
        }
    }

    /// Answer a request that no service starts, in a later task of the main thread.
    private func answerDenied(_ id: UInt64, _ payload: [UInt8], delivering: @escaping @MainActor @Sendable () -> Void = {}) {
        guard let entry = requests[id], let tag = payload.first else { fatal("a denied request has no answer") }
        let request = entry.request, work = entry.work
        postAnswer { [weak self] in
            work?.count(.mainWake)
            guard let self, self.requests.contains(request) else { return }
            delivering()
            self.answer(request, tag: UInt16(tag), Array(payload.dropFirst()), .last(.failed))
        }
    }

    func serviceCommand(kind: UInt16, handles: [UInt64], _ r: inout Reader) {
        guard !requests.closed else { return }
        switch ServicePolicy.check(kind: kind, grants: grants) {
        case .stop: stopForGrant(kind)
        case .run: break
        case .unknown, .deny: fatal("service command kind \(Int(kind)) is not supported by this host")
        }
        guard let handler = serviceTable[kind] else { fatal("service command kind \(Int(kind)) is not supported by this host") }
        validateServiceHandles(handles)
        // A command never replies to Roc. Count its acceptance in this tick.
        // The handler may report completion later, as a file save does.
        let command = Observe.current.map { EffectObservation($0, id: nil, kind: kind) }
        let tick = observation, starting = tick?.startEffect()
        defer { if let starting { tick?.startedEffect(since: starting) } }
        handler.command(kind: kind, handles: handles, &r, observation: command)
        guard r.done else { fatal("service command kind \(Int(kind)) has trailing bytes") }
        observation?.effectsCompleted += 1
    }

    private func validateServiceHandles(_ handles: [UInt64]) {
        for token in handles where pageHandles.batchResource(token) == nil && !pageHandles.hasMoved(token) {
            fatal("a service names unknown handle token \(token)")
        }
    }

    func request(_ id: UInt64) -> ServiceRequest? { requests[id]?.request }

    func cancelEffect(id: UInt64) {
        requests.cancel(id, cancelHeld: cancelHeld) { dropServiceDeliveries(for: $0) }
    }

    func teardownEffects() {
        guard !requests.closed else { return }
        requests.teardown()
        waiting.teardown()
        dropServiceDeliveries()
        held?.cancelAll()
        for handler in serviceTable.teardownHandlers { handler.teardown() }
    }

    /// Tagged byte payloads used by the existing transfer and file encoders.
    package func answer(_ id: UInt64, _ payload: [UInt8], _ end: AnswerEnd, timer: Bool = false) {
        guard let tag = payload.first else { fatal("a service answer has no tag") }
        answer(id, tag: UInt16(tag), Array(payload.dropFirst()), end, timer: timer)
    }

    package func answer(_ id: UInt64, tag: UInt16, _ body: [UInt8], _ end: AnswerEnd, timer: Bool = false) {
        guard let request = request(id) else { return }
        answer(request, tag: tag, body, end, timer: timer)
    }

    /// Queue the frame before entering Roc. A later CANCEL in the same
    /// batch can still drop it, including every handle Roc has never seen.
    func answer(_ request: ServiceRequest, tag: UInt16, _ body: [UInt8],
                handles: [UnsafeMutableRawPointer] = [], _ end: AnswerEnd, timer: Bool = false, alone: Bool = false) {
        let delivery = ServiceDelivery(request: request, end, handles: handles, timer: timer, alone: alone)
        enqueueAnswer(delivery, payload: Wire.serviceAnswer(tag: tag, body, handleCount: handles.count, last: end.isLast))
    }

    func enqueueAnswer(_ delivery: ServiceDelivery, payload: [UInt8]) {
        guard canTurn(), canDeliver(delivery) else {
            releaseUnsent(delivery.handles)
            return
        }
        requests.answered(delivery.request, delivery.end, bytes: payload.count)
        let event = QueuedEvent(node: EngineInstance.effectNode, handler: 0, payload: payload, service: delivery)
        turnQueue.enqueue(event)
        drainAnswers()
    }

    /// As `answer`, but the page hears it right after this turn, before all that waits.
    /// An answer to what such an answer asked for lets input in first.
    func answerNow(_ request: ServiceRequest, tag: UInt16, _ body: [UInt8], _ outcome: ObserveOutcome) {
        guard !turnQueue.hearsGiven else {
            return postAnswer { [weak self] in self?.answer(request, tag: tag, body, .last(outcome)) }
        }
        let delivery = ServiceDelivery(request: request, .last(outcome), handles: [], timer: false)
        guard canTurn(), canDeliver(delivery) else { return }
        let payload = Wire.serviceAnswer(tag: tag, body, handleCount: 0, last: true)
        requests.answered(request, delivery.end, bytes: payload.count)
        turnQueue.answerNext(QueuedEvent(node: EngineInstance.effectNode, handler: 0, payload: payload, service: delivery))
    }

    func canDeliver(_ delivery: ServiceDelivery) -> Bool {
        requests.permits(delivery)
    }

    func finishDelivery(_ delivery: ServiceDelivery, payload: [UInt8]) {
        requests.delivered(delivery, payload: payload)
        guard delivery.last else { return }
        observation?.effectsCompleted += 1
        requests.finish(delivery.request)
        dropServiceDeliveries(for: delivery.request)
    }

    func dropServiceDeliveries(for request: ServiceRequest? = nil) {
        for event in turnQueue.removeServiceEvents(for: request) {
            releaseUnsent(event.service!.handles)
        }
    }

    private func releaseUnsent(_ handles: [UnsafeMutableRawPointer]) {
        for handle in handles { pageHandles.releaseUnsent(handle) }
    }

    func serviceSpecStep(_ line: SpecSteps.Line) -> Performed? {
        if let feature = ServicePolicy.specFeatures[line.verb], !grants.contains(feature) {
            return .failed("\(line.verb) needs \(feature.grantName) in the app's grants", nil)
        }
        for handler in serviceTable.handlers {
            if let result = handler.specStep(line, host: self) { return result }
        }
        return nil
    }
}

extension EffectObservation: RequestObservation {
    package func requestCancelled() {
        token.requestCapture?.record(.cancelEffect)
        step(.cancelEffect, outcome: .cancelled)
    }

    package func requestTornDown() {
        token.requestCapture?.record(.teardownEffects)
        step(.teardownEffects, outcome: .cancelled)
    }

    package func requestDelivered(_ delivery: ServiceDelivery, payload: [UInt8]) {
        guard let trace = token.requestCapture else { return }
        let tag = UInt16(payload[2]) | UInt16(payload[3]) << 8
        trace.delivery(delivery, kind: token.kind, tag: tag)
    }

    package func requestFinished() { step(.send) }

    package nonisolated func requestWorked(_ part: RequestWork.Part, _ work: WorkCounters) {
        token.recordWork(part, work)
    }
}
