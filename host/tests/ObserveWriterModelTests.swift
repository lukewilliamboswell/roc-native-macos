import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport

@MainActor
enum ObserveWriterModelTests {
    static let model = "observe_writer"
    static let cases: [Case] = [
        Case("ObserveWriterModelTests.slowWriterAtQuitTest") { try delayedQuit(expire: false) },
        Case("ObserveWriterModelTests.frameFlushBeforeQuit") { try frameFlushBeforeQuit() },
        Case("ObserveWriterModelTests.blockedDiagnostic") { try blockedDiagnostic() },
        Case("ObserveWriterModelTests.noticePrecedesSummary") { try noticePrecedesSummary() },
        Case("ObserveWriterModelTests.summaryDeadline") { try summaryDeadline(afterCommit: false) },
        Case("ObserveWriterModelTests.publicationDeadline") { try summaryDeadline(afterCommit: true) },
        Case("ObserveWriterModelTests.blockedLosslessLimit") { try blockedLosslessLimit() },
        Case("ObserveWriterModelTests.crashReplacesQueuedSummary") { try crashReplacesQueuedSummary() },
        Case("ObserveWriterModelTests.crashDuringSummaryDelivery") { try crashDuringSummaryDelivery() },
        Case("ObserveWriterModelTests.quitDeadlineTest") { try delayedQuit(expire: true) },
        Case("ObserveWriterModelTests.fullBufferLeavesGapTest") { try fillBuffer(lossless: false) },
        Case("ObserveWriterModelTests.producerWaitsThenSwapTest") { try waitForSwap(holdsHostLock: false) },
        Case("ObserveWriterModelTests.waiterHoldsHostLockTest") { try waitForSwap(holdsHostLock: true) },
        Case("ObserveWriterModelTests.crashWithProducersWaitingTest") { try interruptWaiters(crashed: true) },
        Case("ObserveWriterModelTests.stopWithProducersWaitingTest") { try interruptWaiters(crashed: false) },
        Case("ObserveWriterModelTests.writerFailsWithProducersWaitingTest") { try writerFailure() },
        Case("ObserveWriterModelTests.noWaitThreadDropsUnderWaitTest") { try fillBuffer(lossless: true) },
        Case("ObserveWriterModelTests.peakDuringFinalDrain") { try peakDuringFinalDrain() },
        Case("ObserveWriterModelTests.quitTallyDoesNotWait") { try quitTallyDoesNotWait() },
        Case("ObserveWriterModelTests.lateRowIsKept") { try lateRow(crashed: false) },
        Case("ObserveWriterModelTests.lateRowIsKeptInACrash") { try lateRow(crashed: true) },
        Case("ObserveWriterModelTests.pageCrashLogDoesNotWait") { try pageCrashLog() },
        Case("ObserveWriterModelTests.crashBehindWriterTest") { try crashDeadline() },
        Case("ObserveWriterModelTests.threeProducersDrop") { try stress(lossless: false) },
        Case("ObserveWriterModelTests.threeProducersWait") { try stress(lossless: true) },
        Case("ObserveWriterModelTests.frameSizeLimit") { try frameLimit() },
        Case("ObserveWriterModelTests.failedLimitSummary") {
            let sink = Sink(.reachLimit, failFinal: true)
            let limited = DispatchSemaphore(value: 0)
            let failed = DispatchSemaphore(value: 0)
            let writer = try blockWriter(lossless: true, sink: sink, onFailure: { _ in failed.signal() },
                                         onLimit: { limited.signal() })
            sink.resume.signal()
            try check(writer.stop() == .recorderFailed, "The failed summary was reported as committed.")
            try check(limited.wait(timeout: .now()) == .success, "A failed summary hid the fatal output limit.")
            try check(failed.wait(timeout: .now()) == .timedOut, "Double diagnostic for a failed limit summary.")
        },
        Case("ObserveWriterModelTests.outputLimit") { try outputLimit() },
        Case("ObserveWriterModelTests.startupFailure") { try startupFailure() },
    ]

    private struct Row: Equatable {
        let family: ObserveFamily
        let sequence: Int64
        let payload: [UInt8]
    }

    private struct DiskFull: Error {}

    private final class Sink: ObserveSink, @unchecked Sendable {
        enum FirstBatch { case normal, block, fail, reachLimit }

        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        private let result: FirstBatch
        private let failFinal: Bool
        private let lock = NSLock()
        private var rows: [Row] = []
        private var gaps: [ObserveGap] = []
        private var final: ObserveFinal?
        private var first = true
        private var finishCount = 0
        private var finishedAt: UInt64?

        // Only the blocked output is under test. Keep a slow start of the
        // utility thread out of its budget. The wall clock still bounds a
        // writer that never commits, even if the test sink itself breaks.
        func diagnosticTime(since start: UInt64) -> UInt64 {
            lock.withLock {
                let now = DispatchTime.now().uptimeNanoseconds
                return now - min(finishedAt ?? now, start + 1_000_000_000)
            }
        }

        init(_ result: FirstBatch = .normal, failFinal: Bool = false) {
            self.result = result
            self.failFinal = failFinal
        }

        func write(_ batch: ObserveBatch) throws -> Bool {
            let initial = first
            first = false
            if initial, result != .normal {
                entered.signal()
                if resume.wait(timeout: .now() + 10) == .timedOut {
                    throw ItfProblem("Test did not release the writer")
                }
                if result == .fail { throw DiskFull() }
            }
            lock.withLock {
                batch.forEachRecord { family, sequence, payload in
                    rows.append(Row(family: family, sequence: sequence, payload: Array(payload)))
                }
                gaps.append(contentsOf: batch.gaps)
            }
            return initial && result == .reachLimit
        }

        func finish(_ result: ObserveFinal, deferCompletion: Bool) throws {
            try lock.withLock {
                finishCount += 1
                if failFinal { throw ItfProblem("Simulated failure writing final metadata") }
                final = result
                finishedAt = DispatchTime.now().uptimeNanoseconds
            }
        }

