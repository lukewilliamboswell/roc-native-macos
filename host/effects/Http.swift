// HTTP requests (service kind 1), performed off the main thread by URLSession.
//
// The threading model (docs/architecture.adoc, "Effects and threads"):
//
// - Roc runs only on the main thread. The request operands are decoded there into
//   `HttpRequest`, a plain Swift value; nothing Roc owns leaves the thread.
// - URLSession performs the request. Its delegate runs on `queue`, a private
//   serial OperationQueue. State that queue owns (`transfers`) is touched only
//   there; the main thread's state (`HttpService.flights`) only on the main thread.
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
import HostCore
import HostObserve
import RocHost

@_cdecl("roc_grant_register_http")
nonisolated func rocGrantRegisterHttp() -> UInt8 {
    Grants.register(.http, teardownOrder: 1, HttpService.init)
}

// MARK: - Bounds

/// The largest response body this host reads into the page. The protocol
/// sets none for an HTTP text body; past it the request is answered
/// `Network(...)` and the transfer is stopped.
let maxHttpBodyBytes = 16 << 20

/// Fetch's redirect limit.
let maxHttpRedirects = 20

// MARK: - The transfer queue's side

/// The URLSession delegate's transfer table belongs to its serial queue.
/// Session setup and delivery callbacks belong to the main actor.
final class HttpTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// What the queue keeps for one task: plain data, owned by the queue.
    final class Transfer {
        let id: UInt64
        let noStore: Bool
        let progress: Bool
        let timing: EffectJob?
        let work: RequestWork?
        var body = Data()
        var redirects = 0
        var failure: [UInt8]?
        var redirectResponse: HTTPURLResponse?
        var total: UInt64?
        init(id: UInt64, noStore: Bool, progress: Bool, observing token: ObservedEffect? = nil, counting work: RequestWork? = nil) {
            self.work = work
            timing = token.map(EffectJob.init)
            self.id = id
            self.noStore = noStore
            self.progress = progress
        }
    }

    let queue: OperationQueue
    private let grants: GrantTable
    private var transfers: [Int: Transfer] = [:]
    @MainActor private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: queue)
    @MainActor private var live = false

    /// Called on the main thread with a result crossing, a terminal payload,
    /// or a progress report. The delegate has already recorded the span.
    @MainActor var measured: (UInt64, URLSessionTask, EffectJob.Result) -> Void = { _, _, _ in }
    @MainActor var finished: (UInt64, URLSessionTask, [UInt8]) -> Void = { _, _, _ in }
    @MainActor var progressed: (UInt64, URLSessionTask, [UInt8]) -> Void = { _, _, _ in }

    #if HOST_TEST
    @MainActor var startsSuspended = false
    #endif

    init(grants: GrantTable) {
        self.grants = grants
        queue = OperationQueue()
        queue.name = "roc-native-macos.http"
        queue.maxConcurrentOperationCount = 1
        super.init()
    }

    /// Main thread: make the task and hand it to the queue, which records it
    /// and resumes it.
    @MainActor func start(id: UInt64, _ request: URLRequest, noStore: Bool, progress: Bool,
                          observing token: ObservedEffect? = nil, counting work: RequestWork? = nil) -> URLSessionTask {
        live = true
        let task = session.dataTask(with: request)
        #if HOST_TEST
        let suspended = startsSuspended
        #endif
        queue.addOperation {
            self.transfers[task.taskIdentifier] = Transfer(id: id, noStore: noStore, progress: progress, observing: token, counting: work)
            #if HOST_TEST
            if suspended { return }
            #endif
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
        let result = transfer.timing?.finish(payload.first == 1 ? .ok : .failed)
        MainActorFIFO.shared.post { [work = transfer.work] in
            work?.count(.mainWake)
            if let result { self.measured(id, task, result) }
            self.finished(id, task, payload)
        }
    }

    private func report(_ transfer: Transfer, _ task: URLSessionTask, direction: UInt8, done: UInt64, total: UInt64?) {
        guard transfer.progress else { return }
        let payload = httpProgress(direction: direction, done: done, total: total)
        let id = transfer.id
        transfer.timing?.token.requestCapture?.record(.progressHttpPosted)
        MainActorFIFO.shared.post { [work = transfer.work] in
            work?.count(.mainWake)
            self.progressed(id, task, payload)
        }
    }

    // MARK: URLSession delegate (on `queue`)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = transfers[dataTask.taskIdentifier], transfer.failure == nil else { completionHandler(.cancel); return }
        if response.expectedContentLength > Int64(maxHttpBodyBytes) {
            transfer.failure = HttpFailure(tooLarge).payload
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
            transfer.failure = HttpFailure(tooLarge).payload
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

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let transfer = transfers[task.taskIdentifier], transfer.failure == nil else { completionHandler(nil); return }
        let decision = task.originalRequest?.url.map { grants.redirect(from: $0, to: request.url) }
        switch decision ?? .deny {
        case .follow where transfer.redirects < maxHttpRedirects:
            transfer.redirects += 1
            completionHandler(request)
            return
        case .returnResponse:
            transfer.redirectResponse = response
            completionHandler(nil)
            return
        case .follow:
            transfer.failure = HttpFailure("more than \(maxHttpRedirects) redirects").payload
        case .deny:
            let destination = (request.url as NSURL?)?.absoluteString ?? "the redirect URL"
            transfer.failure = ServicePolicy.httpDenied(destination)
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
            deliver(transfer, task, failure)
        } else if let error {
            // A cancelled task's completion is delivered like any other; the
            // main thread drops it, since CANCEL untracked it first.
            deliver(transfer, task, HttpFailure(error.localizedDescription).payload)
        } else if let response = transfer.redirectResponse ?? (task.response as? HTTPURLResponse) {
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
