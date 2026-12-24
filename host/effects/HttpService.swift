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
    /// Nil while a job copies the file to send.
    fileprivate(set) var task: URLSessionTask?
    fileprivate var freezing: FileJob?
    private let work: RequestWork?
    var timeout: Timer?

    init(request: ServiceRequest, progressMs: UInt32, progress: HttpProgress?, work: RequestWork?) {
        self.request = request
        self.progressMs = progressMs
        self.progress = progress
        self.work = work
    }

    /// The network and the file are needed no more.
    fileprivate func cancel() {
        task?.cancel()
        if let freezing { _ = HttpService.freezing.cancel(freezing) }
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
    let kinds: [ServiceKind] = [.byItself(1), .byItself(12)]
    /// Copies the files that requests send.
    nonisolated static let freezing = FileJobs(
        on: DispatchQueue(label: "roc-native-macos.http.files", qos: .userInitiated, attributes: .concurrent), places: 4)
    private let context: ServiceContext
    private let grants: GrantTable
    /// Transfers go on while a spec holds the clock of jobs, so these go by the real one.
    let reports: ProgressReports
    private(set) var flights: [UInt64: HttpFlight] = [:]
    private(set) lazy var transport: HttpTransport = {
        let transport = HttpTransport(grants: grants)
        transport.finished = { [weak self] id, task, result, span in self?.finishHttp(id: id, task: task, result, span) }
        transport.progressed = { [weak self] id, task in self?.hasProgress(id: id, task: task) }
        return transport
    }()

    init(_ context: ServiceContext) {
        self.context = context
        grants = context.grants
        reports = ProgressReports(context)
    }

    func holds(_ kind: UInt16) -> Bool { kind == 1 || kind == 12 }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard let ticket = context.requests[id]?.request else { return }
        let (request, file) = context.pageHandles.httpRequest(kind, progressMS: progressMS, handles, &r)
        guard let q = request.urlRequest(), let url = q.url else {
            return context.denyHTTP(id, request, HttpFailure.invalidUrl.payload)
        }
        guard grants.admits(url: url, source: request.url) else {
            return context.denyHTTP(id, request, HttpFailure.notGranted.payload)
        }
        if let name = request.refusedHeader {
            return context.denyHTTP(id, request, HttpFailure.refusedHeader(name: name).payload)
        }
        if context.hold(id, .http(request)) { return }
        context.trace("HTTP \(id) \(request.method) \(request.url) timeout \(request.timeoutMs) ms cache \(request.cache) credentials \(request.credentials) progress \(request.progressMs) ms")
        let token = context.observe(id)?.token
        let progress = request.progressMs > 0 ? HttpProgress() : nil
        let work = context.requests[id]?.work
        let flight = HttpFlight(request: ticket, progressMs: request.progressMs, progress: progress, work: work)
        flights[id] = flight
        let send: @MainActor (TempFile?) -> Void = { [transport] sent in
            flight.task = transport.start(id: id, q, noStore: request.cache == 2, maxBytes: request.maxBytes, sending: sent,
                                         bodyLength: request.upload?.length ?? UInt64(request.body.utf8.count), progress: progress, observing: token, counting: work)
        }
        if let file, let part = request.upload {
            let job = FileJob(counting: work)
            flight.freezing = job
            // URLSession reports only once it sends, and a copy can take long.
            if let progress, progress.slot.put(ProgressReport(.sending, done: 0, total: part.length)) == .first { hasProgress(id: id, task: nil) }
            Self.freezing.add(job) { job in
                let copy = TempFile.frozen(file, part.start, part.length, job)
                MainActorFIFO.shared.post { [weak self] in
                    work?.count(.mainWake)
                    self?.froze(id, flight, copy, send)
                }
            }
        } else {
            send(nil)
        }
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

    /// The file is copied, or can't be. A request that has gone meanwhile sends nothing.
    private func froze(_ id: UInt64, _ flight: HttpFlight, _ copy: TempFile.Frozen, _ send: @MainActor (TempFile?) -> Void) {
        guard flights[id] === flight else { return }
        flight.freezing = nil
        switch copy {
        case .file(let sent): send(sent)
        case .unreadable: end(id, flight, .failed(.fileUnreadable))
        case .refused(let code): end(id, flight, .failed(HttpFailure(errno: code)))
        case .cancelled: break
        }
    }

    /// CANCEL: untrack first, then stop the transfer. Its completion still
    /// arrives on the main thread, finds no flight and is dropped.
    func cancel(_ id: UInt64) -> Bool {
        guard let flight = flights.removeValue(forKey: id) else { return false }
        reports.drop(flight.request)
        flight.stop()
        flight.cancel()
        return true
    }

    func expireHttp(id: UInt64) {
        guard let flight = flights.removeValue(forKey: id) else { return }
        flight.cancel()
        context.woke(flight.request)
        context.trace("HTTP \(id) timed out")
        reports.end(flight.request, flight.lastReport) { context.answer(flight.request, HttpFailure.timeout.payload, .last(.timeout)) }
        flight.stop()
    }

    /// A result enters Roc only while this very task is tracked. The file of one that
    /// comes too late goes here.
    func finishHttp(id: UInt64, task: URLSessionTask, _ result: HttpResult, _ span: EffectJob.Result? = nil) {
        guard let flight = flights[id], flight.task === task else {
            context.trace("HTTP \(id) completion dropped: no longer tracked")
            return
        }
        end(id, flight, result, span)
    }

    private func end(_ id: UInt64, _ flight: HttpFlight, _ result: HttpResult, _ span: EffectJob.Result? = nil) {
        flights.removeValue(forKey: id)
        context.trace("HTTP \(id) finished: \(result.summary)")
        reports.end(flight.request, flight.lastReport) {
            if let span { context.observe(id)?.accept(span) }
            answer(flight.request, result)
        }
        flight.stop()
    }

    private func answer(_ request: ServiceRequest, _ result: HttpResult) {
        switch result {
        case .failed(let failure): context.answer(request, failure.payload, .last(failure.outcome))
        case .answered(let head, let file):
            // An open group of answers keeps the handles that its handlers let go.
            // An answer in it can cancel this request.
            if !context.pageHandles.hasRoom(for: .file) { context.closeAnswers() }
            guard context.requests.contains(request) else { return }
            guard let handle = context.pageHandles.mint(file, as: .file) else {
                return context.answer(request, HttpFailure.tooManyHandles.payload, .last(.failed))
            }
            var body = head.bytes
            Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
            context.answer(request, tag: 21, body, handles: [handle], .last(.ok))
        }
    }

    /// The body goes the way of one from the network, so its length, its file and its name
    /// are as they would be there.
    func answerHeld(_ request: ServiceRequest, _ asked: HttpRequest, with staged: StagedHttp) {
        switch staged {
        case .failure(let failure): answer(request, .failed(failure))
        case .response(let status, let headers, let bytes):
            let body = HttpBody(most: asked.maxBytes)
            do { try body.append(bytes) } catch { return answer(request, .failed(error)) }
            answer(request, HttpResult(HttpHead(status: status, headers: headers), body, from: URL(string: asked.url)))
        }
    }

    /// The transfer has a report, and had none before.
    func hasProgress(id: UInt64, task: URLSessionTask?) {
        guard let flight = flights[id], flight.task === task, flight.progressMs > 0 else { return }
        reports.heard(from: flight.request, every: flight.progressMs, flight.takeReport)
    }

    /// Teardown: nothing in flight is delivered afterwards.
    func teardown() {
        for flight in flights.values { flight.stop(); flight.cancel() }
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
            guard f.count >= 6, let status = Int(f[1]), let times = Int(f[4]), times >= 1, let n = Int(f[5]), n >= 0, n <= (f.count - 6) / 2 else { return .failed("stub-http is malformed", nil) }
            var headers: [String: String] = [:]
            // URLSession joins the values of a name that comes twice.
            for i in 0..<n { headers.merge([f[6 + 2 * i].lowercased(): f[7 + 2 * i]]) { "\($0), \($1)" } }
            var body = Data()
            if f[2] == "file" {
                guard let bytes = FileManager.default.contents(atPath: host.scratched(f[3])) else {
                    return .failed("the body \(SpecSteps.quote(f[3])) can't be read", nil)
                }
                for _ in 0..<times { body.append(bytes) }
            } else {
                body = Data(f[3].utf8)
            }
            if let problem = held.stage(url: f[0], .response(status: status, headers: headers, body: body)) { return .failed(problem, nil) }
        case "fail-http":
            guard let failure = HttpFailure.named[f.first ?? ""] else { return .failed("fail-http is malformed", nil) }
            if let problem = held.stage(url: "", .failure(failure)) { return .failed(problem, nil) }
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
            host.answer(effect.id, tag: ProgressReport.tag, ProgressReport(direction, done: done, total: total).body, .update)
        default:
            return nil
        }
        return .next
    }
}
