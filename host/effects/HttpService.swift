import Foundation
import HostCore
import HostObserve
import RocHost
import class RocHost.Host

// MARK: - The main thread's side

/// One request in flight, owned by the main thread.
@MainActor
final class HttpFlight {
    let request: ServiceRequest
    let progressMs: UInt32
    let task: URLSessionTask
    var timeout: Timer?
    /// The sampler: at most one waiting report and one timer.
    var sample: Timer?
    var latest: [UInt8]?

    init(request: ServiceRequest, progressMs: UInt32, task: URLSessionTask) {
        self.request = request
        self.progressMs = progressMs
        self.task = task
    }

    /// Stop every timer; the task is cancelled separately.
    func stop() {
        timeout?.invalidate(); timeout = nil
        sample?.invalidate(); sample = nil
        latest = nil
    }
}

@MainActor
final class HttpService: ServiceHandler {
    let kinds: [UInt16] = [1]
    private let context: ServiceContext
    private let grants: GrantTable
    private(set) var flights: [UInt32: HttpFlight] = [:]
    private(set) lazy var transport: HttpTransport = {
        let transport = HttpTransport(grants: grants)
        transport.measured = { [weak self] id, task, result in
            guard let self, self.flights[id]?.task === task else { return }
            self.context.observe(id)?.accept(result)
        }
        transport.finished = { [weak self] id, task, payload in self?.finishHttp(id: id, task: task, payload) }
        transport.progressed = { [weak self] id, task, payload in self?.progressHttp(id: id, task: task, payload) }
        return transport
    }()

    init(_ context: ServiceContext) {
        self.context = context
        grants = context.grants
    }

    func holds(_ kind: UInt16) -> Bool { kinds.contains(kind) }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty else { fatal("an HTTP request expects no handles") }
        guard let ticket = context.requests[id]?.request else { return }
        let request = HttpRequest(&r, progressMS: progressMS)
        guard let q = request.urlRequest(), let url = q.url else {
            let failure = HttpFailure("not an absolute http(s) URL: \(request.url)")
            context.denyHTTP(id, request, failure.payload)
            return
        }
        guard grants.admits(url: url, source: request.url) else {
            context.denyHTTP(id, request, ServicePolicy.httpDenied(request.url))
            return
        }
        if context.hold(id, .http(request)) { return }
        context.trace("HTTP \(id) \(request.method) \(request.url) timeout \(request.timeoutMs) ms cache \(request.cache) credentials \(request.credentials) progress \(request.progressMs) ms")
        let token = context.observe(id)?.token
        let task = transport.start(id: id, q, noStore: request.cache == 2, progress: request.progressMs > 0,
                                   observing: token, counting: context.requests[id]?.work)
        let flight = HttpFlight(request: ticket, progressMs: request.progressMs, task: task)
        flights[id] = flight
        if request.timeoutMs > 0 {
            let timer = Timer(timeInterval: Double(request.timeoutMs) / 1000, repeats: false) { [weak self, weak flight] _ in
                MainActor.assumeIsolated {
                    guard let self, let flight, self.flights[id] === flight else { return }
                    self.context.fromTimer { self.expireHttp(id: id) }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            flight.timeout = timer
        }
    }

    /// CANCEL: untrack first, then stop the transfer. Its completion still
    /// arrives on the main thread, finds no flight and is dropped.
    func cancel(_ id: UInt32) -> Bool {
        guard let flight = flights.removeValue(forKey: id) else { return false }
        flight.stop()
        flight.task.cancel()
        return true
    }

    func expireHttp(id: UInt32) {
        guard let flight = flights.removeValue(forKey: id) else { return }
        flight.stop()
        flight.task.cancel()
        context.woke(flight.request)
        context.trace("HTTP \(id) timed out")
        context.answer(flight.request, [7], last: true)
    }

    /// A terminal payload enters Roc only while this very task is tracked.
    func finishHttp(id: UInt32, task: URLSessionTask, _ payload: [UInt8]) {
        guard let flight = flights[id], flight.task === task else {
            context.trace("HTTP \(id) completion dropped: no longer tracked")
            return
        }
        flights.removeValue(forKey: id)
        flight.stop()
        context.trace("HTTP \(id) finished: tag \(payload.first ?? 0), \(payload.count) bytes")
        context.answer(flight.request, payload, last: true)
    }

    /// A progress report: kept as the one waiting sample, delivered when the
    /// sampling timer fires; a newer report replaces it in place.
    func progressHttp(id: UInt32, task: URLSessionTask, _ payload: [UInt8]) {
        guard let flight = flights[id], flight.task === task, flight.progressMs > 0 else { return }
        flight.latest = payload
        guard flight.sample == nil else { return }
        let timer = Timer(timeInterval: Double(flight.progressMs) / 1000, repeats: false) { [weak self, weak flight] _ in
            MainActor.assumeIsolated {
                guard let self, let flight, self.flights[id] === flight else { return }
                flight.sample = nil
                self.context.woke(flight.request)
                if let report = flight.latest {
                    flight.latest = nil
                    self.context.fromTimer { self.context.answer(flight.request, report, last: false) }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        flight.sample = timer
    }

    /// Teardown: nothing in flight is delivered afterwards.
    func teardown() {
        for flight in flights.values { flight.stop(); flight.task.cancel() }
        flights.removeAll()
        transport.invalidate()
    }
}

extension HttpService {
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k > 0, let held = host.held else { return nil }
        let f = line.fields
        switch line.verb {
        case "stub-http":
            guard f.count >= 4, let status = UInt16(f[1]), let n = Int(f[3]), n >= 0, n <= (f.count - 4) / 2 else { return .failed("stub-http is malformed", nil) }
            var headers: [(String, String)] = []
            for i in 0..<n { headers.append((f[4 + 2 * i].lowercased(), f[5 + 2 * i])) }
            headers.sort { $0.0 < $1.0 }
            var payload: [UInt8] = [1]
            Wire.putU16(&payload, status)
            Wire.putU32(&payload, UInt32(headers.count))
            for (name, value) in headers { Wire.putStr(&payload, name); Wire.putStr(&payload, value) }
            payload.append(contentsOf: Array(f[2].utf8))
            if let problem = held.stage(url: f[0], payload: payload) { return .failed(problem, nil) }
        case "fail-http":
            let payload = f.first == "timeout" ? [7] : HttpFailure(f.count > 1 ? f[1] : "").payload
            if let problem = held.stage(url: "", payload: payload) { return .failed(problem, nil) }
        case "http-progress":
            guard f.count == 4, let number = Int(f[0]), number >= 1, number <= held.issued.count,
                  let done = UInt64(f[2]), let direction = ["upload": UInt8(1), "download": 2][f[1]] else {
                return .failed("http-progress is malformed", nil)
            }
            let effect = held.issued[number - 1]
            guard effect.state == .pending, case .http(let request) = effect.kind, request.progressMs > 0 else {
                return .failed("effect #\(number) is not a pending HTTP request with progress", nil)
            }
            let total = UInt64(f[3])
            guard f[3] == "unknown" || total != nil else { return .failed("http-progress total is malformed", nil) }
            host.answer(effect.id, httpProgress(direction: direction, done: done, total: total), last: false)
        default:
            return nil
        }
        return .next
    }
}
