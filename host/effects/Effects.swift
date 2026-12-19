// Effects the engine requests (`FX`), performed by the host on the main thread.

import AppKit

@MainActor
protocol ServiceHandler: AnyObject {
    /// The request kinds this handler serves.
    var kinds: [UInt8] { get }
    func start(id: UInt32, kind: UInt8, _ r: inout Reader)
    /// CANCEL: whether this handler owned the request.
    func cancel(_ id: UInt32) -> Bool
    /// Quit or reload: stop everything in flight.
    func teardown()
    /// Whether a spec holds this kind for its steps to answer.
    func holds(_ kind: UInt8) -> Bool
    /// Handle a service's spec setup line or step. Return nil for another
    /// handler's verb. Setup accepts .next or .failed.
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed?
}

extension ServiceHandler {
    func cancel(_ id: UInt32) -> Bool { false }
    func teardown() {}
    func holds(_ kind: UInt8) -> Bool { false }
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? { nil }
}

@MainActor
struct ServiceRegistry {
    private var factories: [(teardownOrder: Int, make: @MainActor (Host) -> ServiceHandler)] = []

    /// Register in cancellation order. Teardown also stops HTTP before
    /// files, workers and ports, so it has its own order.
    mutating func register(teardownOrder: Int = .max, _ make: @escaping @MainActor (Host) -> ServiceHandler) {
        factories.append((teardownOrder, make))
    }

    func build(for host: Host) -> (handlers: [ServiceHandler], table: [UInt8: ServiceHandler], teardown: [ServiceHandler]) {
        let handlers = factories.map { $0.make(host) }
        var table: [UInt8: ServiceHandler] = [:]
        for handler in handlers {
            for kind in handler.kinds {
                guard table[kind] == nil else { fatal("effect kind \(kind) has more than one service handler") }
                table[kind] = handler
            }
        }
        let teardown = factories.indices.sorted { factories[$0].teardownOrder < factories[$1].teardownOrder }
        return (handlers, table, teardown.map { handlers[$0] })
    }

    /// The standalone host registers all its services at startup.
    static var builtIn: ServiceRegistry {
        var registry = ServiceRegistry()
        registry.register(teardownOrder: 0, TimerHandler.init)
        registry.register(teardownOrder: 2, FileHandler.init)
        registry.register(teardownOrder: 3, WorkHandler.init)
        registry.register(teardownOrder: 4, PortHandler.init)
        registry.register(teardownOrder: 1, HttpHandler.init)
        registry.register(StorageHandler.init)
        registry.register { _ in UnsupportedSubscriptionHandler() }
        return registry
    }
}

extension Host {
    func effect(id: UInt32, kind: UInt8, _ r: inout Reader) {
        guard let handler = serviceTable[kind] else { fatal("effect kind \(kind) is not supported by this host") }
        handler.start(id: id, kind: kind, &r)
    }

    func cancelEffect(id: UInt32) {
        if cancelHeld(id: id) { return }
        for handler in handlers where handler.cancel(id) { return }
    }

    func teardownEffects() {
        for handler in teardownHandlers { handler.teardown() }
    }

    /// Send a request's answer. Interval ticks, progress reports and
    /// subscription values leave the request open.
    func answer(_ id: UInt32, _ payload: [UInt8], last: Bool, as kind: Bench.Kind = .event) {
        send(EngineInstance.effectNode, id, payload, as: kind)
    }

    /// A worker's answer with handles minted for the page between batches.
    func answer(_ id: UInt32, record: [UInt8], handles: [UnsafeMutableRawPointer], last: Bool) {
        guard !halted, !engine.dropped else { return }
        apply(engine.files(node: EngineInstance.effectNode, handler: id, record: record, handles: handles))
    }

    func serviceSpecStep(_ line: SpecSteps.Line) -> Performed? {
        for handler in handlers {
            if let result = handler.specStep(line, host: self) { return result }
        }
        return nil
    }
}

private final class TimerHandler: ServiceHandler {
    let kinds: [UInt8] = [3, 4]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func start(id: UInt32, kind: UInt8, _ r: inout Reader) {
        guard let host else { return }
        let ms = r.u32()
        let repeats = kind == 4
        if host.hold(id: id, kind: kind, repeats ? .interval(ms) : .timer(ms)) { return }
        let timer = Timer(timeInterval: Double(ms) / 1000, repeats: repeats) { [weak host] _ in
            MainActor.assumeIsolated {
                guard let host else { return }
                if !repeats { host.timers.removeValue(forKey: id) }
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                host.answer(id, timerPayload(at: now), last: !repeats, as: .timer)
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

    func holds(_ kind: UInt8) -> Bool { kinds.contains(kind) }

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
    let kinds: [UInt8] = [2, 17]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func start(id: UInt32, kind: UInt8, _ r: inout Reader) {
        guard let host else { return }
        let key = r.str()
        let value = kind == 2 ? LocalStorage.get(key) : SessionStorage.values[key]
        DispatchQueue.main.async {
            host.answer(id, value.map { [3] + Array($0.utf8) } ?? [4], last: true)
        }
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k == 0, line.verb == "local-storage" else { return nil }
        guard line.fields.count == 2 else { fatal("spec input: local-storage needs a key and a value") }
        LocalStorage.seed(line.fields[0], line.fields[1])
        return .next
    }
}

private final class UnsupportedSubscriptionHandler: ServiceHandler {
    let kinds: [UInt8] = [5, 6, 7, 16, 18, 20, 22]

    func start(id: UInt32, kind: UInt8, _ r: inout Reader) {
        // These subscriptions never fire, but the next batch command still
        // starts after their operands.
        if kind == 16 || kind == 18 { _ = r.str() }
    }
}