        func summary() throws -> String? {
            guard Thread.current.name == "roc-observe", snapshot.finishes == 1 else {
                throw ItfProblem("Read the summary off the writer or before its final commit.")
            }
            return "summary"
        }

        var snapshot: (rows: [Row], gaps: [ObserveGap], final: ObserveFinal?, finishes: Int) {
            lock.withLock { (rows, gaps, final, finishCount) }
        }
    }

    // A record with one payload byte occupies 14 bytes. Block the first
    // transaction, then fill the active buffer independently of the sink.
    private static func blockWriter(lossless: Bool, sink: Sink,
                                    report: ObserveReport? = nil, clock: ObserveQuitClock = ObserveQuitClock(),
                                    onFailure: @escaping @Sendable (String) -> Void = { _ in },
                                    onLimit: @escaping @Sendable () -> Void = {}) throws -> ObserveWriter {
        let writer = try ObserveWriter(lossless: lossless, capacity: 42, report: report, clock: clock, makeSink: { sink },
                                       reportFailure: onFailure, reportOutputLimit: onLimit)
        do {
            try check(writer.record(.threads, [0]), "Did not append the first record.")
            try check(sink.entered.wait(timeout: .now() + 5) == .success, "Writer did not start the first transaction.")
            for index: UInt8 in 1...3 {
                try check(writer.record(.turns, [index]), "Active buffer had no room for record \(index).")
            }
            return writer
        } catch {
            sink.resume.signal()
            _ = writer.stop()
            throw error
        }
    }

    private static func awaitWaiters(_ count: Int, _ writer: ObserveWriter) throws {
        let deadline = DispatchTime.now() + 5
        while writer.waitingProducers != count, DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        try check(writer.waitingProducers == count, "Expected \(count) blocked producers.")
    }

    private static func dropCounts(_ drops: [ObserveFamily: Int64]) -> [Int64] {
        ObserveFamily.allCases.map { drops[$0, default: 0] }
    }

    private static func frameFlushBeforeQuit() throws {
        let sink = Sink(.block)
        let writer = try ObserveWriter(lossless: true, capacity: 1024, makeSink: { sink })
        defer { sink.resume.signal(); writer.stop() }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db").path
        let output = try ObserveOutput.reserve(path)
        defer { output.discardEmptyFile() }
        let session = Observe(writer: writer, registry: ObserveThreadRegistry(), output: output,
                              origin: HostClock.now(), detail: .standard, allocationSampler: nil)
        try check(writer.record(.threads, [1]), "Missing initial row.")
        try check(sink.entered.wait(timeout: .now() + 5) == .success, "The writer did not enter the test transaction.")
        let tick = ObserveTick(session, window: 1)
        tick.paint = true
        let draw = FrameRecords.Draw(tick, timing: .init(label: "test", time: 0.1, link: nil))
        for id: Int64 in [1, 2] {
            _ = try require(session.frames.metal(draw, surface: id), "Missing pending frame.")
        }
        while writer.record(.logs, [0], mayWait: false) {}
        // Release an incorrect implementation too. Waiting even once here
        // means teardown can block before the writer starts its deadline.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(200)) { sink.resume.signal() }
        session.frames.retire(1, mayWait: false)
        session.stop()
        let final = try require(sink.snapshot.final, "The writer did not close.")
        try check(final.waits == 0 && final.dropped[Int(ObserveFamily.surfaceFrames.rawValue)] == 2 &&
                  final.dropped[Int(ObserveFamily.transitions.rawValue)] == 2,
                  "Retirement and stop must account for both pending frames without waiting.")
    }

    private static func fillBuffer(lossless: Bool) throws {
        let sink = Sink(.block)
        let writer = try blockWriter(lossless: lossless, sink: sink)
        defer { sink.resume.signal(); writer.stop() }
        try check(!writer.record(.logs, [4], mayWait: !lossless), "An overfilled buffer accepted a record.")
        try check(!writer.record(.turns, [5], mayWait: !lossless, commandRows: 2), "An overfilled buffer accepted a second family.")
        try check(!writer.record(.logs, [6], mayWait: !lossless), "An overfilled buffer accepted a third record.")
        sink.resume.signal()
        try check(writer.stop() == .complete, "Drop run failed to complete.")
        let snapshot = sink.snapshot
        let final = try require(snapshot.final, "Writer omitted final health.")
        try check(snapshot.rows.map(\.sequence) == [1, 2, 3, 4], "Committed records are missing or reordered.")
        try check(final.stoppedSequence == 9 && final.waits == 0, "Drop mode did not account for every arrival.")
        try check(final.dropped == dropCounts([.turns: 1, .logs: 2, .commands: 2]) && snapshot.finishes == 1, "Wrong drop counts or duplicate finish.")
        let logGap = try require(snapshot.gaps.first { $0.family == .logs }, "Missing log gap.")
        try check(logGap.first == 5 && logGap.last == 9 && logGap.count == 2, "Wrong log gap bounds.")
        let lost = try require(snapshot.gaps.first { $0.family == .commands }, "Missing dependent command gap.")
        try check(lost.first == 7 && lost.last == 8 && lost.count == 2, "Wrong command gap bounds.")
    }

