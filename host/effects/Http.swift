// HTTP requests (service kind 1), performed off the main thread by URLSession.
//
// The threading model (docs/architecture.adoc, "Effects and threads"):
//
// - Roc runs only on the main thread. The request operands are decoded there into
//   `HttpRequest`, a plain Swift value; nothing Roc owns leaves the thread.
// - URLSession performs the request. Its delegate runs on `queue`, a private
//   serial OperationQueue. State that queue owns (`transfers`) is touched only
//   there; the main thread's state (`Host.flights`) only on the main thread.
//   The two meet in exactly two places: main hands a task over with
//   `queue.addOperation` (which also resumes it, so no callback can precede
//   the hand-over), and the queue hands a finished, fully encoded result
//   payload (`[UInt8]`) back through the main-actor FIFO.
// - On the main thread a payload enters Roc only if its id is still tracked
//   by the same task: CANCEL, a timeout and teardown untrack first, so a late
//   completion is dropped before it reaches the engine. It enters through
//   `Host.send`, which queues while a batch is being applied, so a result is
//   always its own turn and never re-enters Roc mid-batch.

import Foundation

// MARK: - Bounds

/// The largest response body this host reads into the page. The protocol
/// sets none for an HTTP text body; past it the request is answered
/// `Network(...)` and the transfer is stopped.
let maxHttpBodyBytes = 16 << 20

/// Fetch's redirect limit.
let maxHttpRedirects = 20

// MARK: - The main thread's side

/// One request in flight, owned by the main thread.
@MainActor
final class HttpFlight {
    let id: UInt32
    let progressMs: UInt32
    var task: URLSessionTask?
    var timeout: Timer?
    /// The sampler: at most one waiting report and one timer.
    var sample: Timer?
    var latest: [UInt8]?

    init(id: UInt32, progressMs: UInt32) {
        self.id = id
        self.progressMs = progressMs
    }

    /// Stop every timer; the task is cancelled separately.
    func stop() {
        timeout?.invalidate(); timeout = nil
        sample?.invalidate(); sample = nil
        latest = nil
    }
}

extension Host {
    func makeHttpTransport() -> HttpTransport {
        let transport = HttpTransport()
        transport.finished = { [weak self] id, task, payload in self?.finishHttp(id: id, task: task, payload) }
        transport.progressed = { [weak self] id, task, payload in self?.progressHttp(id: id, task: task, payload) }
        return transport
    }

