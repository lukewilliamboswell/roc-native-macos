// Platform services and request ownership, on the main actor.

import AppKit

@MainActor
protocol ServiceHandler: RequestOwner {
    /// The request kinds this handler serves.
    var kinds: [UInt16] { get }
    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader)
    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?)
    /// Whether the kind is a subscription that can answer more than once.
    func allowsUpdates(_ kind: UInt16) -> Bool
    /// Quit or reload: stop everything in flight.
    func teardown()
    /// The optional worker pool receives releases after applying a batch.
    func releaseStates(_ tokens: [UInt64])
    var jobsInFlight: Int { get }
    var jobSummary: String { get }
    /// Whether a spec holds this kind for its steps to answer.
    func holds(_ kind: UInt16) -> Bool
    /// Handle a service's spec setup line or step. Return nil for another
    /// handler's verb. Setup accepts .next or .failed.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed?
}

extension ServiceHandler {
    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        fatal("effect kind \(Int(kind)) is not supported by this host")
    }
    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        fatal("service command kind \(Int(kind)) is not supported by this host")
    }
    func allowsUpdates(_ kind: UInt16) -> Bool { false }

    func cancel(_ id: UInt32) -> Bool { false }
    func teardown() {}
    func releaseStates(_ tokens: [UInt64]) {}
    var jobsInFlight: Int { 0 }
    var jobSummary: String { "" }
    func holds(_ kind: UInt16) -> Bool { false }
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? { nil }
}

/// Dependencies available to a handler without an engine or page reference.
@MainActor
struct ServiceContext {
    let requests: Requests
    let pageHandles: HandleTable
    var grants: GrantTable = .empty
    var probes: Probes = .empty
    var post: (@escaping @MainActor @Sendable () -> Void) -> Void = { _ in }
    var deliver: (ServiceRequest, UInt16, [UInt8], [UnsafeMutableRawPointer], Bool, Bool) -> Void = { _, _, _, _, _, _ in }
    var hold: (UInt32, HeldEffect.Kind) -> Bool = { _, _ in false }
    var denyHTTP: (UInt32, HttpRequest, [UInt8]) -> Void = { _, _, _ in }
    var canTurn: () -> Bool = { true }
    var applying: () -> Bool = { false }
    var say: (String) -> Void = { _ in }
    var fileService: () -> FileService? = { nil }
    var declarations: () -> Declarations? = { nil }
    var specTime: () -> Int64? = { nil }

    func answer(_ request: ServiceRequest, tag: UInt16, _ body: [UInt8],
                handles: [UnsafeMutableRawPointer] = [], last: Bool, timer: Bool = false) {
        deliver(request, tag, body, handles, last, timer)
    }

    func answer(_ request: ServiceRequest, _ payload: [UInt8], last: Bool) {
        guard let tag = payload.first else { fatal("a service answer has no tag") }
        answer(request, tag: UInt16(tag), Array(payload.dropFirst()), last: last)
    }

    func observe(_ id: UInt32) -> EffectObservation? {
        requests[id]?.observation as? EffectObservation
    }

    func resolve(_ token: UInt64) -> FileEntry {
        guard let entry = pageHandles.batchFile(token) else { fatal("a request names file token \(token), which the host does not hold") }
        return entry
    }

    func trace(_ line: @autoclosure () -> String) { probes.note(line) }
}

/// Window access is weak because the window can be reused at reload.
@MainActor
final class ServiceWindow {
    weak var owner: WindowHost?

    init(_ owner: WindowHost?) { self.owner = owner }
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
            for kind in handler.kinds {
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
        registry.register { context, _ in StorageService(context) }
        registry.register { context, _ in EnvironmentService(context) }
        registry.register { _, window in WindowService(window) }
        return registry
    }
}

@MainActor
final class ServiceTable {
    let handlers: [ServiceHandler]
    private let byKind: [UInt16: ServiceHandler]
    let teardownHandlers: [ServiceHandler]