    private static func waitForSwap(holdsHostLock: Bool) throws {
        let sink = Sink(.block)
        let writer = try blockWriter(lossless: true, sink: sink)
        defer { sink.resume.signal(); writer.stop() }
        let hostLock = NSLock()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            if holdsHostLock {
                hostLock.withLock { _ = writer.record(.transitions, [4]) }
            } else {
                writer.record(.transitions, [4])
            }
        }
        try awaitWaiters(1, writer)
        if holdsHostLock {
            let attempted = DispatchSemaphore(value: 0)
            let acquiredEarly = DispatchSemaphore(value: 0)
            DispatchQueue.global().async(group: group) {
                if hostLock.try() {
                    acquiredEarly.signal()
                    hostLock.unlock()
                }
                attempted.signal()
                hostLock.withLock { _ = writer.record(.transitions, [5]) }
            }
            try check(attempted.wait(timeout: .now() + 5) == .success, "Second producer did not reach the host lock.")
            try check(acquiredEarly.wait(timeout: .now()) == .timedOut, "The waiter released its host lock.")
        }
        sink.resume.signal()
        try check(group.wait(timeout: .now() + 5) == .success, "Producers did not proceed after the swap.")
        try check(writer.stop() == .complete, "Wait run failed to complete.")
        let snapshot = sink.snapshot
        let final = try require(snapshot.final, "Writer omitted final health.")
        try check(snapshot.rows.map { $0.payload.first! } == (holdsHostLock ? Array(0...5) : Array(0...4)),
                  "A producer overtook an earlier append.")
        try check(snapshot.gaps.isEmpty && final.waits >= 1 && final.waitNanoseconds > 0,
                  "Wait mode dropped a record or failed to measure waiting.")
    }

    private static func interruptWaiters(crashed: Bool) throws {
        let sink = Sink(.block)
        let writer = try blockWriter(lossless: true, sink: sink)
        defer { sink.resume.signal(); writer.stop() }
        let group = DispatchGroup()
        for index: UInt8 in 4...5 {
            DispatchQueue.global().async(group: group) {
                writer.record(.logs, [index])
            }
        }
        try awaitWaiters(2, writer)

        let stop = DispatchGroup()
        DispatchQueue.global().async(group: stop) { writer.stop(crashed: crashed) }
        try check(group.wait(timeout: .now() + 1) == .success, "Shutdown did not release producers before the sink.")
        sink.resume.signal()
        try check(stop.wait(timeout: .now() + 5) == .success, "Writer did not finish shutdown.")
        let snapshot = sink.snapshot
        let final = try require(snapshot.final, "Writer omitted final health.")
        try check(final.state == (crashed ? .appCrashed : .complete), "Writer used the wrong final state.")
        try check(final.stoppedSequence == 4 && final.waits == 2 && final.waitNanoseconds > 0,
                  "Shutdown or waiting lost its accounting.")
        try check(snapshot.rows.map(\.sequence) == [1, 2, 3, 4], "Shutdown changed previously queued records.")
        try check(snapshot.gaps.reduce(0) { $0 + $1.count } == (crashed ? 0 : 2),
                  "Shutdown did not apply the requested behavior to woken waiters.")
    }

    private static func writerFailure() throws {
        for failFinal in [false, true] {
            let sink = Sink(.fail, failFinal: failFinal)
            let callback = DispatchSemaphore(value: 0)
            let writer = try blockWriter(lossless: true, sink: sink, onFailure: { _ in callback.signal() })
            defer { sink.resume.signal(); writer.stop() }
            let group = DispatchGroup()
            for index: UInt8 in 4...5 {
                DispatchQueue.global().async(group: group) {
                    writer.record(.logs, [index])
                }
            }
            try awaitWaiters(2, writer)
            sink.resume.signal()
            try check(group.wait(timeout: .now() + 5) == .success, "Disk failure stranded the producers.")
            try check(writer.stop() == .recorderFailed, "Disk failure returned the wrong completion.")
            try check(!writer.record(.logs, [6]), "A failed writer accepted another record.")
            try check(callback.wait(timeout: .now()) == .success, "Stop returned before reporting disk failure.")
            try check(callback.wait(timeout: .now()) == .timedOut, "Writer reported disk failure twice.")
            let snapshot = sink.snapshot
            try check(snapshot.rows.isEmpty && snapshot.finishes == 1, "Writer did not try to persist one failure summary.")
            if failFinal {
                try check(snapshot.final == nil, "Disk failure recorded a summary despite a failed final write.")
            } else {
                let final = try require(snapshot.final, "Writer omitted the failure summary.")
                try check(final.state == .recorderFailed && final.stoppedSequence == 4 && final.committed == 0,
                          "Failure summary has the wrong state, sequence or commit count.")
                try check(final.dropped == dropCounts([.threads: 1, .turns: 3, .logs: 2]), "Failure summary missed lost batches or blocked producers.")
            }
        }
    }

    private static func peakDuringFinalDrain() throws {
        let buffer = ObserveBuffer(capacity: 256)
        let bytes = ObserveRecord([Int64](repeating: 0, count: 15)).bytes
        try bytes.withUnsafeBytes { payload in
            try check(buffer.append(.allocTotals, payload, wait: false) == .appended, "Missing first batch.")
            _ = buffer.swapBatch()
            buffer.stop(crashed: false)
            buffer.noteHeap(delta: 0, peakDelta: 4096)
            try check(buffer.append(.allocTotals, payload, wait: false) == .appended, "Dropped the final worker row.")
            buffer.didCommit()
            _ = buffer.swapBatch()
            buffer.didCommit()
            let final = buffer.seal()
            try check(final.rocPeakBytes == 4096 && final.committed == 2, "A committed worker row lost its peak.")
            buffer.noteHeap(delta: 0, peakDelta: 8192)
            try check(buffer.rocPeakBytes == 4096 && buffer.append(.allocTotals, payload, wait: false) == .closed,
                      "A worker changed the sealed capture.")
        }
    }

    private static func quitTallyDoesNotWait() throws {
        let sink = Sink(.block)
        let reserve = ObserveWriter.quitTallySize
        let writer = try ObserveWriter(lossless: true, capacity: 42 + reserve, quitReserve: reserve,
                                      makeSink: { sink })
        defer { sink.resume.signal(); writer.stop() }
        try check(writer.record(.threads, [0]), "Did not start a batch.")
        try check(sink.entered.wait(timeout: .now() + 5) == .success, "Writer has not started.")
        for i in UInt8(1)...3 {
            try check(writer.record(.turns, [i]), "Could not fill the ordinary capacity.")
        }
        let normal = DispatchGroup()
        DispatchQueue.global().async(group: normal) { writer.record(.logs, [1]) }
        try awaitWaiters(1, writer)
        let tally = ObserveRecord([Int64](repeating: 1, count: 15)).bytes
        try check(writer.record(.allocTotals, tally, mayWait: false), "A full buffer lost the final allocation row.")
        sink.resume.signal()
        try check(normal.wait(timeout: .now() + 5) == .success, "A normal producer did not wake.")
        try check(writer.stop() == .complete && sink.snapshot.gaps.isEmpty, "Shutdown lost allocation data.")
        try check(sink.snapshot.rows.first(where: { $0.family == .allocTotals })?.payload == tally,
                  "Missing or truncated final tally.")
    }

    private static func lateRow(crashed: Bool) throws {
        let sink = Sink(.block)
        let told = DispatchSemaphore(value: 0)
        let writer = try blockWriter(lossless: true, sink: sink, report: ObserveReport(path: "/test.db", write: { _ in told.signal() }))
        defer { sink.resume.signal(); writer.stop() }
        let before = HostClock.now()
        writer.recordLater(.mainThread, [7])
        writer.recordLater(.mainThread, [8])
        try check(HostClock.now() - before < 1_000_000_000 && writer.waitingProducers == 0, "A late row waited for the writer.")
        let stop = DispatchGroup()
        DispatchQueue.global().async(group: stop) { writer.stop(crashed: crashed) }
        // A crash prints the path at once, while the first transaction runs.
        if crashed { try check(told.wait(timeout: .now() + 5) == .success, "The writer never heard of the crash.") }
        sink.resume.signal()
        try check(stop.wait(timeout: .now() + 5) == .success, "The writer did not finish.")
        let snapshot = sink.snapshot
        try check(snapshot.rows.filter { $0.family == .mainThread }.map(\.payload) == [[7], [8]] && snapshot.gaps.isEmpty,
                  "A full buffer lost a row that was to come later: \(snapshot.rows), \(snapshot.gaps).")
        let sequences = snapshot.rows.map(\.sequence)
        try check(sequences == sequences.sorted() && Set(sequences).count == sequences.count, "Late rows broke the sequence: \(sequences).")
    }

    private static func pageCrashLog() throws {
        let sink = Sink(.block)
        let writer = try ObserveWriter(lossless: true, capacity: 256, makeSink: { sink })
        defer { sink.resume.signal(); writer.stop() }
        try check(writer.record(.threads, [0]), "Did not start a batch.")
        try check(sink.entered.wait(timeout: .now() + 5) == .success, "Writer has not started.")
        try check(writer.record(.turns, [UInt8](repeating: 0, count: 243)), "Could not fill the second buffer.")
        let logged = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            writer.recordLog("crashed", "page", thread: 1, ui: 1, at: 1, id: 1, turn: 2)
            logged.signal()
        }
        try check(logged.wait(timeout: .now() + 1) == .success, "Page crash log blocked before the fatal deadline.")
        sink.resume.signal()
        try check(writer.stop(crashed: true) == .appCrashed, "Lost the fatal ending.")
        try check(sink.snapshot.gaps.first?.family == .logs, "The lost crash record left no gap.")
    }

    private final class Messages: @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [String] = []
        func append(_ message: String) { lock.withLock { messages.append(message) } }
        var lines: [String] { lock.withLock { messages } }
    }

    private static func blockedDiagnostic() throws {
        for crash in [false, true] {
            let sink = Sink()
            let blocked = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
            let report = ObserveReport(path: "/test.db") { _ in
                blocked.signal()
                _ = resume.wait(timeout: .now() + 3)
            }
            let origin = DispatchTime.now().uptimeNanoseconds
            let clock = ObserveQuitClock(now: { sink.diagnosticTime(since: origin) },
                                         notice: 50_000_000, deadline: 100_000_000)
            let writer = try ObserveWriter(lossless: false, report: report, clock: clock, makeSink: { sink })
            defer { resume.signal() }
            let start = DispatchTime.now().uptimeNanoseconds
            let state = writer.stop(crashed: crash)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            try check(blocked.wait(timeout: .now() + 1) == .success, "No diagnostic was attempted.")
            try check(elapsed < 1_000_000_000, "A blocked diagnostic extended the deadline.")
            try check(state == (crash ? .appCrashed : .complete), "A blocked diagnostic changed the stored state.")
        }
    }

    private static func noticePrecedesSummary() throws {
        let sink = Sink(.block)
        let messages = Messages()
        let report = ObserveReport(path: "/test.db") { message in
            if message.contains("still writing") {
                sink.resume.signal()
                // Let the writer finish while the notice itself is stalled.
                let deadline = DispatchTime.now() + 2
                while sink.snapshot.finishes == 0 && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.001) }
                Thread.sleep(forTimeInterval: 0.01)
            }
            messages.append(message)
        }
        let clock = ObserveQuitClock(notice: 1_000_000, deadline: 5_000_000_000)
        let writer = try blockWriter(lossless: true, sink: sink, report: report, clock: clock)
        try check(writer.stop() == .complete, "A delayed notice prevented completion.")
        try check(messages.lines.count == 2 && messages.lines.last == "summary", "The backlog notice followed the summary.")
    }

    private static func blockedLosslessLimit() throws {
        let sink = Sink(.reachLimit)
        let messageStarted = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let limited = DispatchSemaphore(value: 0)
        let report = ObserveReport(path: "/test.db") { _ in
            messageStarted.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        let clock = ObserveQuitClock(notice: 50_000_000, deadline: 150_000_000)
        let writer = try blockWriter(lossless: true, sink: sink, report: report, clock: clock,
                                     onLimit: { limited.signal() })
        defer { release.signal() }
        sink.resume.signal()
        try check(messageStarted.wait(timeout: .now() + 2) == .success, "The summary did not start.")
        try check(limited.wait(timeout: .now() + 1) == .success, "Blocked stderr suppressed a fatal limit.")
        try check(writer.stop() == .outputLimit, "A successful spec could hide a lossless limit.")
    }

    private static func crashReplacesQueuedSummary() throws {
        let sink = Sink(.block)
        let messages = Messages()
        let release = DispatchSemaphore(value: 0)
        let report = ObserveReport(path: "/test.db") { message in
            if message.contains("still writing") {
                sink.resume.signal()
                _ = release.wait(timeout: .now() + 5)
            }
            messages.append(message)
        }
        let clock = ObserveQuitClock(notice: 50_000_000, deadline: 4_000_000_000)
        let writer = try blockWriter(lossless: true, sink: sink, report: report, clock: clock)
        defer { sink.resume.signal(); release.signal() }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { writer.stop(); done.signal() }
        let deadline = DispatchTime.now() + 2
        while !writer.hasPendingSummary && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.001) }
        try check(writer.hasPendingSummary, "No summary waiting behind the notice.")
        writer.stop(crashed: true, diagnostic: "fatal")
        release.signal()
        try check(done.wait(timeout: .now() + 2) == .success, "A queued summary held shutdown.")
        try check(messages.lines.count == 3 && messages.lines[1] == "fatal" &&
                  messages.lines[2] == "roc-native-macos: observatory capture at /test.db\n",
                  "A queued success replaced the crash path.")
    }

    private static func crashDuringSummaryDelivery() throws {
        let sink = Sink()
        let messages = Messages()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let report = ObserveReport(path: "/test.db") { message in
            if message == "summary" {
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
            }
            messages.append(message)
        }
        let clock = ObserveQuitClock(notice: 50_000_000, deadline: 4_000_000_000)
        let writer = try ObserveWriter(lossless: false, report: report, clock: clock, makeSink: { sink })
        defer { release.signal() }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { writer.stop(); done.signal() }
        try check(entered.wait(timeout: .now() + 2) == .success, "The summary did not enter its output callback.")
        writer.stop(crashed: true, diagnostic: "fatal")
        writer.stop(crashed: true)
        release.signal()
        try check(done.wait(timeout: .now() + 2) == .success, "A blocked summary held shutdown.")
        try check(Array(messages.lines.suffix(3)) == ["summary", "fatal",
                  "roc-native-macos: observatory capture at /test.db\n"],
                  "A crash during summary delivery did not report the path exactly once.")
    }

    /// Delay a readback or pause immediately after COMMIT. A separate
    /// SQLite connection checks that the timeout report matches the file.
    private final class DelayedSummary: ObserveSink {
        let database: ObserveDatabase
        let entered: DispatchSemaphore
        let resume: DispatchSemaphore
        let afterCommit: Bool
        init(_ output: ObserveOutput, _ entered: DispatchSemaphore, _ resume: DispatchSemaphore,
             afterCommit: Bool) throws {
            self.afterCommit = afterCommit
            database = try ObserveDatabase(output: output, options: .init(), ui: 1,
                                           origin: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
            self.entered = entered
            self.resume = resume
        }

        func write(_ batch: ObserveBatch) throws -> Bool { try database.write(batch) }
        func finish(_ final: ObserveFinal, deferCompletion: Bool) throws {
            try database.finish(final, deferCompletion: deferCompletion)
        }
        private func stall() {
            entered.signal()
            _ = resume.wait(timeout: .now() + 5)
        }
        func summary() throws -> String? {
            if !afterCommit { stall() }
            return try database.summary()
        }
        func publishCompletion() throws {
            try database.publishCompletion()
            if afterCommit { stall() }
        }
        func markIncomplete(_ state: ObserveWriterState) throws { try database.markIncomplete(state) }
    }

    private static func summaryDeadline(afterCommit: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = try ObserveOutput.reserve(folder.appendingPathComponent("blocked.db").path)
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let messages = Messages()
        let diagnostic = DispatchSemaphore(value: 0)
        let report = ObserveReport(path: out.path) { message in
            messages.append(message)
            if message.contains("quit deadline expired") { diagnostic.signal() }
        }
        let clock = ObserveQuitClock(notice: 5_000_000, deadline: 100_000_000)
        let writer = try ObserveWriter(lossless: true, report: report, clock: clock,
                                       makeSink: { try DelayedSummary(out, entered, resume, afterCommit: afterCommit) })
        defer { resume.signal() }
        try check(writer.stop() == nil, "A stalled readback did not time out.")
        try check(entered.wait(timeout: .now()) == .success, "The test never reached the summary readback.")
        // The shutdown budget is independent of the output queue.
        // Synchronize with that queue before inspecting its messages.
        try check(diagnostic.wait(timeout: .now() + 2) == .success, "Missing timeout diagnostic.")
        let reader = try SqliteLibrary(path: out.path, flags: SqliteLibrary.reader)
        func storedState() throws -> String? {
            let query = try reader.prepare("SELECT value FROM metadata WHERE key='final_state'")
            return try query.step() ? query.text(0) : nil
        }
        let cpu = try reader.prepare("SELECT status FROM measurement_status WHERE family='thread_samples'")
        try check(try cpu.step() && cpu.text(0) == (afterCommit ? "complete" : "partial"),
                  "Thread sample status did not follow the capture's publication.")
        _ = try cpu.step()
        if afterCommit {
            try check(try storedState() == "complete", "An independent reader did not see the published state.")
            try check(messages.lines.last?.contains("check final_state") == true &&
                      !messages.lines.contains(where: { $0.contains("recorder_failed") }),
                      "Shutdown claimed that an in-flight commit failed.")
            resume.signal()
            try check(writer.stop() == .complete, "A committed database was downgraded after publication.")
            try check(try storedState() == "complete" && messages.lines.count == 2, "A late writer revised its verdict.")
            return
        }
        try check(try storedState() == "recording", "A blocked summary exposed a premature success.")
        resume.signal()
        try check(writer.stop() == .recorderFailed, "A late readback lost the timeout.")
        try check(try storedState() == "recorder_failed", "The late reader published a clean shutdown.")
        try check(messages.lines.count == 2 && messages.lines.last?.contains("capture incomplete") == true,
                  "The timed-out readback printed a late success.")
    }

    private static func delayedQuit(expire: Bool) throws {
        let sink = Sink(.block)
        let messages = Messages()
        let report = ObserveReport(path: "/test.db") { message in
            messages.append(message)
            if !expire, message.contains("still writing") { sink.resume.signal() }
        }
        let clock = ObserveQuitClock(notice: 1_000_000, deadline: expire ? 5_000_000 : 5_000_000_000)
        let writer = try blockWriter(lossless: true, sink: sink, report: report, clock: clock)
        defer { sink.resume.signal(); writer.stop() }
        let result = writer.stop()
        let notice = "roc-native-macos: observatory still writing about 1 MiB of records\n"
        if expire {
            try check(result == nil, "The blocked writer did not time out.")
            sink.resume.signal()
            // Waiting for the writer here belongs to the test, after the
            // caller's deadline. Its late commit must not report success.
            let end = DispatchTime.now() + 5
            while sink.snapshot.finishes == 0, DispatchTime.now() < end { Thread.sleep(forTimeInterval: 0.001) }
            try check(writer.stop() == .recorderFailed && sink.snapshot.final?.state == .recorderFailed,
                      "A late writer claimed a complete session.")
            try check(messages.lines == [notice, ObserveSummary.incomplete("/test.db", status: "recorder_failed (quit deadline expired)")],
                      "A timeout must report only the notice, incomplete status and path.")
        } else {
            try check(result == .complete && writer.stop() == .complete, "The slow writer failed to finish.")
            try check(messages.lines == [notice, "summary"], "A successful slow quit should summarize exactly once.")
        }
    }

    private static func crashDeadline() throws {
        let sink = Sink(.block)
        let messages = Messages()
        try check(ObserveQuitClock().notice == 2_000_000_000, "A crash waits \(ObserveQuitClock().notice) ns for the writer.")
        let writer = try blockWriter(lossless: true, sink: sink,
                                     report: ObserveReport(path: "/test.db", write: { messages.append($0) }),
                                     clock: ObserveQuitClock(notice: 50_000_000))
        defer { sink.resume.signal(); writer.stop() }
        let before = DispatchTime.now().uptimeNanoseconds
        try check(writer.stop(crashed: true) == nil, "Crash wait completed while the first transaction was blocked.")
        let elapsed = DispatchTime.now().uptimeNanoseconds - before
        try check((50_000_000...1_000_000_000).contains(elapsed), "Crash deadline was \(elapsed) ns.")
        sink.resume.signal()
        try check(writer.stop() == .appCrashed, "Writer lost the crash state when its transaction finished.")
        try check(messages.lines == ["roc-native-macos: observatory capture at /test.db\n"], "A crash must print only the path.")
        try check(sink.snapshot.rows.map(\.sequence) == [1, 2, 3, 4], "Writer lost buffered rows after the deadline.")
    }

    private static func stress(lossless: Bool) throws {
        let sink = Sink()
        let writer = try ObserveWriter(lossless: lossless, capacity: 4096, makeSink: { sink })
        defer { writer.stop() }
        let group = DispatchGroup()
        let total = 6_000
        for producer in 0..<3 {
            DispatchQueue.global().async(group: group) {
                for index in stride(from: producer, to: total, by: 3) {
                    let payload = [UInt8(truncatingIfNeeded: index), UInt8(truncatingIfNeeded: index >> 8)]
                    writer.record(.transitions, payload)
                }
            }
        }
        try check(group.wait(timeout: .now() + 20) == .success, "Stress producers did not finish.")
        try check(writer.stop() == .complete, "Stress writer did not finish.")
        let snapshot = sink.snapshot
        let final = try require(snapshot.final, "Writer omitted final health.")
        let sequences = snapshot.rows.map(\.sequence)
        try check(zip(sequences, sequences.dropFirst()).allSatisfy { $0.0 < $0.1 },
                  "Transactions reordered or duplicated sequences.")
        let payloads = snapshot.rows.map { Int($0.payload[0]) | Int($0.payload[1]) << 8 }
        try check(Set(payloads).count == payloads.count && payloads.allSatisfy { (0..<total).contains($0) },
                  "Draining buffer bytes were overwritten.")
        let drops = snapshot.gaps.reduce(0) { $0 + $1.count }
        try check(sequences.count + Int(drops) == total && final.dropped[4] == drops,
                  "Committed rows and gaps do not account for all arrivals.")
        try check(final.committed == sequences.count && final.stoppedSequence == total && final.peakBytes <= 4096,
                  "Final health lost commits, sequence numbers or the buffer bound.")
        if lossless {
            try check(sequences == Array(1...Int64(total)) && drops == 0, "Lossless recording lost records.")
        }
    }

    private static func frameLimit() throws {
        let sink = Sink()
        let writer = try ObserveWriter(lossless: true, makeSink: { sink })
        defer { writer.stop() }
        let maximum = 64 * 1024 - 13
        try check(writer.record(.transitions, [UInt8](repeating: 5, count: maximum)), "64 KiB frame was rejected.")
        try check(!writer.record(.transitions, [UInt8](repeating: 6, count: maximum + 1)), "Oversized frame was accepted.")
        try check(writer.stop() == .complete, "Oversized frame stopped the writer.")
        let snapshot = sink.snapshot
        try check(snapshot.rows.first?.payload.count == maximum && snapshot.gaps.first?.count == 1,
                  "Wrong committed length or missing oversize gap.")
    }

    private static func outputLimit() throws {
        for lossless in [false, true] {
            let sink = Sink(.reachLimit)
            let callback = DispatchSemaphore(value: 0)
            let releaseCallback = DispatchSemaphore(value: 0)
            let messages = Messages()
            let report = ObserveReport(path: "/test.db", write: { messages.append($0) })
            let writer = try blockWriter(lossless: lossless, sink: sink, report: report, onLimit: {
                if sink.snapshot.final?.state == .outputLimit && messages.lines == ["summary"] { callback.signal() }
                _ = releaseCallback.wait(timeout: .now() + 5)
            })
            defer { sink.resume.signal(); releaseCallback.signal(); writer.stop() }
            let group = DispatchGroup()
            if lossless {
                DispatchQueue.global().async(group: group) { writer.record(.logs, [5]) }
                try awaitWaiters(1, writer)
            }
            try check(!writer.record(.turns, [4], mayWait: false), "Expected an interleaved gap.")
            sink.resume.signal()
            try check(group.wait(timeout: .now() + 5) == .success, "Size limit did not wake producers.")
            try check(callback.wait(timeout: .now() + 5) == .success, "Size limit callback preceded finalization or the summary.")
            let stop = DispatchGroup()
            DispatchQueue.global().async(group: stop) { writer.stop() }
            try check(stop.wait(timeout: .now() + 0.1) == .timedOut, "Stop returned before the size limit callback.")
            releaseCallback.signal()
            try check(stop.wait(timeout: .now() + 5) == .success, "Stop did not return after the size limit callback.")
            try check(writer.stop() == .outputLimit, "Writer did not stop at the size limit.")
            try check(!writer.record(.logs, [6]), "Writer accepted a record after the size limit.")
            try check(callback.wait(timeout: .now()) == .timedOut, "Writer reported the size limit twice.")
            let snapshot = sink.snapshot
            try check(snapshot.rows.map(\.sequence) == [1] && snapshot.finishes == 1, "Size limit committed extra records.")
            let gap = try require(snapshot.gaps.first, "Size limit discarded the pending records without a gap.")
            try check(gap.family == .turns && gap.first == 2 && gap.last == 5 && gap.count == 4,
                      "Size limit did not coalesce pending rows and drops.")
        }
    }

    private static func startupFailure() throws {
        let callback = DispatchSemaphore(value: 0)
        do {
            let writer = try ObserveWriter(lossless: true, makeSink: { throw DiskFull() },
                                           reportFailure: { _ in callback.signal() })
            writer.stop()
            throw ItfProblem("Writer silently accepted a failing factory")
        } catch is DiskFull {
            try check(callback.wait(timeout: .now() + 0.05) == .timedOut, "Startup error was also reported as a runtime failure.")
        }
    }
}