    func startHttp(id: UInt32, progressMS: UInt32, _ r: inout Reader) {
        let request = HttpRequest(&r, progressMS: progressMS)
        if hold(id: id, kind: 1, .http(request)) { return }
        let flight = HttpFlight(id: id, progressMs: request.progressMs)
        flights[id] = flight
        trace("HTTP \(id) \(request.method) \(request.url) timeout \(request.timeoutMs) ms cache \(request.cache) credentials \(request.credentials) progress \(request.progressMs) ms")
        guard let q = request.urlRequest() else {
            // Answered one task later, through the same tracked path, so a
            // CANCEL later in this batch still stops it.
            let failure = HttpFailure("not an absolute http(s) URL: \(request.url)")
            MainActorFIFO.shared.post { [weak self, weak flight] in
                guard let self, let flight, self.flights[id] === flight else { return }
                self.finishHttp(id: id, task: nil, failure.payload)
            }
            return
        }
        if request.timeoutMs > 0 {
            let timer = Timer(timeInterval: Double(request.timeoutMs) / 1000, repeats: false) { [weak self, weak flight] _ in
                MainActor.assumeIsolated {
                    guard let self, let flight, self.flights[id] === flight else { return }
                    self.expireHttp(id: id)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            flight.timeout = timer
        }
        flight.task = http.start(id: id, q, noStore: request.cache == 2, progress: request.progressMs > 0)
    }

    /// CANCEL: untrack first, then stop the transfer. Its completion still
    /// arrives on the main thread, finds no flight and is dropped.
    func cancelHttp(id: UInt32) -> Bool {
        guard let flight = flights.removeValue(forKey: id) else { return false }
        flight.stop()
        flight.task?.cancel()
        return true
    }

    func expireHttp(id: UInt32) {
        guard let flight = flights.removeValue(forKey: id) else { return }
        flight.stop()
        flight.task?.cancel()
        trace("HTTP \(id) timed out")
        answer(id, [7], last: true)
    }

    /// A terminal payload from the transfer queue (or a refused URL), on the
    /// main thread. It enters Roc only if this very task is still tracked.
    func finishHttp(id: UInt32, task: URLSessionTask?, _ payload: [UInt8]) {
        guard let flight = flights[id], flight.task === task else {
            trace("HTTP \(id) completion dropped: no longer tracked")
            return
        }
        flights.removeValue(forKey: id)
        flight.stop()
        trace("HTTP \(id) finished: tag \(payload.first ?? 0), \(payload.count) bytes")
        answer(id, payload, last: true)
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
                if let report = flight.latest {
                    flight.latest = nil
                    self.answer(id, report, last: false)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        flight.sample = timer
    }

    /// Teardown: nothing in flight is delivered afterwards.
    func cancelAllHttp() {
        for flight in flights.values { flight.stop(); flight.task?.cancel() }
        flights.removeAll()
        http.invalidate()
    }
}

// MARK: - The transfer queue's side

/// The URLSession delegate's transfer table belongs to its serial queue.
/// Session setup and delivery callbacks belong to the main actor.
final class HttpTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// What the queue keeps for one task: plain data, owned by the queue.
    final class Transfer {
        let id: UInt32
        let noStore: Bool
        let progress: Bool
        var body = Data()
        var redirects = 0
        var failure: String?
        var total: UInt64?
        init(id: UInt32, noStore: Bool, progress: Bool) {
            self.id = id
            self.noStore = noStore
            self.progress = progress
        }
    }

    let queue: OperationQueue
    private var transfers: [Int: Transfer] = [:]
    @MainActor private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: queue)
    @MainActor private var live = false

    /// Called on the main thread with a terminal payload or a progress report.
    @MainActor var finished: (UInt32, URLSessionTask, [UInt8]) -> Void = { _, _, _ in }
    @MainActor var progressed: (UInt32, URLSessionTask, [UInt8]) -> Void = { _, _, _ in }

    override init() {
        queue = OperationQueue()
        queue.name = "roc-native-macos.http"
        queue.maxConcurrentOperationCount = 1
        super.init()
    }

    /// Main thread: make the task and hand it to the queue, which records it
    /// and resumes it.
    @MainActor func start(id: UInt32, _ request: URLRequest, noStore: Bool, progress: Bool) -> URLSessionTask {
        live = true
        let task = session.dataTask(with: request)
        queue.addOperation {
            self.transfers[task.taskIdentifier] = Transfer(id: id, noStore: noStore, progress: progress)
            task.resume()
        }
        return task
    }

    /// Main thread, at teardown.
    @MainActor func invalidate() {
        if live { session.invalidateAndCancel() }
    }

    private func deliver(_ transfer: Transfer, _ task: URLSessionTask, _ payload: [UInt8]) {
        let id = transfer.id
        MainActorFIFO.shared.post { self.finished(id, task, payload) }
    }

    private func report(_ transfer: Transfer, _ task: URLSessionTask, direction: UInt8, done: UInt64, total: UInt64?) {
        guard transfer.progress else { return }
        let payload = httpProgress(direction: direction, done: done, total: total)
        let id = transfer.id
        MainActorFIFO.shared.post { self.progressed(id, task, payload) }
    }

    // MARK: URLSession delegate (on `queue`)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = transfers[dataTask.taskIdentifier] else { completionHandler(.cancel); return }
        if response.expectedContentLength > Int64(maxHttpBodyBytes) {
            transfer.failure = tooLarge
            completionHandler(.cancel)
            return
        }
        let encoded = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Encoding") != nil
        if response.expectedContentLength >= 0 && !encoded { transfer.total = UInt64(response.expectedContentLength) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = transfers[dataTask.taskIdentifier], transfer.failure == nil else { return }
        if transfer.body.count + data.count > maxHttpBodyBytes {
            transfer.failure = tooLarge
            dataTask.cancel()
            return
        }
        transfer.body.append(data)
        report(transfer, dataTask, direction: 2, done: UInt64(transfer.body.count), total: transfer.total)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let transfer = transfers[task.taskIdentifier] else { return }
        report(transfer, task, direction: 1, done: UInt64(max(0, totalBytesSent)), total: totalBytesExpectedToSend >= 0 ? UInt64(totalBytesExpectedToSend) : nil)
    }

    /// Redirects are followed, as Fetch follows them, to http(s) only and at
    /// most `maxHttpRedirects` times; anything else fails the request.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let transfer = transfers[task.taskIdentifier] else { completionHandler(nil); return }
        transfer.redirects += 1
        let scheme = request.url?.scheme?.lowercased()
        if scheme != "http" && scheme != "https" {
            transfer.failure = "redirect to a non-http(s) URL refused"
        } else if transfer.redirects > maxHttpRedirects {
            transfer.failure = "more than \(maxHttpRedirects) redirects"
        } else {
            completionHandler(request)
            return
        }
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse, completionHandler: @escaping (CachedURLResponse?) -> Void) {
        let noStore = transfers[dataTask.taskIdentifier]?.noStore ?? true
        completionHandler(noStore ? nil : proposedResponse)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = transfers.removeValue(forKey: task.taskIdentifier) else { return }
        if let failure = transfer.failure {
            deliver(transfer, task, HttpFailure(failure).payload)
        } else if let error {
            // A cancelled task's completion is delivered like any other; the
            // main thread drops it, since CANCEL untracked it first.
            deliver(transfer, task, HttpFailure(error.localizedDescription).payload)
        } else if let response = task.response as? HTTPURLResponse {
            deliver(transfer, task, httpPayload(response, transfer.body))
        } else {
            deliver(transfer, task, HttpFailure("no HTTP response").payload)
        }
    }

