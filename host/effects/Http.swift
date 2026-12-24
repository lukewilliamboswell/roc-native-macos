// HTTP requests (service kind 1, and 12 for one that sends a file), performed off the main thread by URLSession.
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
//   the hand-over), and the queue hands a finished result (`HttpResult`) back
//   through the main-actor FIFO. How far a transfer has come passes through its
//   `ProgressSlot`.
// - The queue writes each piece of a body to a temporary file as it comes, so
//   its bytes never reach the page. The file goes with the last holder of its
//   entry, and with a transfer that nobody waits for.
// - On the main thread a result enters Roc only if its id is still tracked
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

/// Fetch's redirect limit.
let maxHttpRedirects = 20

/// How far one transfer has come, for a request that listens.
final class HttpProgress: Sendable {
    let slot = ProgressSlot()
}

// MARK: - What a transfer brings

/// How a request ends.
enum HttpResult: Sendable {
    case failed(HttpFailure)
    case answered(HttpHead, FileEntry)

    var summary: String {
        switch self {
        case .failed(let failure): String(describing: failure)
        case .answered(let head, let file): "\(Int(head.status)), \(file.size) bytes"
        }
    }
}

/// The answer's status and headers.
struct HttpHead: Equatable, Sendable {
    let status: UInt16
    /// The names are in lower case and sorted, as Fetch's `Headers` gives them.
    let headers: [[String]]

    init(status: Int, headers: [String: String]) {
        self.status = UInt16(clamping: status)
        self.headers = headers.map { [$0.key.lowercased(), $0.value] }.sorted { $0[0] < $1[0] }
    }

    /// `status:u16 n:u32 (name:str value:str)*`
    var bytes: [UInt8] {
        var bytes: [UInt8] = []
        Wire.putU16(&bytes, status)
        Wire.putU32(&bytes, UInt32(headers.count))
        for text in headers.joined() { Wire.putStr(&bytes, text) }
        return bytes
    }

    /// The media type, without parameters such as the charset.
    var mime: String {
        let type = headers.first { $0[0] == "content-type" }?[1].split(separator: ";").first ?? ""
        return String(type).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// What the body's file is called: the last part of the address's path, if a file can
    /// have that name.
    static func fileName(of url: URL?) -> String {
        let last = url?.path(percentEncoded: true).utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).last
        let name = last.flatMap { String(decoding: $0, as: UTF8.self).removingPercentEncoding } ?? ""
        if ["", ".", ".."].contains(name) || name.utf8.contains(where: { [0, UInt8(ascii: "/"), UInt8(ascii: ":")].contains($0) }) { return "download" }
        var short = ""
        for character in name {
            if short.utf8.count + String(character).utf8.count > 255 { break }
            short.append(character)
        }
        return short
    }
}

/// The body of one answer, which goes into a temporary file as it comes.
final class HttpBody {
    private let most: UInt64
    private(set) var count: UInt64 = 0
    /// It is made for the first byte, or at the end of a body without one.
    private var file: (temp: TempFile, stream: UnsafeMutablePointer<FILE>)?

    /// `most` is the request's `max_bytes`.
    init(most: UInt64) { self.most = most }

    deinit { if let file { fclose(file.stream) } }

    /// Whether the body can still be right when it has this length.
    func fits(_ length: UInt64) throws(HttpFailure) { if length > most { throw .tooLarge } }

    func append(_ data: Data) throws(HttpFailure) {
        try fits(count + UInt64(data.count))
        let stream = try open()
        let written = data.withUnsafeBytes { fwrite($0.baseAddress, 1, $0.count, stream) }
        guard written == data.count else { throw HttpFailure(errno: __error().pointee) }
        count += UInt64(data.count)
    }

    private func open() throws(HttpFailure) -> UnsafeMutablePointer<FILE> {
        if let file { return file.stream }
        do {
            let (temp, stream) = try TempFile.create()
            let opened = stream.assumingMemoryBound(to: FILE.self)
            file = (temp, opened)
            return opened
        } catch { throw HttpFailure(errno: error.code) }
    }

    func finish(name: String, mime: String) throws(HttpFailure) -> FileEntry {
        _ = try open()
        guard let (temp, stream) = file else { throw .diskFull }
        file = nil
        guard fclose(stream) == 0 else { throw HttpFailure(errno: __error().pointee) }
        switch FileEntry.opening(temp, name: name, mime: mime) {
        case .opened(let entry): return entry
        case .noDescriptor: throw .tooManyHandles
        case .notAFile: throw HttpFailure(errno: EIO)
        }
    }
}

