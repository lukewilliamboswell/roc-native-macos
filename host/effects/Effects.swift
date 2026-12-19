// Platform services and request ownership, on the main actor.

import AppKit

@MainActor
protocol ServiceHandler: AnyObject {
    /// The request kinds this handler serves.
    var kinds: [UInt16] { get }
    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader)
    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader)
    /// Whether the kind is a subscription that can answer more than once.
    func allowsUpdates(_ kind: UInt16) -> Bool
    /// CANCEL: stop the work this handler started, if it is still in flight.
    func cancel(_ id: UInt32) -> Bool
    /// Quit or reload: stop everything in flight.
    func teardown()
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
    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader) {
        fatal("service command kind \(Int(kind)) is not supported by this host")
    }
    func allowsUpdates(_ kind: UInt16) -> Bool { false }

    func cancel(_ id: UInt32) -> Bool { false }
    func teardown() {}
    func holds(_ kind: UInt16) -> Bool { false }
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? { nil }
}

@MainActor
struct ServiceRegistry {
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
        return ServiceTable(handlers: handlers, byKind: table, teardownHandlers: teardown.map { handlers[$0] })
    }

    /// The standalone host registers all its services at startup.
    static var builtIn: ServiceRegistry {
        var registry = ServiceRegistry()
        registry.register(teardownOrder: 0, TimerHandler.init)
        registry.register(teardownOrder: 2, FileHandler.init)
        registry.register(teardownOrder: 3, WorkHandler.init)
        registry.register(teardownOrder: 4, AudioService.init)
        registry.register(teardownOrder: 1, HttpHandler.init)
        registry.register(StorageHandler.init)
        registry.register(EnvironmentHandler.init)
        return registry
    }
}

@MainActor
final class ServiceTable {
    fileprivate struct Flight {
        let request: ServiceRequest
        let handler: ServiceHandler
        let allowsUpdates: Bool
    }

    let handlers: [ServiceHandler]
    private let byKind: [UInt16: ServiceHandler]
    let teardownHandlers: [ServiceHandler]
    fileprivate var flights: [UInt32: Flight] = [:]
    private var sequence: UInt64 = 0
    fileprivate var closed = false

    init(handlers: [ServiceHandler], byKind: [UInt16: ServiceHandler], teardownHandlers: [ServiceHandler]) {
        self.handlers = handlers
        self.byKind = byKind
        self.teardownHandlers = teardownHandlers
    }

    var keys: Dictionary<UInt16, ServiceHandler>.Keys { byKind.keys }

    subscript(kind: UInt16) -> ServiceHandler? { byKind[kind] }

    fileprivate func begin(_ id: UInt32, handler: ServiceHandler, allowsUpdates: Bool) {
        guard flights[id] == nil else { fatal("effect id \(id) is already in flight") }
        sequence += 1
        flights[id] = Flight(request: ServiceRequest(id: id, sequence: sequence), handler: handler, allowsUpdates: allowsUpdates)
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
        guard let handler = serviceTable[kind] else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        validateServiceHandles(handles)
        observation?.effectsStarted += 1
        serviceTable.begin(id, handler: handler, allowsUpdates: progressMS > 0 || handler.allowsUpdates(kind))
        handler.start(id: id, kind: kind, progressMS: progressMS, handles: handles, &r)
        guard r.done else { fatal("effect kind \(Int(kind)) has trailing bytes") }
    }

    func serviceCommand(kind: UInt16, handles: [UInt64], _ r: inout Reader) {
        guard !serviceTable.closed else { return }
        guard let handler = serviceTable[kind] else { fatal("service command kind \(Int(kind)) is not supported by this host") }
        validateServiceHandles(handles)
        handler.command(kind: kind, handles: handles, &r)
        guard r.done else { fatal("service command kind \(Int(kind)) has trailing bytes") }
    }

    private func validateServiceHandles(_ handles: [UInt64]) {
        for token in handles where pageHandles.batchResource(token) == nil {
            fatal("a service names unknown handle token \(token)")
        }
    }

    func request(_ id: UInt32) -> ServiceRequest? { serviceTable.flights[id]?.request }

    func cancelEffect(id: UInt32) {
        guard let flight = serviceTable.flights.removeValue(forKey: id) else { return }
        dropServiceDeliveries(for: flight.request)
        if !cancelHeld(id: id) { _ = flight.handler.cancel(id) }
    }

    func teardownEffects() {
        guard !serviceTable.closed else { return }
        serviceTable.closed = true
        serviceTable.flights.removeAll()
        dropServiceDeliveries()
        for effect in held?.issued ?? [] where effect.state == .pending { effect.state = .cancelled }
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
        guard canTurn(), canDeliver(delivery) else {
            releaseUnsent(handles)
            return
        }
        let payload = Wire.serviceAnswer(tag: tag, body, handleCount: handles.count, last: last)
        let event = QueuedEvent(node: EngineInstance.effectNode, handler: request.id, payload: payload, service: delivery)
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
        serviceTable.flights.removeValue(forKey: delivery.request.id)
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
        if host.hold(id: id, kind: kind, repeats ? .interval(ms) : .timer(ms)) { return }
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
        host.bench?.timerStarted(host)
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
        guard line.k > 0, let held = host.held, let steps = host.specSteps else { return nil }
        let ms = UInt32(line.fields.first ?? "") ?? 0
        switch line.verb {
        case "tick-interval":
            let live = held.issued.filter { if case .interval(let p) = $0.kind { return p == ms && $0.state == .pending } else { return false } }
            if live.isEmpty { return .failed("no interval of \(ms) ms is live", nil) }
            for effect in live where effect.state == .pending { host.tick(effect.id, at: steps.clock, last: false) }
        case "fire-timer":
            guard let effect = held.issued.first(where: { if case .timer(let d) = $0.kind { return d == ms && $0.state == .pending } else { return false } }) else {
                return .failed("no timer of \(ms) ms is pending", nil)
            }
            effect.state = .answered
            host.tick(effect.id, at: steps.clock, last: true)
        default:
            return nil
        }
        return .next
    }
}

func timerPayload(at now: Int64) -> [UInt8] {
    var payload: [UInt8] = [5]
    Wire.putI64(&payload, now)
    return payload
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

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader) {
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
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k == 0, line.verb == "local-storage" else { return nil }
        guard line.fields.count == 2 else { fatal("spec input: local-storage needs a key and a value") }
        LocalStorage.seed(line.fields[0], line.fields[1])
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
                let now = host.specSteps.map { Date(timeIntervalSince1970: Double($0.clock) / 1000) } ?? Date()
                host.answer(request, tag: 31, bootBytes(host.engine.bootDeclarations, now: now, mounting: false), last: true)
            }
        }
    }
}
