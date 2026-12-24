import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostHttp
@testable import HostTestSupport
@testable import RocHost
import Synchronization

@MainActor
enum HttpGrantTests {
    private static let initialHost = "example.test"
    private static let secondHost = "other.test"

    static func services() -> ServiceRegistry {
        var registry = ServiceRegistry()
        registry.register(teardownOrder: 1, HttpService.init)
        return registry
    }

    static func table() throws -> GrantTable {
        try GrantTable.decode(HttpOriginTests.response([.http], origins: [
            (true, initialHost, 443),
            (true, secondHost, 443),
        ]))
    }

    static func requestBody(_ url: String, method: String = "GET", headers: [(String, String)] = [], maxBytes: UInt64 = 1 << 20) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, method)
        Wire.putStr(&body, url)
        Wire.putU32(&body, UInt32(headers.count))
        for (name, value) in headers { Wire.putStr(&body, name); Wire.putStr(&body, value) }
        Wire.putStr(&body, "")
        Wire.putU32(&body, 0)
        body += [1, 1]
        Wire.putU64(&body, maxBytes)
        return body
    }

    private static func effect(_ id: UInt64, _ url: String) -> [UInt8] {
        ServiceTableTests.effect(id, kind: 1, body: requestBody(url))
    }

    private static func url(_ text: String) throws -> URL {
        try require(URL(string: text), "Foundation refused \(text)")
    }

    /// The actual transport owns a task that nothing answers. Its serial delegate
    /// queue gets controlled redirect, body and completion callbacks.
    private static func redirect(to target: URL?, attempts: Int = 1, responseBody: Data = Data())
        throws -> (proposed: URLRequest, followed: [URLRequest?], result: HttpResult) {
        let initial = try url("https://\(initialHost)/start")
        let transport = HttpTransport(grants: try table())
        transport.configuration = SilentServer.configuration
        defer { transport.invalidate() }
        let task = try require(transport.start(id: 42, URLRequest(url: initial),
                                               noStore: false, maxBytes: 1 << 20, bodyLength: 0, progress: nil) as? URLSessionDataTask,
                               "The HTTP transport did not create a data task.")
        let response = try require(
            HTTPURLResponse(url: initial, statusCode: 302, httpVersion: "HTTP/1.1",
                            headerFields: ["Location": target?.absoluteString ?? ""]),
            "Could not create the redirect response.")
        let session = URLSession.shared
        var proposed = URLRequest(url: initial)
        proposed.url = target
        proposed.setValue("Bearer initial-origin", forHTTPHeaderField: "Authorization")
        let request = proposed
        let decisions = Mutex<[URLRequest?]>([])
        var finished: [(UInt64, URLSessionTask, HttpResult)] = []
        transport.finished = { id, task, result, _ in finished.append((id, task, result)) }
        transport.queue.waitUntilAllOperationsAreFinished()
        transport.queue.addOperation {
            for _ in 0..<attempts {
                transport.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request) { next in
                    decisions.withLock { $0.append(next) }
                }
            }
            if !responseBody.isEmpty {
                transport.urlSession(session, dataTask: task, didReceive: responseBody)
            }
            transport.urlSession(session, task: task, didCompleteWithError: nil)
        }
        transport.queue.waitUntilAllOperationsAreFinished()
        try MainLoop.wait { !finished.isEmpty }
        try check(finished.count == 1 && finished[0].0 == 42 && finished[0].1 === task,
                  "The delegate did not finish only the tracked task.")
        return (proposed, decisions.withLock { $0 }, finished[0].2)
    }

    static let cases: [Case] = [
        Case("HttpGrantTests.initialChecksBeforeHolding") {
            try ServiceTableTests.recording(services(), grants: table()) { host in
                host.drive(SpecSteps("roc-spec 1"))
                let denied = ["https://ungranted.test/resource", "https://user@example.test/", "https://%65xample.test/"]
                for (index, url) in denied.enumerated() {
                    host.apply([0] + effect(UInt64(index + 1), url), layout: false)
                }
                host.apply([0] + effect(4, "HTTPS://EXAMPLE.TEST.:443/allowed"), layout: false)

                let held = try require(host.held, "The spec did not get a ledger.")
                try check(held.issued.map(\.stateName) == ["denied", "denied", "denied", "pending"],
                          "Origin checking did not precede holding or changed effect numbering.")
                try check(ServiceTableTests.received.isEmpty, "An origin denial answered synchronously.")
                let handler = try require(host.serviceTable[1] as? HttpService, "The host has no HTTP handler.")
                try check(handler.flights.isEmpty, "A refused or held request started a transfer.")
                try MainLoop.wait { ServiceTableTests.received.count == 3 }
                let expected = denied.indices.map { index in
                    ServiceTableTests.Frame(id: UInt64(index + 1), bytes: Wire.serviceAnswer(tag: 253, [], handleCount: 0, last: true))
                }
                try check(ServiceTableTests.received == expected && host.request(4) != nil,
                          "Denied HTTP requests did not hear so.")
            }
        },
        Case("HttpGrantTests.aNameLosesItsLastDot") {
            for (asked, sent) in [
                ("http://printer.example./status?a=b.#c.", "http://printer.example/status?a=b.#c."),
                ("http://Printer.example.:8080", "http://Printer.example:8080"), ("http://printer.example.?q", "http://printer.example?q"),
                ("http://printer.example.", "http://printer.example"), ("http://printer.example/a.", "http://printer.example/a."),
                ("http://me.:word@printer.example.:80/", "http://me.:word@printer.example:80/"),
            ] {
                var reader = Reader(requestBody(asked))
                let request = HttpRequest(&reader, progressMS: 0).urlRequest()
                try check(request?.url?.absoluteString == sent, "\(asked) became \(request?.url?.absoluteString ?? "nothing").")
            }
        },
        Case("HttpGrantTests.cancelledDenialAnswersNothing") {
            try ServiceTableTests.recording(services(), grants: table()) { host in
                host.drive(SpecSteps("roc-spec 1"))
                let id: UInt64 = 11
                host.apply([0] + effect(10, "https://ungranted.test/")
                           + ServiceTableTests.cancel(10) + effect(id, "https://example.test/"), layout: false)
                let current = try require(host.request(id), "The later request was not registered.")
                var drained = false
                host.post { drained = true }
                try MainLoop.wait { drained }
                try check(ServiceTableTests.received.isEmpty && host.request(id) == current,
                          "A cancelled denial reached the page.")
                try check(host.held?.issued.map(\.stateName) == ["denied", "pending"],
                          "The cancelled denial changed the held request numbering.")
            }
        },
        Case("HttpGrantTests.whatCantBeSentIsRefusedBeforeHolding") {
            try ServiceTableTests.recording(services(), grants: table()) { host in
                host.drive(SpecSteps("roc-spec 1"))
                let work = try require(host.requests.specWork, "A spec counts no work.")
                host.apply([0] + effect(5, "relative/path"), layout: false)
                let smuggled = requestBody("https://example.test/", headers: [("Accept", "*/*"), ("X", "a\r\nY: b")])
                host.apply([0] + ServiceTableTests.effect(6, kind: 1, body: smuggled), layout: false)
                try check(host.held?.issued.map(\.stateName) == ["denied", "denied"], "A request that can't be sent was held as one that can.")
                try check(ServiceTableTests.received.isEmpty, "A refusal answered synchronously.")
                try MainLoop.wait { ServiceTableTests.received.count == 2 }
                let wanted: [HttpFailure] = [.invalidUrl, .refusedHeader(name: "X")]
                let frames = wanted.enumerated().map { index, failure in
                    ServiceTableTests.Frame(id: UInt64(5 + index), bytes: Wire.serviceAnswer(tag: 2, Array(failure.payload.dropFirst()), handleCount: 0, last: true))
                }
                try check(ServiceTableTests.received == frames, "The wrong refusals: \(ServiceTableTests.received).")
                try check(work.read().mainWake == 2, "A refusal is not one wake.")
            }
        },
        Case("HttpGrantTests.sameOriginRedirectFollowsUpToLimit") {
            let target = try url("https://EXAMPLE.TEST.:443/redirected")
            let result = try redirect(to: target, attempts: maxHttpRedirects + 1)
            var next = result.proposed
            next.url = try url("https://EXAMPLE.TEST:443/redirected")
            try check(result.followed == Array(repeating: next, count: maxHttpRedirects) + [nil],
                      "Same-origin redirects must follow the existing hop limit, to a name without its last dot.")
            guard case .failed(.tooManyRedirects) = result.result else { throw CheckFailure(message: "The redirect limit returned \(result.result.summary).", file: #filePath, line: #line) }
        },
        Case("HttpGrantTests.grantedDifferentOriginReturnsRedirectResponse") {
            let target = try url("https://other.test/hop")
            let result = try redirect(to: target, responseBody: Data("original response".utf8))
            try check(result.followed == [nil], "The proposed request exposed headers to a different origin.")
            guard case .answered(let head, let file) = result.result else { throw CheckFailure(message: "The redirect gave no response.", file: #filePath, line: #line) }
            try check(head == HttpHead(status: 302, headers: ["Location": target.absoluteString]), "The original redirect status and headers were lost.")
            var body = [UInt8](repeating: 0, count: Int(file.size))
            let read = body.withUnsafeMutableBytes { file.fill($0, from: 0) }
            try check(read && body == Array("original response".utf8), "The original redirect body was lost.")
        },
        Case("HttpGrantTests.unsafeRedirectsReturnGrantDenial") {
            for text in ["https://ungranted.test/", "https://user@example.test/", "ftp://example.test/", nil] {
                let target = try text.map(url)
                let result = try redirect(to: target)
                try check(result.followed == [nil], "An inadmissible redirect was followed.")
                guard case .failed(.notGranted) = result.result else { throw CheckFailure(message: "An inadmissible redirect did not answer its denial.", file: #filePath, line: #line) }
            }
        },
    ]
}