    private var tooLarge: String { "response body is larger than the host's \(maxHttpBodyBytes)-byte limit" }
}

/// Result tag 1: `status:u16 n:u32 (name:str value:str)* body:rest`. Names are
/// lowercased and sorted, as Fetch's `Headers` iterates them. The body is
/// decoded as UTF-8 with replacement and a leading BOM dropped, as Fetch's
/// `text()` does, so the engine never sees text that is not UTF-8.
func httpPayload(_ response: HTTPURLResponse, _ body: Data) -> [UInt8] {
    var payload: [UInt8] = [1]
    let status = UInt16(clamping: response.statusCode)
    Wire.putU16(&payload, status)
    var headers: [(String, String)] = []
    for (key, value) in response.allHeaderFields {
        headers.append((String(describing: key).lowercased(), String(describing: value)))
    }
    headers.sort { $0.0 < $1.0 }
    Wire.putU32(&payload, UInt32(headers.count))
    for (name, value) in headers {
        Wire.putStr(&payload, name)
        Wire.putStr(&payload, value)
    }
    var bytes = body[...]
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
    payload.append(contentsOf: String(decoding: bytes, as: UTF8.self).utf8)
    return payload
}

/// Result tag 26: direction, completed bytes and optional total.
func httpProgress(direction: UInt8, done: UInt64, total: UInt64?) -> [UInt8] {
    var payload: [UInt8] = [26, direction]
    Wire.putU64(&payload, done)
    payload.append(total == nil ? 0 : 1)
    Wire.putU64(&payload, total ?? 0)
    return payload
}

final class HttpHandler: ServiceHandler {
    let kinds: [UInt16] = [1]
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty else { fatal("an HTTP request expects no handles") }
        host?.startHttp(id: id, progressMS: progressMS, &r)
    }
    func cancel(_ id: UInt32) -> Bool { host?.cancelHttp(id: id) ?? false }
    func teardown() { host?.cancelAllHttp() }
    func holds(_ kind: UInt16) -> Bool { kinds.contains(kind) }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k > 0, let held = host.held, let steps = host.specSteps else { return nil }
        let f = line.fields
        switch line.verb {
        case "stub-http":
            guard f.count >= 4, let status = UInt16(f[1]), let n = Int(f[3]), f.count >= 4 + 2 * n else { return .failed("stub-http is malformed", nil) }
            if held.staged != nil { return .failed("an answer is already staged, and no run-effect has used it", nil) }
            var headers: [(String, String)] = []
            for i in 0..<n { headers.append((f[4 + 2 * i].lowercased(), f[5 + 2 * i])) }
            headers.sort { $0.0 < $1.0 }
            var payload: [UInt8] = [1]
            Wire.putU16(&payload, status)
            Wire.putU32(&payload, UInt32(headers.count))
            for (name, value) in headers { Wire.putStr(&payload, name); Wire.putStr(&payload, value) }
            payload.append(contentsOf: Array(f[2].utf8))
            held.staged = (url: f[0], payload: payload)
        case "fail-http":
            if held.staged != nil { return .failed("an answer is already staged, and no run-effect has used it", nil) }
            held.staged = (url: "", payload: f.first == "timeout" ? [7] : HttpFailure(f.count > 1 ? f[1] : "").payload)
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
        case "advance-time":
            // An HTTP request whose timeout has passed times out, in issue order.
            for effect in held.issued where effect.state == .pending {
                if case .http(let request) = effect.kind, request.timeoutMs > 0, effect.issuedAt + Int64(request.timeoutMs) <= steps.clock {
                    effect.state = .answered
                    host.answer(effect.id, [7], last: true)
                }
            }
        default:
            return nil
        }
        return .next
    }
}