extension ObserveWriterModelTests {
    private struct ModelRow: Equatable {
        let sequence: Int64
        let family: ObserveFamily

        init(_ sequence: Int64, _ family: ObserveFamily) {
            self.sequence = sequence
            self.family = family
        }

        init(_ value: ItfValue) throws {
            guard case .tuple(let parts) = value, parts.count == 2,
                  let number = parts[0].int else { throw ItfProblem("Invalid modeled row") }
            self.init(Int64(number), try ObserveWriterModelTests.family(parts[1]))
        }
    }

    // Replay drives the same swap, finish and append operations that are
    // protected by the writer mutex. MBT controls when a broadcast recipient
    // runs. The threaded witnesses exercise the actual condition variable.
    private final class Replay {
        private let buffer = ObserveBuffer(capacity: 42)
        private var batch: ObserveBatch?
        private var lossless = false
        private var received: [ModelRow] = []
        private var gapCount = 0
        private var quit = ObserveQuit()
        private var waiting: Set<ItfValue> = []
        private var ready: Set<ItfValue> = []

        private func append(_ thread: Int, _ family: ObserveFamily) -> ObserveBuffer.Append {
            [family.rawValue].withUnsafeBytes { buffer.append(family, $0, wait: lossless && thread != 3) }
        }

        private func broadcast() {
            ready.formUnion(waiting)
            waiting.removeAll()
        }

