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

    static func requestBody(_ url: String) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, "GET")
        Wire.putStr(&body, url)
        Wire.putU32(&body, 0)
        Wire.putStr(&body, "")
        Wire.putU32(&body, 0)
        body += [1, 1]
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
        throws -> (proposed: URLRequest, followed: [URLRequest?], payload: [UInt8]) {
        let initial = try url("https://\(initialHost)/start")
        let transport = HttpTransport(grants: try table())
        transport.configuration = SilentServer.configuration
        defer { transport.invalidate() }
        let task = try require(transport.start(id: 42, URLRequest(url: initial),
                                               noStore: false, progress: nil) as? URLSessionDataTask,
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
        var finished: [(UInt64, URLSessionTask, [UInt8])] = []
        transport.finished = { id, task, payload, _ in finished.append((id, task, payload)) }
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
                let expected = denied.enumerated().map { index, url in
                    let reason = "\(url) is not an origin this app grants in Grants.http"
                    return ServiceTableTests.Frame(id: UInt64(index + 1),
                        bytes: Wire.serviceAnswer(tag: 253, Array(reason.utf8), handleCount: 0, last: true))
                }
                try check(ServiceTableTests.received == expected && host.request(4) != nil,
                          "Denied HTTP requests did not deliver the expected final reasons.")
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
        Case("HttpGrantTests.malformedInitialURLKeepsItsNetworkFailure") {
            try ServiceTableTests.recording(services(), grants: table()) { host in
                host.drive(SpecSteps("roc-spec 1"))
                let work = try require(host.requests.specWork, "A spec counts no work.")
                host.apply([0] + effect(5, "relative/path"), layout: false)
                try check(host.held?.issued.map(\.stateName) == ["denied"], "A malformed URL was held as a runnable request.")
                try check(ServiceTableTests.received.isEmpty, "A malformed URL answered synchronously.")
                try MainLoop.wait { ServiceTableTests.received.count == 1 }
                let reason = Array("not an absolute http(s) URL: relative/path".utf8)
                let wanted = Wire.serviceAnswer(tag: 2, reason, handleCount: 0, last: true)
                try check(ServiceTableTests.received == [.init(id: 5, bytes: wanted)], "The malformed URL changed its Network failure.")
                try check(work.read().mainWake == 1, "A refusal is not one wake.")
            }
        },
        Case("HttpGrantTests.sameOriginRedirectFollowsUpToLimit") {
            let target = try url("https://EXAMPLE.TEST.:443/redirected")
            let result = try redirect(to: target, attempts: maxHttpRedirects + 1)
            var next = result.proposed
            next.url = try url("https://EXAMPLE.TEST:443/redirected")
            try check(result.followed == Array(repeating: next, count: maxHttpRedirects) + [nil],
                      "Same-origin redirects must follow the existing hop limit, to a name without its last dot.")
            try check(result.payload == [2] + Array("more than 20 redirects".utf8),
                      "The redirect limit returned the wrong failure.")
        },
        Case("HttpGrantTests.grantedDifferentOriginReturnsRedirectResponse") {
            let target = try url("https://other.test/hop")
            let result = try redirect(to: target, responseBody: Data("original response".utf8))
            try check(result.followed == [nil], "The proposed request exposed headers to a different origin.")
            var payload = Reader(result.payload)
            let tag = payload.u8()
            let status = payload.u16()
            let headers = payload.u32()
            try check(tag == 1 && status == 302 && headers == 1, "The original redirect status and headers were lost.")
            let name = payload.str()
            let location = payload.str()
            let body = String(decoding: payload.raw(payload.remaining), as: UTF8.self)
            try check(name == "location" && location == target.absoluteString && body == "original response",
                      "The original redirect headers or body were lost.")
        },
        Case("HttpGrantTests.unsafeRedirectsReturnGrantDenial") {
            for text in ["https://ungranted.test/", "https://user@example.test/", "ftp://example.test/", nil] {
                let target = try text.map(url)
                let result = try redirect(to: target)
                try check(result.followed == [nil], "An inadmissible redirect was followed.")
                let reason = "\(text ?? "the redirect URL") is not an origin this app grants in Grants.http"
                try check(result.payload == [253] + Array(reason.utf8), "An inadmissible redirect did not answer its grant denial.")
            }
        },
    ]
}