    init(handlers: [ServiceHandler], byKind: [UInt16: ServiceHandler], teardownHandlers: [ServiceHandler]) {
        self.handlers = handlers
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

    func effect(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard !requests.closed else { return }
        let decision = ServicePolicy.check(kind: kind, grants: grants)
        switch decision {
        case .unknown: fatal("effect kind \(Int(kind)) is not supported by this host")
        case .stop: stopForGrant(kind)
        case .run, .deny: break
        }
        validateServiceHandles(handles)
        observation?.effectsStarted += 1
        if case .deny(let payload) = decision {
            guard kind == 1, handles.isEmpty else { fatal("invalid denied HTTP request") }
            let request = HttpRequest(&r, progressMS: progressMS)
            guard r.done else { fatal("effect kind 1 has trailing bytes") }
            requests.begin(id, kind: kind, handler: nil, allowsUpdates: false) { ticket in
                Observe.current.map { EffectObservation($0, id: id, kind: kind, request: ticket) }
            }
            denyHTTP(id: id, request: request, payload: payload)
            return
        }
        guard let handler = serviceTable[kind] else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        let allowsUpdates = progressMS > 0 || handler.allowsUpdates(kind)
        requests.begin(id, kind: kind, handler: handler, allowsUpdates: allowsUpdates) { ticket in
            Observe.current.map { EffectObservation($0, id: id, kind: kind, request: ticket, allowsUpdates: allowsUpdates) }
        }
        handler.start(id: id, kind: kind, progressMS: progressMS, handles: handles, &r)
        guard r.done else { fatal("effect kind \(Int(kind)) has trailing bytes") }
    }

    private func stopForGrant(_ kind: UInt16) -> Never {
        if kind == 8 { fatal("a worker task needs Grants.workers in the app's grants") }
        if kind == 340 { fatal("Audio.send needs Grants.audio in the app's grants") }
        fatal("an audio subscription needs Grants.audio in the app's grants")
    }

    /// Keep the issued number in a spec, but never offer this request to a
    /// stub. Capture its sequence so a later use of the id cannot be answered.
    func denyHTTP(id: UInt32, request: HttpRequest, payload: [UInt8]) {
        guard let ticket = self.request(id), let tag = payload.first else { fatal("missing HTTP denial") }
        // Each captured denial has one short trace, including the original
        // wire id, its use, and the ordinal in the spec. It contains no URL.
        let before = held?.issued.count ?? -1
        held?.deny(id: id, request: request)
        let denial: String?
        if tag == 253, let session = Observe.current {
            let instance = "denial-\(session.nextID())"
            denial = instance
            requests.recordEnd(ticket) { action in
                Observe.transition("service_requests", instance, action, [Int64(id), Int64(ticket.sequence)])
            }
            Observe.snapshot("service_requests", instance, [1, 1, Int64(id), Int64(ticket.sequence), Int64(before)])
            Observe.transition("service_requests", instance, "deny",
                               [Int64(id), 1, Int64(ticket.sequence), Int64(held?.issued.last?.number ?? 0)])
        } else {
            denial = nil
        }
        post { [weak self] in
            guard let self, self.requests.contains(ticket) else { return }
            if let instance = denial {
                Observe.transition("service_requests", instance, "denialDelivered",
                                   [Int64(id), Int64(ticket.sequence), Int64(tag)])
            }
            self.answer(ticket, tag: UInt16(tag), Array(payload.dropFirst()), last: true)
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
        observation?.effectsStarted += 1
        handler.command(kind: kind, handles: handles, &r, observation: command)
        guard r.done else { fatal("service command kind \(Int(kind)) has trailing bytes") }
        observation?.effectsCompleted += 1
    }

    private func validateServiceHandles(_ handles: [UInt64]) {
        for token in handles where pageHandles.batchResource(token) == nil {
            fatal("a service names unknown handle token \(token)")
        }
    }

    func request(_ id: UInt32) -> ServiceRequest? { requests[id]?.request }

    func cancelEffect(id: UInt32) {
        requests.cancel(id, cancelHeld: cancelHeld) { dropServiceDeliveries(for: $0) }
    }

    func teardownEffects() {
        guard !requests.closed else { return }
        requests.teardown()
        dropServiceDeliveries()
        held?.cancelAll()
        for handler in serviceTable.teardownHandlers { handler.teardown() }
    }

    /// Tagged byte payloads used by the existing transfer and file encoders.
    func answer(_ id: UInt32, _ payload: [UInt8], last: Bool, timer: Bool = false) {
        guard let tag = payload.first else { fatal("a service answer has no tag") }
        answer(id, tag: UInt16(tag), Array(payload.dropFirst()), last: last, timer: timer)
    }

    func answer(_ id: UInt32, tag: UInt16, _ body: [UInt8], last: Bool, timer: Bool = false) {
        guard let request = request(id) else { return }
        answer(request, tag: tag, body, last: last, timer: timer)
    }

    /// Queue the frame before entering Roc. A later CANCEL in the same
    /// batch can still drop it, including every handle Roc has never seen.
    func answer(_ request: ServiceRequest, tag: UInt16, _ body: [UInt8],
                handles: [UnsafeMutableRawPointer] = [], last: Bool, timer: Bool = false) {
        let delivery = ServiceDelivery(request: request, last: last, handles: handles, timer: timer)
        enqueueAnswer(delivery, payload: Wire.serviceAnswer(tag: tag, body, handleCount: handles.count, last: last))
    }

    func enqueueAnswer(_ delivery: ServiceDelivery, payload: [UInt8]) {
        guard canTurn(), canDeliver(delivery) else {
            releaseUnsent(delivery.handles)
            return
        }
        requests.answered(delivery.request, payload: payload, last: delivery.last)
        let event = QueuedEvent(node: EngineInstance.effectNode, handler: delivery.request.id, payload: payload, service: delivery)
        turnQueue.enqueue(event)
        if !turnQueue.applying { drain() }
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

private final class EnvironmentService: ServiceHandler {
    let kinds: [UInt16] = [16, 22]
    private let context: ServiceContext

    init(_ context: ServiceContext) { self.context = context }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 16 }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("an environment request expects no handles or progress") }
        guard let request = context.requests[id]?.request, let declarations = context.declarations() else { return }
        if kind == 16 {
            let query = r.str()
            guard declarations.mediaQueries.contains(query) else { fatal("media query \(query) was not declared") }
            let matches: UInt8 = mediaMatches(query) ? 1 : 0
            context.post { [context] in
                context.answer(request, tag: 22, [matches], last: false)
            }
        } else {
            context.post { [context] in
                guard context.requests.contains(request) else { return }
                let bytes = bootBytes(declarations, now: context.specTime(), mounting: false)
                context.answer(request, tag: 31, bytes, last: true)
            }
        }
    }
}

extension EffectObservation: RequestObservation {
    func requestCancelled() {
        token.requestCapture?.record(.cancelEffect)
        step(.cancelEffect, outcome: .cancelled)
    }

    func requestTornDown() {
        token.requestCapture?.record(.teardownEffects)
        step(.teardownEffects, outcome: .cancelled)
    }

    func requestDelivered(_ delivery: ServiceDelivery, payload: [UInt8]) {
        guard let trace = token.requestCapture else { return }
        let tag = UInt16(payload[2]) | UInt16(payload[3]) << 8
        trace.delivery(delivery, kind: token.kind, tag: tag)
    }

    func requestFinished() { step(.send) }
}