// MARK: - The transfer queue's side

/// The URLSession delegate's transfer table belongs to its serial queue.
/// Session setup and delivery callbacks belong to the main actor.
final class HttpTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// What the queue keeps for one task: plain data, owned by the queue.
    final class Transfer {
        let id: UInt64
        let noStore: Bool
        let progress: HttpProgress?
        let timing: EffectJob?
        let work: RequestWork?
        let body: HttpBody
        /// The copy that the request sends. URLSession has only its path.
        let sent: TempFile?
        /// How long the body of the request is.
        let bodyLength: UInt64
        /// How much of the request's body URLSession last said that it sent.
        var reported: Int64 = 0
        var redirects = 0
        var failure: HttpFailure?
        var redirectResponse: HTTPURLResponse?
        /// The length that the body must have, when the answer names one.
        var total: UInt64?
        init(id: UInt64, noStore: Bool, maxBytes: UInt64, sending sent: TempFile? = nil, bodyLength: UInt64, progress: HttpProgress?, observing token: ObservedEffect? = nil, counting work: RequestWork? = nil) {
            (self.sent, self.bodyLength) = (sent, bodyLength)
            self.work = work
            timing = token.map(EffectJob.init)
            self.id = id
            self.noStore = noStore
            body = HttpBody(most: maxBytes)
            self.progress = progress
        }
    }

    let queue: OperationQueue
    private let grants: GrantTable
    private var transfers: [Int: Transfer] = [:]
    /// How the session loads. Its first task makes it.
    @MainActor var configuration = {
        let configuration = URLSessionConfiguration.default
        // The default of 7 days for a whole transfer is less than a request's `timeout_ms` can be.
        configuration.timeoutIntervalForResource = 365 * 24 * 60 * 60
        return configuration
    }()
    @MainActor private lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    @MainActor private var live = false

    /// Called on the main thread with a result and its span, or when a
    /// transfer has the first report since the main thread last read one.
    @MainActor var finished: (UInt64, URLSessionTask, HttpResult, EffectJob.Result?) -> Void = { _, _, _, _ in }
    @MainActor var progressed: (UInt64, URLSessionTask) -> Void = { _, _ in }

    init(grants: GrantTable) {
        self.grants = grants
        queue = OperationQueue()
        queue.name = "roc-native-macos.http"
        queue.maxConcurrentOperationCount = 1
        super.init()
    }

    /// Main thread: make the task and hand it to the queue, which records it
    /// and resumes it.
    @MainActor func start(id: UInt64, _ request: URLRequest, noStore: Bool, maxBytes: UInt64, sending sent: TempFile? = nil, bodyLength: UInt64, progress: HttpProgress?,
                          observing token: ObservedEffect? = nil, counting work: RequestWork? = nil) -> URLSessionTask {
        live = true
        let task = sent.map { session.uploadTask(with: request, fromFile: URL(fileURLWithPath: $0.path)) } ?? session.dataTask(with: request)
        queue.addOperation {
            self.transfers[task.taskIdentifier] = Transfer(id: id, noStore: noStore, maxBytes: maxBytes, sending: sent, bodyLength: bodyLength, progress: progress, observing: token, counting: work)
            task.resume()
        }
        return task
    }

    /// Main thread, at teardown.
    @MainActor func invalidate() {
        if live { session.invalidateAndCancel() }
    }

    private func deliver(_ transfer: Transfer, _ task: URLSessionTask, _ result: HttpResult) {
        let id = transfer.id
        let ended: ObserveOutcome = switch result {
        case .answered: .ok
        case .failed(let failure): failure.outcome
        }
        let span = transfer.timing?.finish(ended)
        MainActorFIFO.shared.post { [work = transfer.work] in
            work?.count(.mainWake)
            self.finished(id, task, result, span)
        }
    }

    private func report(_ transfer: Transfer, _ task: URLSessionTask, _ direction: ProgressReport.Direction, done: UInt64, total: UInt64?) {
        guard let progress = transfer.progress, progress.slot.put(ProgressReport(direction, done: done, total: total)) == .first else { return }
        let id = transfer.id
        transfer.timing?.token.requestCapture?.record(.progressPosted)
        MainActorFIFO.shared.post { [work = transfer.work] in
            work?.count(.mainWake)
            self.progressed(id, task)
        }
    }

    // MARK: URLSession delegate (on `queue`)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = transfers[dataTask.taskIdentifier], transfer.failure == nil else { completionHandler(.cancel); return }
        if let length = Self.bodyLength(response, to: dataTask.currentRequest?.httpMethod) {
            do { try transfer.body.fits(length) } catch {
                transfer.failure = error
                return completionHandler(.cancel)
            }
            transfer.total = length
        }
        completionHandler(.allow)
    }

    /// How long the body will be. Nil when the answer doesn't say, when it names the length of
    /// packed bytes, and when that is the length of a body that doesn't come (RFC 9110, 8.6).
    private static func bodyLength(_ response: URLResponse, to method: String?) -> UInt64? {
        guard let http = response as? HTTPURLResponse, http.value(forHTTPHeaderField: "Content-Encoding") == nil,
              method != "HEAD", http.statusCode >= 200, http.statusCode != 204, http.statusCode != 304 else { return nil }
        return UInt64(exactly: http.expectedContentLength)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = transfers[dataTask.taskIdentifier], transfer.failure == nil else { return }
        do { try transfer.body.append(data) } catch {
            transfer.failure = error
            return dataTask.cancel()
        }
        report(transfer, dataTask, .receiving, done: transfer.body.count, total: transfer.total)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let transfer = transfers[task.taskIdentifier] else { return }
        transfer.reported = totalBytesSent
        report(transfer, task, .sending, done: UInt64(max(0, totalBytesSent)), total: totalBytesExpectedToSend >= 0 ? UInt64(totalBytesExpectedToSend) : nil)
    }

    /// URLSession can end a task without a word of the last bytes it sent, or of any. The
    /// metrics come before the end and have the count. Over HTTP/2 and later it includes the
    /// frames, so it can't say that the body is whole. A report of the answer is newer.
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let transfer = transfers[task.taskIdentifier], transfer.progress != nil, transfer.body.count == 0,
              let last = metrics.transactionMetrics.last, last.networkProtocolName?.hasPrefix("http/1.") == true,
              last.countOfRequestBodyBytesSent > transfer.reported else { return }
        report(transfer, task, .sending, done: UInt64(last.countOfRequestBodyBytesSent), total: transfer.bodyLength)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let transfer = transfers[task.taskIdentifier], transfer.failure == nil else { completionHandler(nil); return }
        let decision = task.originalRequest?.url.map { grants.redirect(from: $0, to: request.url) }
        switch decision ?? .deny {
        case .follow where transfer.redirects < maxHttpRedirects:
            transfer.redirects += 1
            var next = request
            next.url = request.url?.withoutLastDot
            completionHandler(next)
            return
        case .returnResponse:
            transfer.redirectResponse = response
            completionHandler(nil)
            return
        case .follow:
            transfer.failure = .tooManyRedirects
        case .deny:
            transfer.failure = .notGranted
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
            deliver(transfer, task, .failed(failure))
        } else if let error {
            // A cancelled task's completion is delivered like any other; the
            // main thread drops it, since CANCEL untracked it first.
            deliver(transfer, task, .failed(HttpFailure(error)))
        } else if let total = transfer.total, transfer.body.count != total {
            deliver(transfer, task, .failed(.connectionLost))
        } else if let response = transfer.redirectResponse ?? (task.response as? HTTPURLResponse) {
            var headers: [String: String] = [:]
            for (name, value) in response.allHeaderFields { headers[String(describing: name)] = String(describing: value) }
            deliver(transfer, task, HttpResult(HttpHead(status: response.statusCode, headers: headers), transfer.body, from: response.url))
        } else {
            deliver(transfer, task, .failed(.unavailable(domain: NSURLErrorDomain, code: Int64(NSURLErrorBadServerResponse))))
        }
    }
}

extension HttpResult {
    /// The body is whole, and its file gets its name.
    init(_ head: HttpHead, _ body: HttpBody, from url: URL?) {
        do { self = .answered(head, try body.finish(name: HttpHead.fileName(of: url), mime: head.mime)) } catch { self = .failed(error) }
    }
}
