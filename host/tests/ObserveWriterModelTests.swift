import Foundation

@MainActor
enum ObserveWriterModelTests {
    static let model = "observe_writer"
    static let cases = [
        Case("ObserveWriterModelTests.fullBufferLeavesGapTest") { try fillBuffer(lossless: false) },
        Case("ObserveWriterModelTests.producerWaitsThenSwapTest") { try waitForSwap(holdsHostLock: false) },
        Case("ObserveWriterModelTests.waiterHoldsHostLockTest") { try waitForSwap(holdsHostLock: true) },
        Case("ObserveWriterModelTests.crashWithProducersWaitingTest") { try interruptWaiters(crashed: true) },
        Case("ObserveWriterModelTests.stopWithProducersWaitingTest") { try interruptWaiters(crashed: false) },
        Case("ObserveWriterModelTests.writerFailsWithProducersWaitingTest") { try writerFailure() },
        Case("ObserveWriterModelTests.noWaitThreadDropsUnderWaitTest") { try fillBuffer(lossless: true) },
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

        func finish(_ result: ObserveFinal) throws {
            try lock.withLock {
                finishCount += 1
                if failFinal { throw ItfProblem("Simulated failure writing final metadata") }
                final = result
            }
        }

        var snapshot: (rows: [Row], gaps: [ObserveGap], final: ObserveFinal?, finishes: Int) {
            lock.withLock { (rows, gaps, final, finishCount) }
        }
    }

    // A record with one payload byte occupies 14 bytes. Block the first
    // transaction, then fill the active buffer independently of the sink.
    private static func blockWriter(lossless: Bool, sink: Sink,
                                    onFailure: @escaping @Sendable (String) -> Void = { _ in },
                                    onLimit: @escaping @Sendable () -> Void = {}) throws -> ObserveWriter {
        let writer = try ObserveWriter(lossless: lossless, capacity: 42, makeSink: { sink },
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

    private static func fillBuffer(lossless: Bool) throws {
        let sink = Sink(.block)
        let writer = try blockWriter(lossless: lossless, sink: sink)
        defer { sink.resume.signal(); writer.stop() }
        try check(!writer.record(.logs, [4], mayWait: !lossless), "An overfilled buffer accepted a record.")
        try check(!writer.record(.turns, [5], mayWait: !lossless), "An overfilled buffer accepted a second family.")
        try check(!writer.record(.logs, [6], mayWait: !lossless), "An overfilled buffer accepted a third record.")
        sink.resume.signal()
        try check(writer.stop() == .complete, "Drop run failed to complete.")
        let snapshot = sink.snapshot
        let final = try require(snapshot.final, "Writer omitted final health.")
        try check(snapshot.rows.map(\.sequence) == [1, 2, 3, 4], "Committed records are missing or reordered.")
        try check(final.stoppedSequence == 7 && final.waits == 0, "Drop mode did not account for every arrival.")
        try check(final.dropped == [0, 0, 1, 2, 0] && snapshot.finishes == 1, "Wrong drop counts or duplicate finish.")
        let logGap = try require(snapshot.gaps.first { $0.family == .logs }, "Missing log gap.")
        try check(logGap.first == 5 && logGap.last == 7 && logGap.count == 2, "Wrong log gap bounds.")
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
                try check(final.dropped == [1, 0, 3, 2, 0], "Failure summary missed lost batches or blocked producers.")
            }
        }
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

    private static func crashDeadline() throws {
        let sink = Sink(.block)
        let writer = try blockWriter(lossless: true, sink: sink)
        defer { sink.resume.signal(); writer.stop() }
        let before = DispatchTime.now().uptimeNanoseconds
        try check(writer.stop(crashed: true) == nil, "Crash wait completed while the first transaction was blocked.")
        let elapsed = DispatchTime.now().uptimeNanoseconds - before
        try check((1_750_000_000...3_000_000_000).contains(elapsed), "Crash deadline was \(elapsed) ns.")
        sink.resume.signal()
        try check(writer.stop() == .appCrashed, "Writer lost the crash state when its transaction finished.")
        try check(sink.snapshot.rows.map(\.sequence) == [1, 2, 3, 4], "Writer lost buffered rows after the deadline.")
    }

    private static func stress(lossless: Bool) throws {
        let sink = Sink()
        let writer = try ObserveWriter(lossless: lossless, capacity: 4096, makeSink: { sink })
        defer { writer.stop() }
        let group = DispatchGroup()
        let total = 20_000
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
            let writer = try blockWriter(lossless: lossless, sink: sink, onLimit: {
                if sink.snapshot.final?.state == .outputLimit { callback.signal() }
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
            try check(callback.wait(timeout: .now() + 5) == .success, "Size limit callback preceded finalization.")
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
                buffer.stop(crashed: step.action == "crash")
                broadcast()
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
