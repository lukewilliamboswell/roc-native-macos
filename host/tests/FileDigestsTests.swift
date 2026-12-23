import Foundation
import Synchronization
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum FileDigestsTests {
    private static let contents = Data([1, 2, 3, 4])

    /// A page and a request for the digests of `count` files, whose work starts
    /// when `body` lets it.
    private static func asking(_ count: Int, isHeld: Bool = false, _ body: (Host, FileService, _ entry: () -> FileEntry?) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try contents.write(to: url)
        try ServiceTableTests.recording(.core) { host in
            let files = try require(host.fileService, "Missing file service.")
            weak var held: FileEntry?
            var box: UnsafeMutableRawPointer?
            try autoreleasepool {
                let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
                held = entry
                box = host.pageHandles.mint(entry, as: .file)
            }
            let handle = try require(box, "Missing file handle.")
            files.queue.suspend()
            if isHeld { files.held = [] }
            host.apply([0] + request(1, Array(repeating: RocBoxU64.value(of: handle), count: count)), layout: false)
            // Only the request holds the file from now on.
            host.pageHandles.releaseUnsent(handle)
            try body(host, files) { held }
        }
    }

    private static func request(_ id: UInt64, _ handles: [UInt64], lengths: [UInt64]? = nil) -> [UInt8] {
        var body: [UInt8] = [1]
        for length in lengths ?? handles.map({ _ in 4 }) {
            Wire.putU64(&body, 0)
            Wire.putU64(&body, length)
        }
        return ServiceTableTests.effect(id, kind: 13, handles: handles, body: body)
    }

    private static func finish(_ files: FileService) {
        files.queue.resume()
        let done = DispatchSemaphore(value: 0)
        files.digests.add { _ in done.signal() }
        done.wait()
        files.queue.sync(flags: .barrier) {}
    }

    static let cases: [Case] = [
        Case("FileDigestsTests.aSpecHearsThatTheyWereCancelled") {
            try asking(1, isHeld: true) { host, files, _ in
                let said = try StreamTests.give(1, host) { host.apply([0] + ServiceTableTests.cancel(1), layout: false) }
                finish(files)
                try MainLoop.wait { host.pending.requests == 0 }
                try check(said == "(await-work 1) waited for file digests, and the app cancelled it or its time ran out", "The step gave another reason: \(said ?? "none")")
            }
        },
        Case("FileDigestsTests.theResultsComeInOrderAndInputComesBetween") {
            let count = 2 * FileDigests.perAnswer + 1
            try asking(count) { host, files, entry in
                // Every file has its digest before the page can take one.
                finish(files)
                let input = MainActorOrderTests.InputPort(ran: { ServiceTableTests.received.count })
                defer { input.close() }
                input.send()
                try MainLoop.wait { host.pending.requests == 0 && input.waited.count == 1 }
                try check(input.waited[0] < 3, "Input waited for every answer.")
                let answers = ServiceTableTests.received
                // A final flag, the tag and two counts come before the body.
                try check(answers.map { $0.bytes[1] } == [0, 0, 1], "The wrong answer ended the request.")
                try check(answers.map { ($0.bytes.count - 12) / 37 } == [FileDigests.perAnswer, FileDigests.perAnswer, 1],
                          "An answer had the wrong number of results.")
                var places: [Int] = []
                let digest: [UInt8] = [
                    0x9f, 0x64, 0xa7, 0x47, 0xe1, 0xb9, 0x7f, 0x13, 0x1f, 0xab, 0xb6, 0xb4, 0x47, 0x29, 0x6c, 0x9b,
                    0x6f, 0x02, 0x01, 0xe7, 0x9f, 0xb3, 0xc5, 0x35, 0x6e, 0x6c, 0x77, 0xe8, 0x9b, 0x6a, 0x80, 0x6a,
                ]
                for answer in answers {
                    var body = Reader(Array(answer.bytes[12...]))
                    while !body.done {
                        places.append(Int(body.u32()))
                        try check(body.u8() == 0 && Array(body.raw(32)) == digest, "A digest is wrong.")
                    }
                }
                try check(places.sorted() == Array(0..<count), "A file has no result, or more than one.")
                try check(entry() == nil, "The request kept a file.")
            }
        },
        Case("FileDigestsTests.eachPlaceHasTheResultOfItsOwnFile") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            func open(_ name: String, _ bytes: [UInt8]) throws -> (url: URL, entry: FileEntry) {
                let url = folder.appendingPathComponent(name)
                try Data(bytes).write(to: url)
                return (url, try require(FileEntry.open(url.path).file, "Missing file \(name)."))
            }
            // The large one is a hole, so it takes no space and nobody reads it.
            let large = folder.appendingPathComponent("large"), limit = Settings.current.maxFileBytes
            try Data().write(to: large)
            let hole = try FileHandle(forWritingTo: large)
            try hole.truncate(atOffset: limit + 1)
            try hole.close()
            let one = try open("one", [1]).entry, two = try open("two", [2]).entry, changed = try open("changed", [3])
            let edit = try FileHandle(forWritingTo: changed.url)
            try edit.write(contentsOf: Data([4]))
            try edit.close()
            let over = try require(FileEntry.open(large.path).file, "Missing large file.")
            let entries = [one, changed.entry, two, over, one]
            let ones: [UInt8] = [
                0,
                    0x4b, 0xf5, 0x12, 0x2f, 0x34, 0x45, 0x54, 0xc5, 0x3b, 0xde, 0x2e, 0xbb, 0x8c, 0xd2, 0xb7, 0xe3,
                    0xd1, 0x60, 0x0a, 0xd6, 0x31, 0xc3, 0x85, 0xa5, 0xd7, 0xcc, 0xe2, 0x3c, 0x77, 0x85, 0x45, 0x9a,
            ]
            let twos: [UInt8] = [
                0,
                    0xdb, 0xc1, 0xb4, 0xc9, 0x00, 0xff, 0xe4, 0x8d, 0x57, 0x5b, 0x5d, 0xa5, 0xc6, 0x38, 0x04, 0x01,
                    0x25, 0xf6, 0x5d, 0xb0, 0xfe, 0x3e, 0x24, 0x49, 0x4b, 0x76, 0xea, 0x98, 0x64, 0x57, 0xd9, 0x86,
            ]
            let expected = [ones, [FileService.unreadable], twos, [FileService.tooLarge], ones]
            try ServiceTableTests.recording(.core) { host in
                let boxes = try entries.map { try require(host.pageHandles.mint($0, as: .file), "Missing file handle.") }
                defer { for box in boxes { host.pageHandles.releaseUnsent(box) } }
                host.apply([0] + request(1, boxes.map { RocBoxU64.value(of: $0) }, lengths: entries.map(\.size)), layout: false)
                try MainLoop.wait { host.pending.requests == 0 }
                var found = [[UInt8]](repeating: [], count: entries.count)
                for answer in ServiceTableTests.received {
                    var body = Reader(Array(answer.bytes[12...]))
                    while !body.done {
                        let place = Int(body.u32()), reason = body.u8()
                        found[place] += [reason] + (reason == 0 ? Array(body.raw(32)) : [])
                    }
                }
                for (place, result) in found.enumerated() {
                    try check(result == expected[place], "Place \(place) has the result of another file, or the wrong one.")
                }
            }
        },
        // The jobs run on the main thread, so each step falls between two of theirs.
        Case("FileDigestsTests.aCancelledRequestRecordsHowItsWorkEnded") {
            try FileServiceTests.recordingFile { host, _, query in
                let session = try require(Observe.current, "Missing recording.")
                let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing test file.")
                @MainActor func ask(_ id: UInt64, _ jobs: FileJobs, _ observation: EffectObservation,
                                    wake: @escaping @Sendable (FileDigests) -> Void) -> FileDigests {
                    FileDigests(ServiceRequest(id: id), of: Array(repeating: .init(entry: entry, start: 0, length: 1), count: 2), in: jobs,
                                limit: 1, gate: .open, counting: nil, observing: observation, wake: wake)
                }
                @MainActor func steps(_ id: Int, _ expected: String) throws {
                    try query("""
                        SELECT group_concat(action, ' ') FROM (SELECT action FROM transitions
                        WHERE model = 'effect_records' AND action <> '' AND args LIKE '\(id) %' ORDER BY seq)
                        """, expected)
                }
                // Cancelled in the recording before its work begins.
                let late = EffectObservation(session, id: 1, kind: 13), all = FileJobs(on: .main, places: 2)
                let never = ask(1, all, late) { _ in }
                never.start()
                late.step(.cancelEffect, outcome: .cancelled)
                try MainLoop.wait { all.load.running == 0 && all.load.waiting == 0 }
                never.cancel(claiming: host.requests)
                try steps(1, "effect startWork cancelEffect")
                // Cancelled while one file is done and the other still waits.
                let half = EffectObservation(session, id: 2, kind: 13), single = FileJobs(on: .main, places: 1)
                let requests = host.requests
                let halfway = ask(2, single, half) { asked in MainActor.assumeIsolated { asked.cancel(claiming: requests) } }
                halfway.start()
                try MainLoop.wait { single.load.running == 0 && single.load.waiting == 0 }
                half.step(.cancelEffect, outcome: .cancelled)
                try check(host.pending.requests == 0, "The cancelled request still claimed that a file was read.")
                try steps(2, "effect startWork post resultPosted cancelEffect")
            }
        },
        // A cancel ends the request before it reaches the digests. Without a wake,
        // the read would count when the last thread lets go of the request.
        Case("FileDigestsTests.aReadThatEndsWithTheCancelCountsThere") {
            let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing test file.")
            let total = RequestCounts(), known = RequestCounts(), jobs = FileJobs(on: .main, places: 1)
            let late = Mutex<Int64>(0), requests = Requests(pending: Pending())
            let work = RequestWork(total: total, known: known) { part, counts in
                if part == .afterEnd { late.withLock { $0 += counts.fileRead } }
            }
            let asked = FileDigests(ServiceRequest(id: 1), of: [.init(entry: entry, start: 0, length: 1)], in: jobs, limit: 1, gate: .shut,
                                    counting: work, observing: nil) { _ in }
            asked.start()
            work.end()
            try MainLoop.wait { jobs.load.running == 0 && jobs.load.waiting == 0 }
            try check(total.read().fileRead == 1 && known.read().fileRead == 0, "The file was not read after the request's end.")
            asked.cancel(claiming: requests)
            try check(known.read().fileRead == 1, "The step that cancelled lacks the read, so another one could have it.")
            try check(late.withLock { $0 } == 1, "The recording could end before it has the read.")
        },
        Case("FileDigestsTests.noFilesHaveOneEmptyAnswer") {
            try ServiceTableTests.recording(.core) { host in
                host.apply([0] + request(1, []), layout: false)
                try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
                try check(ServiceTableTests.received == [.init(id: 1, bytes: Wire.serviceAnswer(tag: 18, [], handleCount: 0, last: true))],
                          "A request for no files did not end with one empty answer.")
            }
        },
        Case("FileDigestsTests.anEndedRequestClosesItsFiles") {
            let ends: [(name: String, end: (Host) -> Void)] = [
                ("cancelled", { $0.apply([0] + ServiceTableTests.cancel(1), layout: false) }),
                ("torn down", { $0.stop() }),
            ]
            for (name, end) in ends {
                // Four files have a place and wait for a thread, and 96 have none.
                // The page lets go of all of them before those four run.
                try asking(100) { host, files, entry in
                    end(host)
                    try check(files.digests.load.waiting == 0, "A file of a \(name) request still waited.")
                    try MainLoop.wait { entry() == nil }
                    try check(host.pending.requests == 1, "A \(name) request forgot the files that had started.")
                    finish(files)
                    try MainLoop.wait { host.pending.requests == 0 }
                    try check(ServiceTableTests.received.isEmpty, "A \(name) request answered.")
                }
                // Every result is ready, and the page has taken none.
                try asking(100) { host, files, entry in
                    finish(files)
                    end(host)
                    var passed = false
                    MainActorFIFO.shared.post { passed = true }
                    try MainLoop.wait { passed && host.pending.requests == 0 }
                    try check(ServiceTableTests.received.isEmpty && entry() == nil, "A \(name) request answered late or kept a file.")
                }
            }
        },
    ]
}
