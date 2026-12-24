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
    let progress: HttpProgress?
    let task: URLSessionTask
    private let work: RequestWork?
    var timeout: Timer?

    init(request: ServiceRequest, progressMs: UInt32, progress: HttpProgress?, task: URLSessionTask, work: RequestWork?) {
        self.request = request
        self.progressMs = progressMs
        self.progress = progress
        self.task = task
        self.work = work
    }

    /// Stop the timer and take no more reports; the task is cancelled separately.
    func stop() {
        timeout?.invalidate(); timeout = nil
        if let unread = progress?.slot.finish() { work?.count(.progressMade, by: unread.made, isKnown: true) }
    }

    func takeReport() -> ProgressSlot.Newest? { progress?.slot.take() }
    func lastReport() -> ProgressSlot.Newest? { progress?.slot.finish() }
}

@MainActor
final class HttpService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(1)]
    private let context: ServiceContext
    private let grants: GrantTable
    /// Transfers go on while a spec holds the clock of jobs, so these go by the real one.
    let reports: ProgressReports
    private(set) var flights: [UInt64: HttpFlight] = [:]
    private(set) lazy var transport: HttpTransport = {
        let transport = HttpTransport(grants: grants)
        transport.finished = { [weak self] id, task, payload, result in self?.finishHttp(id: id, task: task, payload, result) }
        transport.progressed = { [weak self] id, task in self?.hasProgress(id: id, task: task) }
        return transport
    }()

    init(_ context: ServiceContext) {
        self.context = context
        grants = context.grants
        reports = ProgressReports(context)
    }

    func holds(_ kind: UInt16) -> Bool { kind == 1 }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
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
        let progress = request.progressMs > 0 ? HttpProgress() : nil
        let work = context.requests[id]?.work
        let task = transport.start(id: id, q, noStore: request.cache == 2, progress: progress, observing: token, counting: work)
        let flight = HttpFlight(request: ticket, progressMs: request.progressMs, progress: progress, task: task, work: work)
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
    func cancel(_ id: UInt64) -> Bool {
        guard let flight = flights.removeValue(forKey: id) else { return false }
        reports.drop(flight.request)
        flight.stop()
        flight.task.cancel()
        return true
    }

    func expireHttp(id: UInt64) {
        guard let flight = flights.removeValue(forKey: id) else { return }
        flight.task.cancel()
        context.woke(flight.request)
        context.trace("HTTP \(id) timed out")
        reports.end(flight.request, flight.lastReport) { context.answer(flight.request, [7], last: true) }
        flight.stop()
    }

    /// A terminal payload enters Roc only while this very task is tracked.
    func finishHttp(id: UInt64, task: URLSessionTask, _ payload: [UInt8], _ result: EffectJob.Result? = nil) {
        guard let flight = flights[id], flight.task === task else {
            context.trace("HTTP \(id) completion dropped: no longer tracked")
            return
        }
        flights.removeValue(forKey: id)
        context.trace("HTTP \(id) finished: tag \(payload.first ?? 0), \(payload.count) bytes")
        reports.end(flight.request, flight.lastReport) {
            if let result { context.observe(id)?.accept(result) }
            context.answer(flight.request, payload, last: true)
        }
        flight.stop()
    }

    /// The transfer has a report, and had none before.
    func hasProgress(id: UInt64, task: URLSessionTask) {
        guard let flight = flights[id], flight.task === task, flight.progressMs > 0 else { return }
        reports.heard(from: flight.request, every: flight.progressMs, flight.takeReport)
    }

    /// Teardown: nothing in flight is delivered afterwards.
    func teardown() {
        for flight in flights.values { flight.stop(); flight.task.cancel() }
        flights.removeAll()
        reports.teardown()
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
                  let done = UInt64(f[2]), let direction = ["upload": ProgressReport.Direction.sending, "download": .receiving][f[1]] else {
                return .failed("http-progress is malformed", nil)
            }
            let effect = held.issued[number - 1]
            guard effect.state == .pending, case .http(let request) = effect.kind, request.progressMs > 0 else {
                return .failed("effect #\(number) is not a pending HTTP request with progress", nil)
            }
            let total = UInt64(f[3])
            guard f[3] == "unknown" || total != nil else { return .failed("http-progress total is malformed", nil) }
            host.answer(effect.id, tag: ProgressReport.tag, ProgressReport(direction, done: done, total: total).body, last: false)
        default:
            return nil
        }
        return .next
    }
}
