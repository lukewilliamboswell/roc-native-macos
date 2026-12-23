import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum ProbeTests {
    private enum Report: Equatable {
        case began(TurnKind)
        case returned(Int)
        case applied(commands: Int, nodes: Int)
        case layout(Bool)
        case ended
        case started(UInt32, UInt16)
        case answered(UInt32, Bool, Int)
        case finished(UInt32, UInt16, RequestEnd, UInt64)
    }

    private final class Recorder: Probe {
        var reports: [Report] = []
        var clock: [UInt64] = []

        private func record(_ report: Report, _ at: UInt64) {
            reports.append(report)
            clock.append(at)
        }

        func turnBegan(_ kind: TurnKind, at: UInt64) { record(.began(kind), at) }
        func engineReturned(batchBytes: Int, at: UInt64) { record(.returned(batchBytes), at) }
        func batchApplied(commands: Int, nodesChanged: Int, at: UInt64) {
            record(.applied(commands: commands, nodes: nodesChanged), at)
        }
        func layoutEnded(measured: Bool, at: UInt64) { record(.layout(measured), at) }
        func turnEnded(at: UInt64) { record(.ended, at) }
        func requestStarted(id: UInt32, kind: UInt16, at: UInt64) { record(.started(id, kind), at) }
        func requestAnswered(id: UInt32, last: Bool, bytes: Int, at: UInt64) {
            record(.answered(id, last, bytes), at)
        }
        func requestEnded(id: UInt32, kind: UInt16, outcome: RequestEnd, elapsed: UInt64, at: UInt64) {
            record(.finished(id, kind, outcome, elapsed), at)
        }
    }

    private final class Notes: Probe {
        var lines: [String] = []
        func note(_ line: () -> String) { lines.append(line()) }
    }

    private final class ResizeWindow: NSWindow {
        var onResize: (() -> Void)?

        override func setContentSize(_ size: NSSize) {
            super.setContentSize(size)
            let callback = onResize
            onResize = nil
            callback?()
        }
    }

    private static func makeHost(_ probes: Probes, services: ServiceRegistry = ServiceRegistry()) -> Host {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return Host(window: window, services: services, probes: probes)
    }

    static let cases: [Case] = [
        Case("ProbeTests.firstDisplayRoundsHalfTenthsFromNanoseconds") {
            try check(Bench.displayMilliseconds(2_449_999) == "2.4"
                && Bench.displayMilliseconds(2_450_000) == "2.5"
                && Bench.displayMilliseconds(2_450_001) == "2.5",
                "First display disagrees with the recorded interval at a half-tenth.")
        },
        Case("ProbeTests.reportsTheBatchAndLayoutInOrder") {
            // Protocol 26: mount one text node, then change its text.
            var batch: [UInt8] = [0, 8]
            for id: UInt32 in [1, 0, 0] { Wire.putU32(&batch, id) }
            batch.append(0)
            Wire.putStr(&batch, "")
            Wire.putStr(&batch, "ui-text")
            batch += [0, 12]
            Wire.putU32(&batch, 1)
            Wire.putStr(&batch, "Observed")
            let stub = HostSplitTests.mountStub(batch: batch)
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            let recorder = Recorder()
            let host = makeHost(Probes([recorder]))
            defer { host.stop() }
            // Root setup already marked the stack. Only the text node
            // becomes newly dirty while applying these two commands.
            try check(host.dirty.count == 1 && host.dirty.first === host.root, "The root stack was not already dirty.")
            host.start()
            try check(recorder.reports == [
                .began(.mount), .returned(batch.count), .applied(commands: 2, nodes: 1), .layout(true), .ended,
            ], "The mount reported \(recorder.reports).")
            try check(recorder.clock == recorder.clock.sorted(), "The probe timestamps went backward.")
            recorder.reports.removeAll()
            host.send(1, 7, [])
            try check(recorder.reports == [
                .began(.event), .returned(0), .applied(commands: 0, nodes: 0), .layout(false), .ended,
            ], "The empty event reported \(recorder.reports).")
        },
        Case("ProbeTests.turnsCanNestDuringLayout") {
            let stub = HostSplitTests.mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            _ = NSApplication.shared
            let window = ResizeWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let recorder = Recorder()
            let bench = Bench()
            let host = Host(window: window, probes: Probes([recorder, bench]))
            defer { host.stop() }
            let hover = [
                QueuedEvent(node: 0, handler: 7, payload: []),
                QueuedEvent(node: 0, handler: 8, payload: []),
            ]
            window.onResize = { host.send(hover, as: .hover) }
            host.start()
            try check(recorder.reports == [
                .began(.mount), .returned(0), .applied(commands: 0, nodes: 0),
                .began(.hover), .returned(0), .applied(commands: 0, nodes: 0), .ended,
                .began(.hover), .returned(0), .applied(commands: 0, nodes: 0), .layout(false), .ended,
                .layout(true), .ended,
            ], "The nested turns reported \(recorder.reports).")

            var lines: [String] = []
            bench.report { lines.append($0) }
            try check(lines.filter { $0.hasPrefix("bench: mount ") }.map { $0.split(separator: "|")[0] } ==
                      ["bench: mount n 1 turns 1 "], "The nested operation changed the mount sample. \(lines)")
            try check(lines.filter { $0.hasPrefix("bench: hover ") }.map { $0.split(separator: "|")[0] } ==
                      ["bench: hover n 1 turns 2 "], "The nested hover did not keep both turns in one sample. \(lines)")

            host.send(hover, as: .hover)
            lines.removeAll()
            bench.report { lines.append($0) }
            try check(lines.filter { $0.hasPrefix("bench: hover ") }.map { $0.split(separator: "|")[0] } ==
                      ["bench: hover n 2 turns 4 "], "The top-level hover did not keep both turns in one sample. \(lines)")
        },
        Case("ProbeTests.captureUsesEachTurnsEngineReturnDuringReentry") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }

            let recording = try Observe(options: .init(detail: .standard, lossless: true,
                                                       destination: directory.appendingPathComponent("turns.db").path),
                                        onFailure: { print($0) }, onLimit: {})
            defer { recording.writer.stop() }
            _ = NSApplication.shared
            let window = ResizeWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let recorder = Recorder()
            let host = Host(window: window, probes: Probes([recorder, CaptureProbe(recording)]))
            let tick = ObserveTick(recording, window: host.primaryWindow.observationID)
            host.observation = tick
            defer {
                host.observation = nil
                host.stop()
            }
            let event = QueuedEvent(node: 0, handler: 7, payload: [])
            window.onResize = { host.timed(event: event) { [] } }
            host.timed(.mount) { [] }
            tick.finish()
            try check(recording.writer.stop() == .complete, "Recording failed.")

            // The inner resize turn completes before the outer turn, but
            // both batches are applied in start order in this fixture.
            @MainActor func stamps(_ include: (Report) -> Bool) -> [Int64] {
                zip(recorder.reports, recorder.clock).compactMap { report, at in
                    include(report) ? Int64(HostClock.elapsed(from: recording.origin, to: at)) : nil
                }
            }
            let starts = stamps { if case .began = $0 { return true }; return false }
            let returns = stamps { if case .returned = $0 { return true }; return false }
            let applications = stamps { if case .applied = $0 { return true }; return false }
            let ends = stamps { if case .ended = $0 { return true }; return false }
            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            let query = try db.prepare("""
                SELECT start_ns, start_ns + engine_ns, start_ns + engine_ns + apply_ns, end_ns
                FROM turns ORDER BY id
                """)
            var captured: [[Int64]] = []
            while try query.step() {
                captured.append(try (0..<4).map { column in
                    try require(query.integer(Int32(column)), "A turn omitted a probe timestamp.")
                })
            }
            try check([starts, returns, applications, ends].allSatisfy { $0.count == 2 },
                      "Expected two complete turns in the probe.")
            for i in 0..<2 {
                let expected = [starts[i], returns[i], applications[i], ends[1 - i]]
                try check(captured.count == 2 && captured[i] == expected,
                          "The probe recorded \(expected) for turn \(i). The capture has \(captured).")
            }
        },
        Case("ProbeTests.fileDeliveryReportsACompleteTurn") {
            var stub = HostSplitTests.mountStub()
            stub.handlesCall = { _, _, record, handles in
                MainActor.assumeIsolated {
                    let elements = handles.elements!.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
                    for index in 0..<handles.length {
                        rocDealloc(RocBoxU64.allocation(of: elements[index]), RocBoxU64.alignment)
                    }
                    rocDealloc(handles.elements! - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
                    record.releaseBytes()
                }
            }
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let recorder = Recorder()
            let host = makeHost(Probes([recorder]), services: .builtIn)
            defer { host.stop() }
            host.start()
            host.root.listeners["change"] = (handler: 7, kind: 2, policies: 0)
            recorder.reports.removeAll()
            host.deliverFiles(["host/tests/corpus/todos-declarations.bin"], type: "change", at: host.root)
            try MainLoop.wait { host.pending.posted == 0 }
            var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 8)
            let count = roc_test_engine_calls(&calls, calls.count)
            try check(Array(calls.prefix(count)).last == ROC_TEST_HANDLES, "The file input did not call the engine.")
            try check(recorder.reports == [
                .began(.event), .returned(0), .applied(commands: 0, nodes: 0), .layout(false), .ended,
            ], "The file delivery reported \(recorder.reports).")
        },
        Case("ProbeTests.observerSurvivesReload") {
            let stub = HostSplitTests.mountStub(batch: [0, 29])
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            let recorder = Recorder()
            let probes = Probes([recorder])
            let app = AppDelegate(spec: nil, probes: probes)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let old = makeHost(app.probes)
            app.host = old
            defer { app.host?.stop() }
            old.start()
            let fresh = try require(app.reload(), "The delegate did not remount.")
            try check(old !== fresh && old.turnQueue.retired && fresh.probes === probes,
                      "Reload did not reuse the probes on a fresh page.")
            try check(recorder.reports.filter { $0 == .began(.mount) || $0 == .ended } ==
                      [.began(.mount), .ended, .ended, .began(.mount), .ended, .ended],
                      "The same observer did not see both mounts.")
        },
        Case("ProbeTests.notesAreLazyWithoutTracing") {
            var evaluated = 0
            func line() -> String {
                evaluated += 1
                return "A trace line"
            }

            Probes.empty.note(line)
            Probes([Bench()]).note(line)
            try check(evaluated == 0, "A run without tracing built a trace string.")

            let notes = Notes()
            let host = makeHost(Probes([Bench(), notes]))
            defer { host.stop() }
            host.trace(line())
            try check(evaluated == 1 && notes.lines == ["A trace line"], "Host.trace did not forward the lazy line.")
        },
        Case("ProbeTests.acceptedServiceFramesNotifyBeforeTheAnswerTurn") {
            var stub = HostSplitTests.mountStub(batch: [0] + ServiceTableTests.effect(42, kind: 3, body: [255, 255, 255, 0]))
            stub.eventCall = { _, _, payload in payload.releaseBytes() }
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            let recorder = Recorder()
            let host = makeHost(Probes([recorder]), services: .builtIn)
            defer { host.stop() }
            host.start()
            try check(recorder.reports.contains(.started(42, 3)), "Dispatch did not report the request.")
            let started = try require(recorder.reports.firstIndex(of: .started(42, 3)), "Missing request start.")
            let startTime = recorder.clock[started]
            recorder.reports.removeAll()
            recorder.clock.removeAll()

            host.answer(42, tag: 600, [25], last: true)
            let frame = Wire.serviceAnswer(tag: 600, [25], handleCount: 0, last: true)
            let endTime = try require(recorder.clock.dropFirst().first, "Missing request completion.")
            try check(recorder.reports == [
                .answered(42, true, frame.count),
                .finished(42, 3, .delivered, HostClock.elapsed(from: startTime, to: endTime)),
                .began(.event), .returned(0),
                .applied(commands: 0, nodes: 0), .layout(false), .ended,
            ], "The service answer reported \(recorder.reports).")
        },
        Case("ProbeTests.cancelAndTeardownReportKindAndElapsed") {
            let recorder = Recorder()
            let requests = Requests(pending: Pending(), probes: Probes([recorder]))
            requests.begin(1, kind: 8, handler: nil, allowsUpdates: false)
            requests.begin(2, kind: 342, handler: nil, allowsUpdates: true)
            requests.cancel(1, cancelHeld: { _ in false }, drop: { _ in })
            requests.teardown()
            try check(recorder.reports.count == 4, "Expected one start and one end per request.")
            try check(recorder.reports[2] == .finished(1, 8, .cancelled,
                      HostClock.elapsed(from: recorder.clock[0], to: recorder.clock[2])) &&
                      recorder.reports[3] == .finished(2, 342, .tornDown,
                      HostClock.elapsed(from: recorder.clock[1], to: recorder.clock[3])),
                      "Cancellation and teardown lost their kind or elapsed time.")
        },
    ]
}
