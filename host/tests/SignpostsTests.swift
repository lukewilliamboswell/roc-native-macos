import EngineStub
import Foundation
@testable import HostCore
@testable import HostDrawing
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost
import Synchronization

@MainActor
enum SignpostsTests {
    private struct Mark: Equatable, Sendable {
        let event: Signposts.Event
        let begin: Bool
    }

    private final class Log: Sendable {
        private let storage = Mutex<[Mark]>([])
        var marks: [Mark] { storage.withLock { $0 } }
        func record(_ event: Signposts.Event, _ begin: Bool) {
            storage.withLock { $0.append(Mark(event: event, begin: begin)) }
        }
    }

    // The recorder and the signposter are installed once per process,
    // before the first worker. No other case should observe these sinks.
    private static func isolated(_ name: String, _ run: () throws -> Void) throws {
        let args = ["--case", "SignpostsTests.\(name)"]
        if CommandLine.arguments.dropFirst().elementsEqual(args) {
            try run()
        } else {
            let child = try ChildRun.run(args, timeout: 25)
            try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
        }
    }

    private enum Failure: Error { case expected }

    static let cases: [Case] = [
        Case("SignpostsTests.scopes") {
            try isolated("scopes") {
                var requested = 0
                func metadata() -> Signposts.Event {
                    requested += 1
                    return .frame
                }
                try check(Signposts.measure(metadata()) { 7 } == 7 && requested == 0,
                          "A disabled signpost requested metadata or changed the result.")
                let log = Log()
                Signposts.installForTest(Signposts(listener: log.record))
                let events: [Signposts.Event] = [
                    .turn(id: 3, kind: 2, node: 19, handler: 5), .sync(changed: 31), .frame, .job(id: 9),
                ]
                var expected: [Mark] = []
                for event in events {
                    try check(Signposts.measure(event) { 17 } == 17, "A measured result changed.")
                    do {
                        try Signposts.measure(event) { () throws -> Void in throw Failure.expected }
                        try check(false, "The interval swallowed an error.")
                    } catch Failure.expected {}
                    for _ in 0..<2 {
                        expected += [Mark(event: event, begin: true), Mark(event: event, begin: false)]
                    }
                }
                try check(log.marks == expected, "An interval changed metadata or failed to close on return or throw.")
            }
        },
        Case("SignpostsTests.noFile") {
            try isolated("noFile") {
                Observe.start(.init(signposts: true, noFile: true))
                try check(Observe.current == nil && Signposts.active, "Fileless intervals created a recorder or disabled signposts.")
                let log = Log()
                Signposts.installForTest(Signposts(listener: log.record))
                try ServiceTableTests.recording { host in
                    host.send(123, 42, [])
                    host.primaryWindow.syncChanges.write(host.root)
                    host.primaryWindow.syncChanges.write(host.root)
                    let start = log.marks.count
                    host.sync()
                    host.sync()
                    let expected = [1, 0].flatMap { count in
                        [Mark(event: .sync(changed: count), begin: true), Mark(event: .sync(changed: count), begin: false)]
                    }
                    try check(log.marks.dropFirst(start).elementsEqual(expected), "A fileless trace miscounted a repeated write.")
                    try check(host.primaryWindow.suspendSyncWork() == nil, "A fileless sync left a capture work span open.")
                    DrawingSurface().tick(at: 0.5)
                }
                let opened = log.marks.filter(\.begin).map(\.event)
                try check(opened.contains(.turn(id: 0, kind: 2, node: 123, handler: 42)) && opened.contains(.frame)
                          && opened.contains(where: { if case .sync = $0 { true } else { false } }),
                          "Fileless mode did not instrument the event, layout and frame.")
                try check(opened == log.marks.filter { !$0.begin }.map(\.event), "An interval was left open.")
            }
        },
        Case("SignpostsTests.pairedCapture") {
            try isolated("pairedCapture") {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: directory) }
                Observe.start(.init(lossless: true, destination: directory.path, signposts: true))
                let session = try require(Observe.current, "Paired recording did not start.")
                try check(Signposts.active, "A capture disabled signposts.")
                let log = Log()
                Signposts.installForTest(Signposts(listener: log.record))
                try ServiceTableTests.recording { host in
                    host.send(123, 42, [])
                    host.send(123, 42, [])
                }
                session.stop()
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                let rows = try db.prepare("SELECT id FROM turns WHERE kind='event' AND node=123 AND handler=42 ORDER BY id")
                var recorded: [Mark] = []
                while try rows.step() {
                    let turn = Signposts.Event.turn(id: try require(rows.integer(0), "Missing turn ID."), kind: 2, node: 123, handler: 42)
                    recorded += [Mark(event: turn, begin: true), Mark(event: turn, begin: false)]
                }
                let sent = log.marks.filter {
                    if case .turn(_, 2, 123, 42) = $0.event { return true }
                    return false
                }
                try check(recorded.count == 4 && sent == recorded, "The trace and the capture disagree about turn IDs.")
            }
        },
        Case("SignpostsTests.workerFault", unsafeUnwind: .workerLongJump) {
            try isolated("workerFault") {
                let log = Log()
                Signposts.installForTest(Signposts(listener: log.record))
                installWorkerHooks()
                try ServiceTableTests.recording(configure: { $0.workCall = roc_test_worker_internal_fault }) { host in
                    var body: [UInt8] = []
                    Wire.putStr(&body, "test/fault")
                    for _ in 0..<3 { Wire.putU32(&body, 0) }
                    body += [1, 0]
                    host.apply([0] + ServiceTableTests.effect(9, kind: 8, body: body), layout: false)
                    try MainLoop.wait { host.request(9) == nil }
                    let jobs = log.marks.filter { if case .job = $0.event { true } else { false } }
                    // Without a capture, a job is named by its request's own number, not by the
                    // engine's effect ID (9), which a later request can use again.
                    try check(jobs == [Mark(event: .job(id: 1), begin: true), Mark(event: .job(id: 1), begin: false)],
                              "The guarded worker fault skipped the end of the job.")
                }
            }
        },
    ]
}
