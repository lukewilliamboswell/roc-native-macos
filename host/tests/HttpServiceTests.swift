import Foundation
import Synchronization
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

    private static func service(_ answers: [String: ScriptedServer.Answer], deliver: @escaping (ServiceRequest, UInt16, [UInt8], [UnsafeMutableRawPointer], AnswerEnd, Bool) -> Void = { _, _, _, _, _, _ in })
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

    /// A server on this Mac that reads each whole request and gives the next of `answers`.
    private final class UploadServer: Sendable {
        struct Asked: Sendable { let head: [String], body: [UInt8] }
        let listener = Listener()
        private let state: Mutex<(asked: [Asked], answers: [String])>

        /// `reads`: false for a server that answers as soon as it has the head, and goes.
        init(_ answers: [String] = ["200 OK\r\nContent-Length: 0"], reads: Bool = true) {
            state = Mutex(([], answers))
            Thread.detachNewThread { [self] in
                while let peer = listener.accept() {
                    var text: [UInt8] = []
                    while !text.suffix(4).elementsEqual([13, 10, 13, 10]), case let byte = peer.read(1), !byte.isEmpty { text += byte }
                    let head = String(decoding: text.dropLast(4), as: UTF8.self).components(separatedBy: "\r\n")
                    let length = head.first { $0.hasPrefix("Content-Length: ") }.flatMap { Int($0.dropFirst(16)) } ?? 0
                    let body = reads ? peer.read(length) : []
                    let answer = state.withLock { state in
                        state.asked.append(Asked(head: head, body: body))
                        return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
                    }
                    peer.write(Array("HTTP/1.1 \(answer)\r\nConnection: close\r\n\r\n".utf8))
                    peer.close()
                }
            }
        }

        var asked: [Asked] { state.withLock { $0.asked } }
        var url: String { "http://127.0.0.1:\(listener.port)" }
    }

    /// Asks a real URLSession to send files to `server`.
    @MainActor
    private final class Sender {
        private final class Answers { var all: [(tag: UInt16, body: [UInt8])] = [] }

        let requests = Requests(pending: Pending()), handles = HandleTable()
        let http: HttpService
        private let got = Answers()
        var answers: [(tag: UInt16, body: [UInt8])] {
            get { got.all }
            set { got.all = newValue }
        }

        init(_ servers: UploadServer...) throws {
            let ports = servers.map(\.listener.port).sorted()
            let grants = try GrantTable.decode(HttpOriginTests.response([.http], origins: ports.map { (false, "127.0.0.1", $0) }))
            // Nobody reads the file of an answer, so it goes at once.
            http = HttpService(ServiceContext(requests: requests, pageHandles: handles, grants: grants, deliver: { [got, handles] _, tag, body, boxes, _, _ in
                boxes.forEach(handles.releaseUnsent)
                got.all.append((tag, body))
            }))
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
            http.transport.configuration = configuration
        }

        /// The page lets go of the file at once, as when the turn that asks drops its cell.
        func send(_ entry: FileEntry, _ url: String, _ id: UInt64 = 1, method: String = "POST", headers: [(String, String)] = [], part: (UInt64, UInt64)? = nil, progressMS: UInt32 = 0) throws {
            let box = try require(handles.mint(entry, as: .file), "The file has no handle.")
            var body: [UInt8] = []
            Wire.putStr(&body, method)
            Wire.putStr(&body, url)
            Wire.putU32(&body, UInt32(headers.count))
            for (name, value) in headers { Wire.putStr(&body, name); Wire.putStr(&body, value) }
            Wire.putU64(&body, part?.0 ?? 0)
            Wire.putU64(&body, part?.1 ?? entry.size)
            Wire.putU32(&body, 0)
            body += [1, 1]
            Wire.putU64(&body, 1 << 20)
            requests.begin(id, kind: 12, handler: http, allowsUpdates: progressMS > 0)
            var reader = Reader(body)
            http.start(id: id, kind: 12, progressMS: progressMS, handles: [RocBoxU64.value(of: box)], &reader)
            handles.releaseUnsent(box)
        }

        func end() { http.teardown(); requests.teardown() }
    }

    private static func withFile(_ bytes: [UInt8], _ name: String = "report.csv", _ body: (URL, FileEntry) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { _ = try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        try body(url, try require(FileEntry.open(url.path).file, "The file did not open."))
    }

    /// Hold up every copy of a file while `body` runs.
    private static func whileCopiesWait(_ body: () throws -> Void) throws {
        let gate = DispatchSemaphore(value: 0), blocked = DispatchSemaphore(value: 0)
        for _ in 0..<4 {
            HttpService.freezing.add { _ in
                blocked.signal()
                gate.wait()
            }
        }
        for _ in 0..<4 { blocked.wait() }
        defer { for _ in 0..<4 { gate.signal() } }
        try body()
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
            let task = try require(flight.task, "The transfer has no task.")
            try check(pending.requests == 0, "An HTTP transfer counted as await-work.")
            requests.teardown()
            http.teardown()
            http.hasProgress(id: 2, task: task)
            http.finishHttp(id: 2, task: task, .failed(.connectionLost))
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
        Case("HttpServiceTests.theServerGetsTheFile", process: .own) {
            let content = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
            let server = UploadServer()
            defer { server.listener.close() }
            try withFile(content) { _, entry in
                let sender = try Sender(server)
                defer { sender.end() }
                let parts: [(UInt64, UInt64)] = [(0, 300_000), (1000, 5), (300_000, 0)]
                for (index, part) in parts.enumerated() {
                    let headers = index == 1 ? [("Content-Type", "text/x-part")] : []
                    try sender.send(entry, server.url + "/\(index)", UInt64(index + 1), method: "PUT", headers: headers, part: part)
                    try MainLoop.wait { sender.answers.count == index + 1 }
                    let asked = try require(server.asked.last, "Nothing came.")
                    let kind = asked.head.filter { $0.lowercased().hasPrefix("content-type:") }
                    try check(asked.head[0] == "PUT /\(index) HTTP/1.1" && asked.head.contains("Content-Length: \(part.1)"), "The head is \(asked.head).")
                    try check(kind == ["Content-Type: " + (index == 1 ? "text/x-part" : "text/csv")], "The types are \(kind).")
                    try check(asked.body == Array(content[Int(part.0)..<Int(part.0 + part.1)]), "Part \(index) has other bytes, \(asked.body.count) of them.")
                }
                try check(sender.answers.allSatisfy { $0.tag == 21 }, "The answers are \(sender.answers).")
                for (id, start, length): (UInt64, UInt64, UInt64) in [(4, 300_001, 0), (5, 1, 300_000), (6, 2, .max)] {
                    sender.answers = []
                    try sender.send(entry, server.url, id, part: (start, length))
                    try MainLoop.wait { sender.answers.count == 1 }
                    try check(sender.answers[0] == (2, [15]), "Outside the file the answer is \(sender.answers).")
                }
            }
            try check(server.asked.count == 3, "The server heard \(server.asked.count) requests.")
        },
        Case("HttpServiceTests.theReportsOfAnUpload", process: .own) {
            let server = UploadServer()
            defer { server.listener.close() }
            try withFile([UInt8](repeating: 68, count: 2 << 20)) { _, entry in
                let sender = try Sender(server)
                defer { sender.end() }
                try whileCopiesWait {
                    try sender.send(entry, server.url, progressMS: 16)
                    try MainLoop.wait { !sender.answers.isEmpty }
                    let none = ProgressReport(.sending, done: 0, total: 2 << 20).body
                    try check(sender.answers.count == 1 && sender.answers[0] == (26, none), "Before the copy the page heard \(sender.answers).")
                }
                try MainLoop.wait { sender.answers.last?.tag == 21 }
                let whole = ProgressReport(.sending, done: 2 << 20, total: 2 << 20).body
                try check(sender.answers.dropLast().allSatisfy { $0.tag == 26 } && sender.answers.contains { $0.body == whole }, "The page heard \(sender.answers).")
                // With many at once URLSession ends some without a word of what it sent.
                sender.answers = []
                for id in 2...17 { try sender.send(entry, server.url, UInt64(id), progressMS: 16) }
                try MainLoop.wait { sender.answers.count { $0.tag == 21 } == 16 }
                let heard = sender.answers.count { $0.body == whole }
                try check(heard == 16, "The page heard of \(heard) whole files.")
            }
        },
        Case("HttpServiceTests.aFileThatChanges", process: .own) {
            let server = UploadServer()
            defer { server.listener.close() }
            for (what, length) in [("longer", 9), ("shorter", 2)] {
                try withFile(Array("first".utf8)) { url, entry in
                    let sender = try Sender(server)
                    defer { sender.end() }
                    try check(truncate(url.path, off_t(length)) == 0, "The file kept its length.")
                    try sender.send(entry, server.url)
                    try MainLoop.wait { sender.answers.count == 1 }
                    try check(sender.answers[0] == (2, [15]), "A \(what) file answers \(sender.answers).")
                }
            }
            try check(server.asked.isEmpty, "The server heard of a file that changed.")
            // Once the copy is made, nothing that happens to the file reaches the server.
            let content = [UInt8](repeating: 65, count: 4 << 20)
            try withFile(content) { url, entry in
                let sender = try Sender(server)
                defer { sender.end() }
                try sender.send(entry, server.url)
                try MainLoop.wait { sender.http.flights[1]?.task != nil || !sender.answers.isEmpty }
                try check(truncate(url.path, 10) == 0, "The file was not cut.")
                try MainLoop.wait { sender.answers.count == 1 }
                try check(sender.answers[0].tag == 21 && server.asked.last?.body == content, "The server has \(server.asked.last?.body.count ?? 0) bytes.")
            }
        },
        Case("HttpServiceTests.noCopyOutlivesItsRequest", process: .own) {
            let server = UploadServer()
            defer { server.listener.close() }
            let ways: [(String, (Sender) -> Void)] = [
                ("cancel", { _ = $0.http.cancel(1) }), ("timeout", { $0.http.expireHttp(id: 1) }), ("reload", { $0.end() }),
            ]
            try withFile(Array("a file".utf8)) { _, entry in
                for (way, end) in ways {
                    let sender = try Sender(server)
                    defer { sender.end() }
                    try whileCopiesWait {
                        try sender.send(entry, server.url)
                        end(sender)
                    }
                    let last = DispatchSemaphore(value: 0)
                    HttpService.freezing.add { _ in last.signal() }
                    last.wait()
                    try MainLoop.wait { (try? files().isEmpty) == true }
                    try check(sender.http.flights.isEmpty && server.asked.isEmpty, "After a \(way) the server heard \(server.asked.count) requests.")
                }
                // While it is sent, and once it is answered.
                for (way, end) in ways + [("answer", { _ in })] {
                    let heard = UploadServer()
                    defer { heard.listener.close() }
                    let sender = try Sender(heard)
                    defer { sender.end() }
                    try sender.send(entry, heard.url)
                    try MainLoop.wait { sender.http.flights[1]?.task != nil || !sender.answers.isEmpty }
                    end(sender)
                    if way == "answer" { try MainLoop.wait { sender.answers.count == 1 } }
                    try MainLoop.wait { (try? files().isEmpty) == true }
                }
            }
        },
        Case("HttpServiceTests.aRedirectOfAFile", process: .own) {
            let content = [UInt8](repeating: 66, count: 100_000)
            try withFile(content) { _, entry in
                let server = UploadServer(["307 Temporary Redirect\r\nLocation: /next\r\nContent-Length: 0", "200 OK\r\nContent-Length: 0"])
                defer { server.listener.close() }
                let sender = try Sender(server)
                defer { sender.end() }
                try sender.send(entry, server.url + "/first", method: "PUT")
                try MainLoop.wait { sender.answers.count == 1 }
                try check(server.asked.map { $0.head[0] } == ["PUT /first HTTP/1.1", "PUT /next HTTP/1.1"], "The server heard \(server.asked.map(\.head)).")
                try check(server.asked.allSatisfy { $0.body == content } && sender.answers[0].body.first == 200, "A redirect sent another body.")

                let other = UploadServer()
                defer { other.listener.close() }
                let away = UploadServer(["307 Temporary Redirect\r\nLocation: \(other.url)/\r\nContent-Length: 0"])
                defer { away.listener.close() }
                // To a server without a grant, and to one with. The app decides about the second.
                for (sender, answer) in [(try Sender(away), 253), (try Sender(away, other), 21)] as [(Sender, UInt16)] {
                    defer { sender.end() }
                    try sender.send(entry, away.url)
                    try MainLoop.wait { sender.answers.count == 1 }
                    try check(sender.answers[0].tag == answer && other.asked.isEmpty, "Another server got the file, or the answer is \(sender.answers[0]).")
                    try check(answer == 253 || sender.answers[0].body.starts(with: [51, 1]), "The app did not get the 307.")
                }
            }
        },
        // The system can end a silent transfer before the host does.
        Case("HttpServiceTests.theRecordingSaysHowATransferFailed", process: .own) {
            var services = ServiceRegistry.core
            services.register(teardownOrder: 1, HttpService.init)
            let steps = try EffectSpanTests.recordedSteps(1...2) {
                try ServiceTableTests.recording(services, grants: GrantIntegrationTests.all) { host in
                    let http = try require(host.serviceTable[1] as? HttpService, "Missing HTTP handler.")
                    http.transport.configuration = ScriptedServer.configuration(["/silent": .init(end: .failure(URLError(.timedOut))),
                                                                                 "/lost": .init(end: .failure(URLError(.networkConnectionLost)))])
                    for (id, path) in [(UInt64(1), "silent"), (2, "lost")] {
                        host.apply([0] + ServiceTableTests.effect(id, kind: 1, body: HttpGrantTests.requestBody("https://example.test/\(path)")), layout: false)
                    }
                    try MainLoop.wait { ServiceTableTests.received.count == 2 }
                }
            }
            try check(steps == ["effect 0, resultPosted 2, resultDelivered 2, timedOut 2, send 0",
                                "effect 0, resultPosted 3, resultDelivered 3, finishHttp 3, send 0"], "The transfers are recorded as \(steps).")
        },
        Case("HttpServiceTests.noTransferEndsBeforeItsTimeout") {
            let most = HttpTransport(grants: try HttpGrantTests.table()).configuration.timeoutIntervalForResource
            try check(most > Double(UInt32.max) / 1000, "A transfer may take \(most) s.")
        },
        Case("HttpServiceTests.aServerThatWantsNoFile", process: .own) {
            // URLSession can lose the answer to a longer body: see UPSTREAM_COMPILER_BUGS.md, `urlsession-early-answer`.
            try withFile([UInt8](repeating: 67, count: 1 << 20)) { _, entry in
                let server = UploadServer(["413 Content Too Large\r\nContent-Length: 0"], reads: false)
                defer { server.listener.close() }
                let sender = try Sender(server)
                defer { sender.end() }
                try sender.send(entry, server.url, progressMS: 16)
                try MainLoop.wait { sender.answers.last.map { $0.tag != 26 } == true }
                let answer = sender.answers.removeLast()
                try check(sender.answers.allSatisfy { $0.tag == 26 }, "The page heard \(sender.answers).")
                // Whether the answer or the reset comes first is for the network.
                try check((answer.tag == 21 && answer.body.starts(with: [157, 1])) || (answer.tag == 2 && [[5], [6]].contains(answer.body)), "The answer is \(answer).")
            }
            try MainLoop.wait { (try? files().isEmpty) == true }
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