        func apply(_ step: ItfTrace.State) throws {
            switch step.action {
            case "init", "takeHostLock", "releaseHostLock", "reload", "waitExpired", "done":
                break
            case "start":
                guard case .bool(let shouldWait) = step.picks["shouldWait"] else { throw ItfProblem("Missing pressure") }
                lossless = shouldWait
            case "record", "waitForRoom":
                let thread = try integer(step.picks["thread"])
                let kind = try family(step.picks["family"])
                let disposition = append(thread, kind)
                if step.action == "waitForRoom" {
                    guard disposition == .wait else { throw ItfProblem("Producer failed to wait") }
                    buffer.countWait()
                    waiting.insert(.tuple([.int(thread), .int(Int(kind.rawValue))]))
                } else if disposition == .wait {
                    throw ItfProblem("Producer unexpectedly waited")
                }
            case "wake":
                guard let producer = step.picks["producer"], case .tuple(let parts) = producer, parts.count == 2,
                      ready.remove(producer) != nil else { throw ItfProblem("Producer did not receive a wake") }
                if try append(integer(parts[0]), family(parts[1])) == .wait { waiting.insert(producer) }
            case "swap":
                guard batch == nil, buffer.hasBatch else { throw ItfProblem("Invalid batch swap") }
                batch = buffer.swapBatch()
                broadcast()
            case "commit":
                guard let detached = batch else { throw ItfProblem("Commit without a batch") }
                decoded(detached).forEach { received.append($0) }
                gapCount += detached.gaps.reduce(0) { $0 + Int($1.count) }
                buffer.didCommit()
                batch = nil
            case "stop", "crash":
                _ = quit.begin(crashed: step.action == "crash")
                buffer.stop(crashed: step.action == "crash")
                broadcast()
            case "stillWriting":
                guard quit.stillWriting() else { throw ItfProblem("Invalid backlog notice") }
            case "giveUp":
                guard quit.giveUp() else { throw ItfProblem("Quit deadline outside wait") }
                buffer.giveUp()
            case "beginPublication":
                guard buffer.sealed, buffer.ending == .complete, quit.beginPublication() else {
                    throw ItfProblem("Invalid start of completion publication")
                }
            case "publicationUnknown":
                guard quit.publicationUnknown() else { throw ItfProblem("No publication pending at the quit deadline") }
            case "finishPublication":
                guard quit.publishing else { throw ItfProblem("No publication to complete") }
                quit.endPublication()
                _ = quit.summarize()
            case "publicationFailed":
                guard quit.publishing else { throw ItfProblem("No publication to fail") }
                quit.endPublication()
                buffer.fail()
            case "summarize":
                guard buffer.sealed, quit.summarize() else { throw ItfProblem("Invalid summary") }
            case "writerFailed":
                buffer.fail()
                batch = nil
                broadcast()
            case "outputLimit":
                buffer.outputLimit()
                broadcast()
            case "finalize":
                guard buffer.ending != nil, !buffer.hasBatch, batch == nil else {
                    throw ItfProblem("Finalize before the writer drained")
                }
                _ = buffer.seal()
            default:
                throw ItfProblem("Unknown action \(step.action)")
            }
        }

