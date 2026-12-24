import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostHttp
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum HttpServiceTests {
    private final class Place: HostResource {}

    /// The files of this run.
    private static func files() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: RunFolder.current.path()))
    }

    private static func service(_ answers: [String: ScriptedServer.Answer], deliver: @escaping (ServiceRequest, UInt16, [UInt8], [UnsafeMutableRawPointer], Bool, Bool) -> Void = { _, _, _, _, _, _ in })
        throws -> (http: HttpService, requests: Requests, handles: HandleTable) {
        let requests = Requests(pending: Pending()), handles = HandleTable()
        let http = HttpService(ServiceContext(requests: requests, pageHandles: handles, grants: try HttpGrantTests.table(), deliver: deliver))
        http.transport.configuration = ScriptedServer.configuration(answers)
        return (http, requests, handles)
    }

    private static func ask(_ http: HttpService, _ requests: Requests, _ id: UInt64, _ path: String, method: String = "GET", maxBytes: UInt64 = 1 << 20) {
        requests.begin(id, kind: 1, handler: http, allowsUpdates: false)
        var body = Reader(HttpGrantTests.requestBody("https://example.test" + path, method: method, maxBytes: maxBytes))
        http.start(id: id, kind: 1, progressMS: 0, handles: [], &body)
    }

    /// The result of one transfer.
    private static func result(of path: String, _ answer: ScriptedServer.Answer, method: String = "GET", maxBytes: UInt64 = 1 << 20) throws -> HttpResult {
        let (http, requests, _) = try service([path.removingPercentEncoding ?? path: answer])
        defer { http.teardown(); requests.teardown() }
        var results: [HttpResult] = []
        http.transport.finished = { _, _, result, _ in results.append(result) }
        ask(http, requests, 1, path, method: method, maxBytes: maxBytes)
        try MainLoop.wait { !results.isEmpty }
        return results[0]
    }

    /// The result of a transfer from a server that writes these bytes and closes the connection.
    private static func result(ofBytes bytes: [UInt8], maxBytes: UInt64 = 1 << 20) throws -> HttpResult {
        let listener = Listener()
        defer { listener.close() }
        Thread.detachNewThread {
            // URLSession can ask again when a connection ends early.
            while let peer = listener.accept() {
                var asked: [UInt8] = []
                while !asked.suffix(4).elementsEqual([13, 10, 13, 10]), case let byte = peer.read(1), !byte.isEmpty { asked += byte }
                peer.write(bytes)
                peer.close()
            }
        }
        let grants = try GrantTable.decode(HttpOriginTests.response([.http], origins: [(false, "127.0.0.1", listener.port)]))
        let requests = Requests(pending: Pending())
        let http = HttpService(ServiceContext(requests: requests, pageHandles: HandleTable(), grants: grants, deliver: { _, _, _, _, _, _ in }))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        http.transport.configuration = configuration
        defer { http.teardown(); requests.teardown() }
        var results: [HttpResult] = []
        http.transport.finished = { _, _, result, _ in results.append(result) }
        requests.begin(1, kind: 1, handler: http, allowsUpdates: false)
        var body = Reader(HttpGrantTests.requestBody("http://127.0.0.1:\(listener.port)/a", maxBytes: maxBytes))
        http.start(id: 1, kind: 1, progressMS: 0, handles: [], &body)
        try MainLoop.wait { !results.isEmpty }
        return results[0]
    }

    private static func bytes(_ head: String, _ body: [UInt8]) -> [UInt8] {
        Array("HTTP/1.1 \(head)\r\n\r\n".utf8) + body
    }

    private static func fails(_ result: HttpResult, _ expected: HttpFailure) -> Bool {
        if case .failed(let failure) = result { failure == expected } else { false }
    }

    static let cases: [Case] = [
        Case("HttpServiceTests.ignoresCompletionAfterTeardown") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            var answers = 0
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), grants: try HttpGrantTests.table(),
                                         deliver: { _, _, _, _, _, _ in answers += 1 })
            let http = HttpService(context)
            http.transport.configuration = SilentServer.configuration
            requests.begin(2, kind: 1, handler: http, allowsUpdates: true)
            var body = Reader(HttpGrantTests.requestBody("https://example.test/"))
            http.start(id: 2, kind: 1, progressMS: 16, handles: [], &body)
            let flight = try require(http.flights[2], "The admitted request did not create a transfer.")
            try check(pending.requests == 0, "An HTTP transfer counted as await-work.")
            requests.teardown()
            http.teardown()
            http.hasProgress(id: 2, task: flight.task)
            http.finishHttp(id: 2, task: flight.task, .failed(.connectionLost))
            try check(answers == 0 && http.flights.isEmpty && requests[2] == nil,
                      "A retired transfer remained live or reached its answer.")
        },
        Case("HttpServiceTests.aBodyGoesToAFile", process: .own) {
            let pieces: [[UInt8]] = [Array("one ".utf8), [0, 255], [UInt8](repeating: 7, count: 100_000)]
            let answer = ScriptedServer.Answer(status: 404, headers: ["X-B": "2", "Content-Type": "Text/Plain; charset=utf-8"], pieces: pieces)
            var file: FileEntry?
            try autoreleasepool {
                guard case .answered(let head, let entry) = try result(of: "/a/caf%C3%A9.txt", answer) else { throw CheckFailure(message: "No response.", file: #filePath, line: #line) }
                try check(head == HttpHead(status: 404, headers: ["content-type": "Text/Plain; charset=utf-8", "x-b": "2"]), "The head is \(head).")
                file = entry
            }
            let entry = try require(file, "No file.")
            var bytes = [UInt8](repeating: 0, count: Int(entry.size))
            let read = bytes.withUnsafeMutableBytes { entry.fill($0, from: 0) }
            try check(read && bytes == Array(pieces.joined()), "The file has other bytes than the answer.")
            try check(entry.name == "café.txt" && entry.mime == "text/plain" && entry.isTemporary, "The file is \(entry.name), \(entry.mime).")
            try check(try files().count == 1, "The body is not one file: \(try files()).")
        },
        Case("HttpServiceTests.namesOfFiles") {
            let long = String(repeating: "é", count: 200)
            for (address, name) in [("https://a.test/x/y.json?z=1/2", "y.json"), ("https://a.test", "download"), ("https://a.test/x/", "download"),
                                    ("https://a.test/%2E%2E", "download"), ("https://a.test/a%2Fb", "download"), ("https://a.test/a:b", "download"),
                                    ("https://a.test/a%00b", "download"), ("https://a.test/%FF", "download"),
                                    ("https://a.test/" + (long.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""), String(long.prefix(127)))] {
                try check(HttpHead.fileName(of: URL(string: address)) == name, "\(address) names \(HttpHead.fileName(of: URL(string: address))).")
            }
        },
        Case("HttpServiceTests.theLongestBody", process: .own) {
            let five: [[UInt8]] = [[UInt8](repeating: 1, count: 3), [1, 1]]
            guard case .answered(_, let whole) = try result(of: "/a", .init(pieces: five), maxBytes: 5), whole.size == 5 else { throw CheckFailure(message: "A body of just the most bytes was refused.", file: #filePath, line: #line) }
            try check(fails(try result(of: "/a", .init(pieces: five), maxBytes: 4), .tooLarge), "A body without a length passed its bound.")
            try check(fails(try result(of: "/a", .init(headers: ["Content-Length": "90000"], pieces: [[UInt8](repeating: 1, count: 50_000)], end: nil), maxBytes: 80_000), .tooLarge), "The host waited for a body that is too long.")
            guard case .answered(_, let empty) = try result(of: "/a", .init(headers: ["Content-Length": "5000"]), method: "HEAD", maxBytes: 4), empty.size == 0 else {
                throw CheckFailure(message: "The answer to HEAD was judged by a body that does not come.", file: #filePath, line: #line)
            }
            try check(fails(try result(of: "/a", .init(pieces: five, end: .failure(URLError(.networkConnectionLost)))), .connectionLost), "A body that broke off has another reason.")
            try check(fails(try result(of: "/a", .init(headers: ["Content-Length": "6"], pieces: five)), .connectionLost), "A body that is shorter than its length passed as whole.")
            try check(try files().count == 2, "A failure left its file: \(try files()).")
        },
        Case("HttpServiceTests.anAnswerThatEndsEarlyHasNoFile", process: .own) {
            let fifty = [UInt8](repeating: 46, count: 50), chunk = Array("32\r\n".utf8) + fifty + [13, 10]
            // "one two three ", 40 times.
            let packed: [UInt8] = [31, 139, 8, 0, 0, 0, 0, 0, 0, 255, 203, 207, 75, 85, 40, 41, 207, 87, 40, 201, 40, 74, 77, 85, 200, 31, 229, 141, 242, 240, 242, 0, 225, 134, 62, 230, 48, 2, 0, 0]
            let zipped = "200 OK\r\nContent-Encoding: gzip\r\nContent-Length: "
            let cut = Array(packed.prefix(20))
            let early: [(String, [UInt8])] = [
                ("a length", bytes("200 OK\r\nContent-Length: 100", fifty)),
                ("a chunk", bytes("200 OK\r\nTransfer-Encoding: chunked", Array(chunk.prefix(30)))),
                ("packed bytes", bytes(zipped + "\(packed.count)", cut)),
            ]
            var wrong: [String] = []
            for (what, answer) in early {
                try autoreleasepool {
                    let ended = try result(ofBytes: answer)
                    if !fails(ended, .connectionLost) { wrong.append("\(what): \(ended.summary)") }
                }
                try MainLoop.wait { (try? files().isEmpty) == true }
            }
            try check(wrong.isEmpty, "Short answers became \(wrong).")
            let whole: [(String, [UInt8], UInt64)] = [
                ("a length", bytes("200 OK\r\nContent-Length: 50", fifty), 50),
                ("chunks", bytes("200 OK\r\nTransfer-Encoding: chunked", chunk + Array("0\r\n\r\n".utf8)), 50),
                ("no length", bytes("200 OK\r\nConnection: close", fifty), 50),
                ("packed bytes", bytes(zipped + "\(packed.count)", packed), 560),
                ("304", bytes("304 Not Modified\r\nContent-Length: 5000", []), 0),
                ("204", bytes("204 No Content\r\nContent-Length: 5000", []), 0),
            ]
            for (what, answer, size) in whole {
                let ended = try result(ofBytes: answer, maxBytes: 600)
                guard case .answered(_, let file) = ended, file.size == size else {
                    throw CheckFailure(message: "A whole answer with \(what) became \(ended.summary).", file: #filePath, line: #line)
                }
            }
        },
        Case("HttpServiceTests.aDiskThatRefusesTheBody", process: .own) {
            signal(SIGXFSZ, SIG_IGN)
            var limit = rlimit()
            getrlimit(RLIMIT_FSIZE, &limit)
            limit.rlim_cur = 100_000
            try check(setrlimit(RLIMIT_FSIZE, &limit) == 0, "The limit was not set.")
            let ended = try result(of: "/a", .init(pieces: [[UInt8](repeating: 1, count: 200_000)]))
            try check(fails(ended, .unavailable(domain: NSPOSIXErrorDomain, code: Int64(EFBIG))), "The disk's refusal became \(ended.summary).")
            try check(try files().isEmpty, "The refused body left its file.")
        },
        Case("HttpServiceTests.noFileOutlivesItsRequest", process: .own) {
            let ways: [(String, (HttpService, Requests) -> Void)] = [
                ("cancel", { http, _ in _ = http.cancel(3) }), ("timeout", { http, _ in http.expireHttp(id: 3) }),
                ("reload", { http, requests in requests.teardown(); http.teardown() }),
            ]
            for (way, end) in ways {
                let (http, requests, _) = try service(["/half": .init(pieces: [[UInt8](repeating: 1, count: 50_000)], end: nil)])
                ask(http, requests, 3, "/half")
                try MainLoop.wait { (try? files().count) == 1 }
                end(http, requests)
                try MainLoop.wait { (try? files().isEmpty) == true }
                try check(http.flights.isEmpty, "The transfer goes on after a \(way).")
                requests.teardown(); http.teardown()
            }
        },
        Case("HttpServiceTests.thePageHoldsTheOnlyHandle", process: .own) {
            var answers: [(tag: UInt16, body: [UInt8], handles: [UnsafeMutableRawPointer])] = []
            let (http, requests, handles) = try service(["/a": .init(pieces: [[1, 2]])]) { _, tag, body, boxes, _, _ in answers.append((tag, body, boxes)) }
            defer { requests.teardown(); http.teardown() }
            ask(http, requests, 1, "/a")
            try MainLoop.wait { answers.count == 1 }
            let head: [UInt8] = [200, 0, 0, 0, 0, 0], record: [UInt8] = [2, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 97, 0, 0, 0, 0]
            try check(answers[0].tag == 21 && answers[0].body == head + record && answers[0].handles.count == 1, "The page got \(answers[0]).")
            try check(try files().count == 1 && handles.liveCount == 1, "The page has no file.")
            handles.releaseUnsent(answers[0].handles[0])
            try MainLoop.wait { (try? files().isEmpty) == true }

            var others: [UnsafeMutableRawPointer] = []
            while let other = handles.mint(Place(), as: .file) { others.append(other) }
            ask(http, requests, 2, "/a")
            try MainLoop.wait { answers.count == 2 }
            try check(answers[1].tag == 2 && answers[1].body == [13], "A page with no room got \(answers[1]).")
            try MainLoop.wait { (try? files().isEmpty) == true }
            others.forEach(handles.releaseUnsent)
        },
    ]
}
