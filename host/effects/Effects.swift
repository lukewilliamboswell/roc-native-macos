// Platform services and request ownership, on the main actor.

import AppKit

@MainActor
protocol ServiceHandler: AnyObject {
    /// The request kinds this handler serves.
    var kinds: [UInt16] { get }
    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader)
    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?)
    /// Whether the kind is a subscription that can answer more than once.
    func allowsUpdates(_ kind: UInt16) -> Bool
    /// CANCEL: stop the work this handler started, if it is still in flight.
    func cancel(_ id: UInt32) -> Bool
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

@MainActor
struct ServiceRegistry {
    var grants = GrantTable.empty
    private var factories: [(teardownOrder: Int, make: @MainActor (Host) -> ServiceHandler)] = []

    /// Registration supplies the dispatch and spec-step order.
    mutating func register(teardownOrder: Int = .max, _ make: @escaping @MainActor (Host) -> ServiceHandler) {
        factories.append((teardownOrder, make))
    }

    func build(for host: Host) -> ServiceTable {
        let handlers = factories.map { $0.make(host) }
        var table: [UInt16: ServiceHandler] = [:]
        for handler in handlers {
            for kind in handler.kinds {
                guard table[kind] == nil else { fatal("effect kind \(Int(kind)) has more than one service handler") }
                table[kind] = handler
            }
        }
        let teardown = factories.indices.sorted { factories[$0].teardownOrder < factories[$1].teardownOrder }
        return ServiceTable(handlers: handlers, byKind: table, teardownHandlers: teardown.map { handlers[$0] }, probes: host.probes)
    }

    /// Every app has these services, even when no optional object is linked.
    static var core: ServiceRegistry {
        var registry = ServiceRegistry()
        registry.register(teardownOrder: 0, TimerHandler.init)
        registry.register(teardownOrder: 2, FileHandler.init)
        registry.register(StorageHandler.init)
        registry.register(EnvironmentHandler.init)
        return registry
    }
}

@MainActor
final class ServiceTable {
    fileprivate struct Flight {
        let request: ServiceRequest
        let handler: ServiceHandler?
        let allowsUpdates: Bool
        let observation: EffectObservation?
        var denial: String?

        func recordEnd(_ action: String) {
            if let denial {
                Observe.transition("service_requests", denial, action, [Int64(request.id), Int64(request.sequence)])
            }
        }
    }

    let handlers: [ServiceHandler]
    private let byKind: [UInt16: ServiceHandler]
    let teardownHandlers: [ServiceHandler]
    let probes: Probes
    fileprivate var flights: [UInt32: Flight] = [:]
    private var sequence: UInt64 = 0
    fileprivate var closed = false

    init(handlers: [ServiceHandler], byKind: [UInt16: ServiceHandler], teardownHandlers: [ServiceHandler], probes: Probes) {
        self.handlers = handlers
        self.byKind = byKind
        self.teardownHandlers = teardownHandlers
        self.probes = probes
    }

    var keys: Dictionary<UInt16, ServiceHandler>.Keys { byKind.keys }

    subscript(kind: UInt16) -> ServiceHandler? { byKind[kind] }