        private func decoded(_ batch: ObserveBatch) -> [ModelRow] {
            var rows: [ModelRow] = []
            batch.forEachRecord { family, seq, payload in
                precondition(payload.elementsEqual([family.rawValue]))
                rows.append(ModelRow(seq, family))
            }
            return rows
        }

        func state(projecting model: [String: ItfValue]) throws -> (ItfValue, ItfValue) {
            func modelRows(_ key: String) throws -> [ModelRow] {
                guard case .list(let values) = model[key] else { throw ItfProblem("Missing modeled rows in \(key)") }
                return try values.map(ModelRow.init)
            }
            func records(_ rows: [ModelRow]) -> ItfValue {
                .list(rows.map { .tuple([.int(Int($0.sequence)), .int(Int($0.family.rawValue))]) })
            }
            func gaps(_ ranges: [ObserveGap]) -> ItfValue {
                .list(ranges.map {
                    .tuple([.int(Int($0.family.rawValue)), .int(Int($0.first)), .int(Int($0.last)), .int(Int($0.count))])
                })
            }
            func modeledGaps(_ rows: [ModelRow]) -> [ObserveGap] {
                ObserveFamily.allCases.compactMap { family in
                    let sequences = rows.filter { $0.family == family }.map(\.sequence)
                    guard let first = sequences.min(), let last = sequences.max() else { return nil }
                    return ObserveGap(family: family, first: first, last: last, count: Int64(sequences.count))
                }
            }
            let modelDrops = try modelRows("gaps") + modelRows("drainingGaps") + modelRows("writtenGaps") + modelRows("lost")
            guard case .list(let rejected) = model["rejectedAfterFailure"], case .variant(let finalState, _) = model["finalState"],
                  case .variant(let phase, _) = model["phase"] else { throw ItfProblem("Missing modeled final accounting") }
            let dropCounts = ObserveFamily.allCases.map { kind in
                ItfValue.int(modelDrops.filter { $0.family == kind }.count + rejected.filter { $0.int == Int(kind.rawValue) }.count)
            }
            let ending: String
            switch buffer.ending {
            case .complete: ending = "Complete"
            case .appCrashed: ending = "AppCrashed"
            case .outputLimit: ending = "OutputLimit"
            case .recorderFailed: ending = "RecorderFailed"
            case nil: ending = "Open"
            }
            let pending = buffer.pendingBatch
            let swift: ItfValue = .record([
                "active": records(decoded(pending)), "draining": records(batch.map(decoded) ?? []),
                "committed": records(received), "gaps": gaps(pending.gaps), "drainingGaps": gaps(batch?.gaps ?? []),
                "gapCount": .int(gapCount), "dropped": .list(buffer.dropped.map { .int(Int($0)) }),
                "waiting": .set(waiting), "ready": .set(ready), "sealed": .bool(buffer.sealed),
                "waits": .int(Int(buffer.waits)), "sequence": .int(Int(buffer.sequence)),
                "stoppedSequence": .int(Int(buffer.stoppedSequence)), "ending": .text(ending),
                "committedCount": .int(Int(buffer.committed)),
                "quitting": .bool(quit.quitting), "noticed": .bool(quit.noticed),
                "gaveUp": .bool(quit.gaveUp), "pathPrinted": .bool(quit.pathPrinted),
                "publishing": .bool(quit.publishing), "publicationUnconfirmed": .bool(quit.publicationUnconfirmed),
                "summaries": .int(quit.summarized ? 1 : 0),
            ])
            let expected: ItfValue = .record([
                "active": records(try modelRows("active")), "draining": records(try modelRows("draining")),
                "committed": records(try modelRows("committed")), "gaps": gaps(modeledGaps(try modelRows("gaps"))),
                "drainingGaps": gaps(modeledGaps(try modelRows("drainingGaps"))),
                "gapCount": .int(try modelRows("writtenGaps").count), "dropped": .list(dropCounts),
                "waiting": try require(model["waiting"], "Missing model waiting set."),
                "ready": try require(model["ready"], "Missing model ready set."), "sealed": .bool(phase == "Final"),
                "waits": .int(try integer(model["waits"])), "sequence": .int(try integer(model["sequence"])),
                "stoppedSequence": .int(try integer(model["stoppedSequence"])), "ending": .text(finalState),
                "committedCount": .int(try modelRows("committed").count),
                "quitting": try require(model["quitting"], "Missing quitting flag."),
                "noticed": try require(model["noticed"], "Missing notice flag."),
                "gaveUp": try require(model["gaveUp"], "Missing quit deadline flag."),
                "publishing": try require(model["publishing"], "Missing pending publication flag."),
                "publicationUnconfirmed": try require(model["publicationUnconfirmed"], "Missing unconfirmed publication flag."),
                "pathPrinted": try require(model["pathPrinted"], "Missing path flag."),
                "summaries": try require(model["summaries"], "Missing summary count."),
            ])
            return (expected, swift)
        }
    }

    private nonisolated static func integer(_ value: ItfValue?) throws -> Int {
        guard let result = value?.int else { throw ItfProblem("Expected an integer MBT value") }
        return result
    }

    private nonisolated static func family(_ value: ItfValue?) throws -> ObserveFamily {
        guard let byte = try UInt8(exactly: integer(value)), let result = ObserveFamily(rawValue: byte) else {
            throw ItfProblem("Unknown family")
        }
        return result
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let driver = Replay()
        var observed: ItfValue?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let variables) = step.values, case .record(let state) = variables["state"],
                      (step.action == "init") == (index == 0) else {
                    throw ItfProblem("Expected a writer state with init only at step 0")
                }
                let checkpoint = ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: observed, stopped: true)
                try report(.step(checkpoint.description))
                try driver.apply(step)
                let (modelState, swiftState) = try driver.state(projecting: state)
                expected = modelState.description
                observed = swiftState
                guard modelState == swiftState else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }
}