    fileprivate func begin(_ id: UInt32, kind: UInt16, handler: ServiceHandler?, allowsUpdates: Bool) {
        guard flights[id] == nil else { fatal("effect id \(id) is already in flight") }
        sequence += 1
        let observation = Observe.current.map { EffectObservation($0, id: id, kind: kind) }
        flights[id] = Flight(request: ServiceRequest(id: id, sequence: sequence), handler: handler,
                             allowsUpdates: allowsUpdates, observation: observation)
        Observe.current?.writer.gauges.effects(1)
        probes.report { $0.requestStarted(id: id, kind: kind, at: $1) }
    }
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
        guard !serviceTable.closed else { return }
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
            serviceTable.begin(id, kind: kind, handler: nil, allowsUpdates: false)
            denyHTTP(id: id, request: request, payload: payload)
            return
        }
        guard let handler = serviceTable[kind] else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        serviceTable.begin(id, kind: kind, handler: handler, allowsUpdates: progressMS > 0 || handler.allowsUpdates(kind))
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
        if tag == 253, let session = Observe.current {
            let instance = "denial-\(session.nextID())"
            serviceTable.flights[id]?.denial = instance
            Observe.snapshot("service_requests", instance, [1, 1, Int64(id), Int64(ticket.sequence), Int64(before)])
            Observe.transition("service_requests", instance, "deny",
                               [Int64(id), 1, Int64(ticket.sequence), Int64(held?.issued.last?.number ?? 0)])
        }
        post { [weak self] in
            guard let self, let flight = self.serviceTable.flights[id], flight.request == ticket else { return }
            if let instance = flight.denial {
                Observe.transition("service_requests", instance, "denialDelivered",
                                   [Int64(id), Int64(ticket.sequence), Int64(tag)])
            }
            self.answer(ticket, tag: UInt16(tag), Array(payload.dropFirst()), last: true)
        }
    }

    func serviceCommand(kind: UInt16, handles: [UInt64], _ r: inout Reader) {
        guard !serviceTable.closed else { return }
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

    func request(_ id: UInt32) -> ServiceRequest? { serviceTable.flights[id]?.request }

    func observeEffect(_ id: UInt32) -> EffectObservation? { serviceTable.flights[id]?.observation }

    func cancelEffect(id: UInt32) {
        guard let flight = serviceTable.flights.removeValue(forKey: id) else { return }
        Observe.current?.writer.gauges.effects(-1)
        flight.recordEnd("cancelEffect")
        flight.observation?.step(.cancelEffect, outcome: .cancelled)
        dropServiceDeliveries(for: flight.request)
        if !cancelHeld(id: id) { _ = flight.handler?.cancel(id) }
    }

    func teardownEffects() {
        guard !serviceTable.closed else { return }
        serviceTable.closed = true
        if Observe.current != nil {
            for flight in serviceTable.flights.values {
                flight.recordEnd("cancelEffect")
                flight.observation?.step(.teardownEffects, outcome: .cancelled)
            }
        }
        Observe.current?.writer.gauges.effects(-serviceTable.flights.count)
        serviceTable.flights.removeAll()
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
        observeEffect(delivery.request.id)?.answer(payload, last: delivery.last)
        probes.report { $0.requestAnswered(id: delivery.request.id, last: delivery.last, bytes: payload.count, at: $1) }
        let event = QueuedEvent(node: EngineInstance.effectNode, handler: delivery.request.id, payload: payload, service: delivery)
        turnQueue.enqueue(event)
        if !turnQueue.applying { drain() }
    }

    func canDeliver(_ delivery: ServiceDelivery) -> Bool {
        guard let flight = serviceTable.flights[delivery.request.id], flight.request == delivery.request else { return false }
        guard delivery.last || flight.allowsUpdates else { fatal("effect \(delivery.request.id) does not allow an update") }
        return true
    }

    func finishDelivery(_ delivery: ServiceDelivery) {
        guard delivery.last else { return }
        observation?.effectsCompleted += 1
        if let flight = serviceTable.flights.removeValue(forKey: delivery.request.id) {
            Observe.current?.writer.gauges.effects(-1)
            flight.observation?.step(.send)
            flight.recordEnd("turn")
        }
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

private final class TimerHandler: ServiceHandler {
    let kinds: [UInt16] = [3, 4]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard let host, let request = host.request(id) else { return }
        guard handles.isEmpty, progressMS == 0 else { fatal("a timer expects no handles or progress") }
        let ms = r.u32()
        let repeats = kind == 4
        guard !repeats || ms > 0 else { fatal("an interval needs a nonzero period") }
        if host.hold(id: id, repeats ? .interval(ms) : .timer(ms)) { return }
        let timer = Timer(timeInterval: Double(ms) / 1000, repeats: repeats) { [weak host] _ in
            MainActor.assumeIsolated {
                guard let host, host.request(id) == request else { return }
                if !repeats { host.timers.removeValue(forKey: id) }
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                host.tick(id, at: now, last: !repeats)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        host.timers[id] = timer
        let count = host.timers.count
        host.probes.report { $0.timerCountChanged(count) }
    }

    func cancel(_ id: UInt32) -> Bool {
        guard let timer = host?.timers.removeValue(forKey: id) else { return false }
        timer.invalidate()
        return true
    }

    func teardown() {
        guard let host else { return }
        for timer in host.timers.values { timer.invalidate() }
        host.timers.removeAll()
    }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 4 }
    func holds(_ kind: UInt16) -> Bool { kinds.contains(kind) }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k > 0, let held = host.held else { return nil }
        let ms = UInt32(line.fields.first ?? "") ?? 0
        let problem: String?
        switch line.verb {
        case "tick-interval": problem = held.tickInterval(ms: ms, deliver: host.deliverHeld)
        case "fire-timer": problem = held.fireTimer(ms: ms, deliver: host.deliverHeld)
        default: return nil
        }
        if let problem { return .failed(problem, nil) }
        return .next
    }
}

extension Host {
    /// A live timer reads the system clock, independent of the spec clock.
    func tick(_ id: UInt32, at now: Int64, last: Bool) {
        var body: [UInt8] = []
        Wire.putI64(&body, now)
        answer(id, tag: 5, body, last: last, timer: true)
    }
}

private final class StorageHandler: ServiceHandler {
    let kinds: [UInt16] = [2, 17, 102, 103, 104, 105, 106]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard kind == 2 || kind == 17 else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        guard handles.isEmpty, progressMS == 0 else { fatal("a storage read expects no handles or progress") }
        guard let host, let request = host.request(id) else { return }
        let key = r.str()
        let value = kind == 2 ? LocalStorage.get(key) : SessionStorage.values[key]
        host.post { [weak host] in
            host?.answer(request, tag: value == nil ? 4 : 3, Array((value ?? "").utf8), last: true)
        }
    }

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        guard handles.isEmpty else { fatal("service command \(Int(kind)) expects no handles") }
        switch kind {
        case 102: LocalStorage.set(r.str(), r.str())
        case 103: LocalStorage.remove(r.str())
        case 104:
            let key = r.str()
            SessionStorage.values[key] = r.str()
        case 105: SessionStorage.values.removeValue(forKey: r.str())
        case 106: host?.primaryWindow.window.title = r.str()
        default: fatal("service command kind \(Int(kind)) is not supported by this host")
        }
        observation?.step(.complete)
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k == 0, line.verb == "local-storage" || line.verb == "session-storage" else { return nil }
        guard line.fields.count == 2 else { fatal("spec input: \(line.verb) needs a key and a value") }
        let key = line.fields[0], value = line.fields[1]
        if line.verb == "local-storage" { LocalStorage.seed(key, value) }
        else { SessionStorage.values[key] = value }
        return .next
    }
}

private final class EnvironmentHandler: ServiceHandler {
    let kinds: [UInt16] = [16, 22]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 16 }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("an environment request expects no handles or progress") }
        guard let host, let request = host.request(id) else { return }
        if kind == 16 {
            let query = r.str()
            guard host.engine.bootDeclarations.mediaQueries.contains(query) else { fatal("media query \(query) was not declared") }
            let matches: UInt8 = mediaMatches(query) ? 1 : 0
            host.post { [weak host] in
                host?.answer(request, tag: 22, [matches], last: false)
            }
        } else {
            host.post { [weak host] in
                guard let host, host.request(id) == request else { return }
                let bytes = bootBytes(host.engine.bootDeclarations, now: host.specSteps?.clock.now, mounting: false)
                host.answer(request, tag: 31, bytes, last: true)
            }
        }
    }
}
