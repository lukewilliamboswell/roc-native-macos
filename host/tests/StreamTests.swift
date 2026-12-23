import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost
import Synchronization

/// Streams of real jobs, and the pace at which the page takes their updates.
@MainActor
enum StreamTests {
    static let cases: [Case] = [
        Case("StreamTests.everyUpdateInOrder", everyUpdateInOrder),
        Case("StreamTests.heldAnswerMessages") {
            try check(!HeldAnswerText.isLate(29_999_999_999) && HeldAnswerText.isLate(30_000_000_000), "The wait ends after 30 s.")
            try check(HeldAnswerText.late(for: "count") == "waited 30 s for count", "The late message is another.")
            try check(HeldAnswerText.found([]) == "no open request that the hold covers" && HeldAnswerText.found(["a"]) == "1 open request: 1 a", "A short list is wrong.")
            let twenty = (1...20).map { "\($0) a" }.joined(separator: ", ")
            try check(HeldAnswerText.found(Array(repeating: "a", count: 20)) == "20 open requests: \(twenty)", "Twenty are all named.")
            try check(HeldAnswerText.found(Array(repeating: "a", count: 23)) == "23 open requests: \(twenty) and 3 more", "The rest is not counted.")
        },
        Case("StreamTests.busyPageMakesTheJobWait", sanitizerSkip: .signalHandlerLongJump, busyPageMakesTheJobWait),
        Case("StreamTests.timeoutGivesWhatWasSent", sanitizerSkip: .signalHandlerLongJump, timeoutGivesWhatWasSent),
        Case("StreamTests.aSavingJobEndsWithoutAPage", aSavingJobEndsWithoutAPage),
        Case("StreamTests.aHoldKeepsATakeThatIsDue", aHoldKeepsATakeThatIsDue),
        Case("StreamTests.onlyTheHeldClockRestsAStream", onlyTheHeldClockRestsAStream),
        Case("StreamTests.recordedStateIsAfterItsStep", recordedStateIsAfterItsStep),
        Case("StreamTests.streamsShareAWake", sanitizerSkip: .signalHandlerLongJump, streamsShareAWake),
        Case("StreamTests.aWakeWithAnUpdateIsNotIdle", sanitizerSkip: .signalHandlerLongJump, aWakeWithAnUpdateIsNotIdle),
        Case("StreamTests.aWaitThatDoesNotMatterWakesNobody", aWaitThatDoesNotMatterWakesNobody),
        Case("StreamTests.aReleaseGoesByTheRequests", sanitizerSkip: .signalHandlerLongJump, aReleaseGoesByTheRequests),
        Case("StreamTests.aSpecGivesOneHeldAnswer", sanitizerSkip: .signalHandlerLongJump, aSpecGivesOneHeldAnswer),
        Case("StreamTests.aHeldAnswerNeedsNoOther", sanitizerSkip: .signalHandlerLongJump, aHeldAnswerNeedsNoOther),
        Case("StreamTests.aLateHoldCountsNothing", aLateHoldCountsNothing),
        Case("StreamTests.oneTurnAFrame", oneTurnAFrame),
        Case("StreamTests.manyStreamsShareTheirPasses", manyStreamsShareTheirPasses),
    ]

    /// A stream's request, or that of a job with one answer.
    private static func request(_ id: UInt64, updates: UInt32, timeout: UInt32 = 0, streams: Bool = true, saves: Bool = false) -> [UInt8] {
        var body: [UInt8] = streams ? [0] : []  // keep every update
        Wire.putStr(&body, "send")
        Wire.putU32(&body, 4)  // input byte count
        Wire.putU32(&body, updates)
        for word in [0, timeout, 0] { Wire.putU32(&body, word) }  // files, timeout, memory limit
        body += [saves ? 2 : 1, 1, 0]  // quit, cancel, preparation
        return ServiceTableTests.effect(id, kind: streams ? 184 : 8, body: body)
    }

    private static func withStream(_ updates: UInt32, timeout: UInt32 = 0, streams: UInt64 = 1, saves: Bool = false,
                                   job: @escaping @convention(c) (RocList, RocList) -> RocList = roc_test_sending_job,
                                   _ body: (Host, WorkService) throws -> Void) throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try ServiceTableTests.recording(configure: { $0.workCall = job }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = Int(streams)
            host.requests.specWork = RequestCounts()
            host.apply([0] + (0..<streams).flatMap { request($0 + 1, updates: updates, timeout: timeout, saves: saves) }, layout: false)
            try body(host, service)
        }
    }

    private static func wait(_ why: String, until done: () -> Bool) throws {
        let began = HostClock.now()
        while !done(), HostClock.now() - began < 60_000_000_000 {
            _ = CFRunLoopRunInMode(.defaultMode, 0.005, true)
        }
        try check(done(), why)
    }

    /// Wait on this thread, so the page has no turn meanwhile.
    private static func untilFull(_ service: WorkService) throws -> WorkJob {
        service.pumpWork()
        let job = try require(service.work.jobs.values.first, "No job runs.")
        let stream = try require(job.stream, "The job has no stream.")
        let began = HostClock.now()
        while !stream.isFull, HostClock.now() - began < 60_000_000_000 { usleep(1_000) }
        try check(stream.isFull && stream.unread.queued == StreamQueue.mostUpdates, "The job did not wait: \(stream.unread)")
        return job
    }

    /// The numbers in each frame. The end of the stream has none.
    private static func frames(end: UInt16 = 10) throws -> [[UInt32]] {
        try ServiceTableTests.received.map { frame in
            var bytes = Reader(frame.bytes)
            _ = bytes.u8()
            let isLast = bytes.u8() == 1, tag = bytes.u16()
            try check(tag == (isLast ? end : 192), "A frame has the tag \(tag).")
            _ = bytes.u32()
            _ = bytes.u32()
            if isLast { return [] }
            return (0..<bytes.u32()).map { _ in
                _ = bytes.u32()
                return bytes.u32()
            }
        }
    }

    private static func everyUpdateInOrder() throws {
        try withStream(1_000) { host, _ in
            try wait("The stream did not end.") { host.pending.requests == 0 }
            let frames = try frames()
            try check(frames.last == [] && frames.dropLast().allSatisfy { !$0.isEmpty && $0.count <= StreamQueue.mostUpdates },
                      "The end was not last, or a frame had more than the limit: \(frames.map(\.count))")
            try check(frames.flatMap { $0 } == Array(0..<1_000), "An update was lost, repeated or late.")
        }
    }

    /// The page doesn't run at all, as while an app reacts slowly. The job stops
    /// at the limit and holds no more memory. It goes on after the page's turn.
    private static func busyPageMakesTheJobWait() throws {
        try withStream(.max) { host, service in
            _ = try untilFull(service)
            try check(ServiceTableTests.received.isEmpty, "The page had a turn while it was busy.")
            try wait("The job did not go on.") { ServiceTableTests.received.count >= 3 }
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            let seen = ServiceTableTests.received.count
            try wait("The job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 && host.pending.requests == 0 }
            try check(ServiceTableTests.received.count == seen, "An update came after the cancel.")
            let numbers = try frames().flatMap { $0 }
            try check(numbers == Array(0..<UInt32(numbers.count)), "An update was lost, repeated or late.")
        }
    }

    /// The job's time is over while it waits for room. The page gets what the job
    /// sent, then the timeout, and nothing after it.
    private static func timeoutGivesWhatWasSent() throws {
        try withStream(.max, timeout: 60_000) { host, service in
            let job = try untilFull(service)
            service.endOverdue(at: job.end(after: 60_000))
            try wait("The job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 && host.pending.requests == 0 }
            let given = try frames(end: 7)
            try check(given == [Array(0..<UInt32(StreamQueue.mostUpdates)), []],
                      "The page did not get what the job sent and then the end: \(given.map(\.count))")
        }
    }

    /// The app is certain to end, and nobody reads the updates. The job that waits
    /// for room saves, so it goes on to its end.
    private static func aSavingJobEndsWithoutAPage() throws {
        try withStream(1_000, saves: true) { _, service in
            _ = try untilFull(service)
            service.stopStarting()
            try wait("The job did not end: \(service.updatedJobSummary())") { service.work.jobs.isEmpty }
            try check(ServiceTableTests.received.count == 1, "An update reached the page after its end.")
        }
    }

    /// The take of the second frame waits for its time when a spec begins to hold
    /// the answers. It comes with the others when the spec releases them.
    private static func aHoldKeepsATakeThatIsDue() throws {
        try withStream(1_000) { host, service in
            try wait("No take was due.") { service.work.pace.isDue }
            let seen = ServiceTableTests.received.count
            service.work.heldAnswers = HeldAnswers()
            let stream = try require(service.work.jobs.values.first?.stream, "The stream has ended.")
            try wait("The take was not tried.") { !service.work.pace.isDue && stream.isFull }
            for _ in 0..<5 { _ = CFRunLoopRunInMode(.defaultMode, 0.005, true) }
            try check(seen > 0 && ServiceTableTests.received.count == seen, "An update arrived while the answers were held.")
            service.releaseHeldAnswers { host.answeringTogether(limit: .max, $0) }
            try check(ServiceTableTests.received.count == seen + 1, "The release did not give the updates.")
            try wait("The stream did not end.") { host.pending.requests == 0 }
            try check(try frames().flatMap { $0 } == Array(0..<1_000), "An update was lost, repeated or late.")
        }
    }

    /// Await-work goes on past a stream only when nothing can come before the spec
    /// moves the clock. A sleep by the Mac's own clock ends by itself, and a job that
    /// looks again can find at any time what it waits for.
    private static func onlyTheHeldClockRestsAStream() throws {
        roc_test_naps_begin(60_000)
        try withStream(1, job: roc_test_napping_job) { host, service in
            try wait("The job did not sleep: \(service.updatedJobSummary())") { service.isAtRest() }
            try check(service.restingWork == nil, "A stream was at rest while its clock went on.")
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            try wait("The job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 }
        }
        try withStream(1, job: roc_test_napping_job) { host, service in
            service.holdClock()
            defer { zl_hold(0) }
            try wait("The stream was not at rest: \(service.updatedJobSummary())") { service.restingWork == .streams }
            try check(service.moveClock(by: 60_000), "The clock did not move.")
            try wait("The stream did not end: \(service.updatedJobSummary())") { host.pending.requests == 0 }
        }
        roc_test_looks_begin()
        try withStream(1, job: roc_test_looking_job) { host, service in
            service.holdClock()
            defer { zl_hold(0) }
            try wait("The job did not look: \(service.updatedJobSummary())") { roc_test_looks() > 1 && service.isAtRest() }
            try check(service.restingWork != .streams, "A stream was at rest while its job looks again.")
            roc_test_looks_find()
            try wait("The stream did not end: \(service.updatedJobSummary())") { host.pending.requests == 0 }
        }
    }

    /// Each step in turn is the one that records the state too. An update has one
    /// byte here.
    private static func recordedStateIsAfterItsStep() throws {
        func state(after step: String, _ steps: (StreamQueue) -> Void) throws -> [Int64] {
            let rows = Mutex<[(action: String, args: [Int64])]>([])
            let queue = StreamQueue { action, args in rows.withLock { $0.append((action, args)) } }
            for _ in 0..<31 {
                offer(1, to: queue)
                _ = queue.take()
                queue.finishReading()
            }
            steps(queue)
            let last = rows.withLock { $0.suffix(2) }
            try check(last.first?.action == step && last.last?.action == "", "The state does not follow \(step): \(last.map(\.action))")
            return Array(last.last!.args.dropFirst(2))
        }
        func offer(_ count: Int, to queue: StreamQueue) {
            for _ in 0..<count { _ = [UInt8](repeating: 0, count: 1).withUnsafeBytes({ queue.offer($0) }) }
        }
        let most = StreamQueue.mostUpdates
        let taken = try state(after: "take") { offer(most + 1, to: $0); _ = $0.take() }
        let closed = try state(after: "close") { offer(1, to: $0); _ = $0.take(); offer(1, to: $0); $0.close() }
        let full = try state(after: "full") { offer(1, to: $0); _ = $0.take(); offer(most, to: $0) }
        let read = try state(after: "finishReading") { offer(1, to: $0); _ = $0.take(); $0.finishReading() }
        try check(taken == [0, 0, 1, 0, Int64(most), Int64(most)], "After a take: \(taken)")
        try check(closed == [0, 0, -1, 1, 1, 1], "After a close: \(closed)")
        try check(full == [Int64(most) - 1, Int64(most) - 1, 1, 0, 1, 1], "After a wait: \(full)")
        try check(read == [0, 0, -1, 0], "After a turn: \(read)")
    }

    /// All streams have updates before the main thread hears of the first. One message
    /// tells it of all of them.
    private static func streamsShareAWake() throws {
        let streams = 8
        try withStream(.max, streams: UInt64(streams)) { host, service in
            service.pumpWork()
            let queues = service.work.jobs.values.compactMap(\.stream)
            let began = HostClock.now()
            while !queues.allSatisfy(\.isFull), HostClock.now() - began < 60_000_000_000 { usleep(1_000) }
            try check(queues.count == streams && queues.allSatisfy(\.isFull), "Not every job filled its queue.")
            try check(service.work.waits.messages == 1, "\(streams) streams sent \(service.work.waits.messages) messages.")
            try wait("No update arrived.") { !ServiceTableTests.received.isEmpty }
            try wait("A stream had no turn.") { Set(ServiceTableTests.received.map(\.id)).count == streams }
            host.apply([0] + (1...UInt64(streams)).flatMap { ServiceTableTests.cancel($0) }, layout: false)
            try wait("A job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 }
        }
    }

    /// The app cancels the stream that sent the message, and the other one has the
    /// wake. Neither job waits, because a wait would have it instead.
    private static func aWakeWithAnUpdateIsNotIdle() throws {
        try withStream(3, streams: 2) { host, service in
            service.pumpWork()
            let jobs = Array(service.work.jobs.values)
            let began = HostClock.now()
            while !jobs.allSatisfy({ $0.stream?.unread.queued == 3 }), HostClock.now() - began < 60_000_000_000 { usleep(1_000) }
            let updated = service.work.waits.updated
            try check(updated.count == 2 && service.work.waits.messages == 1, "The streams did not share a message: \(updated)")
            let first = try require(jobs.first { $0.request.id == updated[0] }, "No job sent first.")
            let second = try require(jobs.first { $0.request.id == updated[1] }, "No job sent second.")
            host.apply([0] + ServiceTableTests.cancel(first.id), layout: false)
            let idle = service.work.idleWakes
            try wait("No update arrived.") { !ServiceTableTests.received.isEmpty }
            try check(ServiceTableTests.received[0].id == second.id, "The cancelled stream was read.")
            try check(service.work.idleWakes == idle, "The wake that brought an update counted as idle.")
            try wait("A job did not end: \(service.updatedJobSummary())") { service.work.jobs.isEmpty && service.work.schedule.leaving == 0 }
        }
    }

    /// A wait can come after the pool took the waits before it and before it has
    /// decided by them. The wait is never lost, and sends a message only when waits
    /// mattered already.
    private static func aWaitThatDoesNotMatterWakesNobody() throws {
        let board = WaitBoard(), waits = WorkerSchedule.Note(.parked, turn: 1)
        /// A pass over the board. `late` comes while the pass applies the first wait.
        func pass(late: WorkerSchedule.WorkerID, matters: Bool) throws -> (heeded: [WorkerSchedule.WorkerID], told: Bool) {
            _ = board.note(waits, on: 1)
            var told = false, isFirst = true
            let heeded = board.heed({ _ in
                if isFirst { told = board.note(waits, on: late) }
                isFirst = false
            }, matters: { matters })
            return (heeded.map(\.worker), told)
        }
        board.listen(false)
        let unheard = try pass(late: 2, matters: false)
        try check(unheard.heeded == [1] && !unheard.told && board.messages == 0, "A wait that matters to nobody sent a message: \(unheard)")
        // Worker 2 is still on the board. From this pass on, waits matter.
        let turned = try pass(late: 3, matters: true)
        try check(turned.heeded == [2, 1, 3] && !turned.told && board.messages == 0, "The pass did not see each wait itself: \(turned)")
        try check(board.isEmpty && board.note(waits, on: 4) && board.messages == 1, "A wait that matters sent no message.")
        let last = board.heed({ _ in }, matters: { true })
        try check(last.map(\.worker) == [4], "The wait of the message was lost.")
    }

    /// The page asks for a job, a stream that stays open, a stream that ends with
    /// updates unread and another job. A release gives all of it in that order.
    private static func aReleaseGoesByTheRequests() throws {
        try withStream(0) { host, service in
            try wait("The first stream did not end.") { host.pending.requests == 0 }
            let before = ServiceTableTests.received.count
            service.work.heldAnswers = HeldAnswers()
            service.work.schedule.limit = 4
            var asked: [UInt8] = [0]
            asked += request(2, updates: 0, streams: false)
            asked += request(3, updates: .max)
            asked += request(4, updates: 3)
            asked += request(5, updates: 0, streams: false)
            host.apply(asked, layout: false)
            try wait("Not every job ended or waits: \(service.updatedJobSummary())") {
                service.work.heldAnswers?.count == 3 && service.work.jobs[3]?.stream?.isFull == true
            }
            try check(ServiceTableTests.received.count == before, "An answer was not held.")
            service.releaseHeldAnswers { host.answeringTogether(limit: .max, $0) }
            let given = Array(zip(ServiceTableTests.received.map(\.id), try frames()).dropFirst(before))
            try check(given.map(\.0) == [2, 3, 4, 4, 5], "The answers came as \(given.map(\.0)).")
            let updates: [[UInt32]] = [[], Array(0..<UInt32(StreamQueue.mostUpdates)), [0, 1, 2], [], []]
            try check(given.map(\.1) == updates, "An update was lost, repeated or late: \(given.map(\.1.count))")
            host.apply([0] + ServiceTableTests.cancel(3), layout: false)
            try wait("A job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 && host.pending.requests == 0 }
        }
    }

    /// The step `(await-work N)`: nil when it went on, or its message.
    static func give(_ number: Int, _ host: Host, during: () -> Void = {}) throws -> String? {
        var began = false, result: Host.Performed?
        Task {
            // Nothing else runs on the main thread before the step's first wait.
            began = true
            result = await host.giveHeldAnswer(number)
        }
        try wait("The step did not begin.") { began }
        during()
        try wait("The step did not end.") { result != nil }
        if case .failed(let message, _)? = result { return message }
        return nil
    }

    /// The page asks for a job, a stream that stays open, the digests of more files
    /// than one answer takes, and another job. Each can be given first, and the
    /// others stay held until their own step.
    private static func aSpecGivesOneHeldAnswer() throws {
        try withStream(0) { host, service in
            try wait("The first stream did not end.") { host.pending.requests == 0 }
            try check(give(1, host) == "(await-work 1) gives one held answer, and no (hold-answers) is on", "A step gave an answer that nothing held.")
            let files = try require(host.fileService, "Missing file service.")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try Data([1, 2, 3, 4]).write(to: url)
            let count = FileDigests.perAnswer + 1
            service.work.schedule.limit = 4
            for first in 0..<4 {
                service.work.heldAnswers = HeldAnswers()
                files.held = []
                try check(give(1, host) == "(await-work 1) found no open request that the hold covers", "An empty row was not told.")
                let entry = try require(FileEntry.open(url.path).file, "Missing file entry.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                let handles = [UInt64](repeating: RocBoxU64.value(of: box), count: count)
                let base = UInt64(first * 4 + 2)
                var digests: [UInt8] = [1]
                for _ in 0..<count {
                    Wire.putU64(&digests, 0)
                    Wire.putU64(&digests, 4)
                }
                var asked: [UInt8] = [0]
                asked += request(base, updates: 0, streams: false)
                asked += request(base + 1, updates: .max)
                asked += ServiceTableTests.effect(base + 2, kind: 13, handles: handles, body: digests)
                asked += request(base + 3, updates: 0, streams: false)
                host.apply(asked, layout: false)
                host.pageHandles.releaseUnsent(box)
                try check(give(5, host) == "(await-work 5) found 4 open requests: 1 send, 2 send, 3 file digests, 4 send", "A wrong number has another message.")
                @MainActor func received(from before: Int) -> [UInt64] { ServiceTableTests.received.dropFirst(before).map(\.id) }
                var before = ServiceTableTests.received.count
                try check(give(first + 1, host) == nil, "Request \(first + 1) was not given.")
                let answers = first == 2 ? 2 : 1
                try check(received(from: before) == Array(repeating: base + UInt64(first), count: answers),
                          "Request \(first + 1) alone was to be given, and the page got \(received(from: before)).")
                // The stream is still open, and the job of another one has left the row.
                let left = first == 1 ? "4 open requests" : "3 open requests"
                try check(give(9, host)?.contains(left) == true, "The row has the wrong length.")
                // The app cancels the first one that is left.
                host.apply([0] + ServiceTableTests.cancel(first == 0 ? base + 1 : base), layout: false)
                before = ServiceTableTests.received.count
                try check(give(first == 1 ? 3 : 2, host) == nil, "The last request was not given.")
                let last = first == 3 ? base + 2 : base + 3
                try check(Set(received(from: before)) == [last], "The last request alone was to be given, and the page got \(received(from: before)).")
                service.work.heldAnswers = nil
                for asked in files.held ?? [] { asked.setGate(.open) }
                files.held = nil
                if first != 0 { host.apply([0] + ServiceTableTests.cancel(base + 1), layout: false) }
                try wait("A job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 && host.pending.requests == 0 }
            }
        }
    }

    /// A full stream is given while another job computes. That job is then
    /// cancelled during the step that waits for it, which says so.
    private static func aHeldAnswerNeedsNoOther() throws {
        roc_test_busy_ends(false)
        defer { roc_test_busy_ends(true) }
        try withStream(1, job: roc_test_busy_or_sending_job) { host, service in
            service.work.schedule.limit = 2
            service.work.heldAnswers = HeldAnswers()
            host.apply([0] + request(2, updates: .max), layout: false)
            let given = try give(2, host)
            try check(given == nil && ServiceTableTests.received.map(\.id) == [2], "The full stream was not given: \(given ?? "none")")
            let said = try give(1, host) { host.apply([0] + ServiceTableTests.cancel(1), layout: false) }
            try check(said == "(await-work 1) waited for send, and the app cancelled it or its time ran out", "The step gave another reason: \(said ?? "none")")
            roc_test_busy_ends(true)
            host.apply([0] + ServiceTableTests.cancel(2), layout: false)
            try wait("A job did not stop: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 && host.pending.requests == 0 }
        }
    }

    /// It depends on the Mac whether a job that was asked for before the hold is
    /// still open, so the hold can't number the requests, also when it has ended.
    private static func aLateHoldCountsNothing() throws {
        try withStream(0) { host, service in
            let ledger = HeldEffects()
            host.held = ledger
            host.apply([0] + request(2, updates: 0, streams: false), layout: false)
            try wait("The jobs did not end.") { host.pending.requests == 0 }
            host.holdBegins()
            service.work.heldAnswers = HeldAnswers()
            let said = try give(1, host)
            try check(said?.contains("put (await-work) before (hold-answers)") == true, "A late hold counted: \(said ?? "none")")
            service.work.heldAnswers = nil
            ledger.awaitedWork()
            host.holdBegins()
            service.work.heldAnswers = HeldAnswers()
            host.apply([0] + request(3, updates: 0, streams: false), layout: false)
            let given = try give(1, host)
            try check(given == nil && ServiceTableTests.received.last?.id == 3, "The answer was not given: \(given ?? "none")")
        }
    }

    /// A clock and a timer that the test moves.
    @MainActor private final class Held {
        let clock = Atomic<UInt64>(1_000_000_000)
        var timers: [(at: UInt64, body: MainActorFIFO.Job)] = []
        private(set) lazy var queue = MainActorFIFO { [unowned self] in clock.load(ordering: .relaxed) }
        private(set) lazy var pace = StreamPace(queue: queue, now: { [unowned self] in clock.load(ordering: .relaxed) },
                                                later: { [unowned self] in timers.append((now + $0, $1)) })
        var now: UInt64 { clock.load(ordering: .relaxed) }

        func fire() {
            let (at, body) = timers.removeFirst()
            clock.store(max(at, now), ordering: .relaxed)
            body()
        }
    }

    /// The job has more as soon as the page took what it had.
    private static func oneTurnAFrame() throws {
        let held = Held()
        var times: [UInt64] = []
        func again() {
            held.pace.take { _ in
                times.append(held.now)
                held.clock.add(3_000_000, ordering: .relaxed)  // The turn takes 3 ms.
                held.pace.took()
                again()
            }
        }
        again()
        try check(times.count == 1 && held.timers.count == 1, "The first update waited, or the second did not.")
        for turn in 2...20 {
            held.fire()
            try wait("An update was not taken.") { times.count == turn }
            try wait("The next frame has no timer.") { held.timers.count == 1 }
        }
        let apart = zip(times.dropFirst(), times).map { $0 - $1 }
        try check(apart.allSatisfy { $0 >= StreamPace.frame + 3_000_000 }, "Turns were this far apart: \(apart)")
    }

    /// 32 streams wait for the frame, and a turn takes 2 ms. Each has its turn
    /// within a few passes, input goes before the pass after next, and the next
    /// frame starts after the last of them.
    private static func manyStreamsShareTheirPasses() throws {
        let held = Held(), streams = 32
        var turns: [Int] = [], second: UInt64 = 0, passes = 0
        let input = MainActorOrderTests.InputPort(ran: { turns.count })
        defer { input.close() }
        held.pace.took()
        for stream in 0..<streams {
            held.pace.take { wakes in
                turns.append(stream)
                if wakes { passes += 1 }
                held.clock.add(2_000_000, ordering: .relaxed)
                held.pace.took()
                if stream == 0 { held.pace.take { _ in second = held.now } }
                if stream == 1 { input.send() }
            }
        }
        try check(turns.isEmpty && held.timers.count == 1, "\(held.timers.count) timers serve the streams.")
        held.fire()
        try wait("A stream had no turn.") { turns.count == streams && input.waited.count == 1 }
        try check(turns == Array(0..<streams), "The streams did not take turns: \(turns)")
        try check(passes > 1 && passes <= streams / 4 + 1, "\(streams) turns of 2 ms counted \(passes) passes.")
        try check(input.waited[0] <= 8, "Input waited for \(input.waited[0]) turns of 2 ms.")
        // The first asked again while others still had their turns.
        let ended = held.now
        for _ in 0..<2 where !held.timers.isEmpty { held.fire() }
        try wait("The first stream had no second turn.") { second > 0 }
        try check(second >= ended + StreamPace.frame && held.timers.isEmpty, "The next frame came \(second - ended) ns after the last turn, with \(held.timers.count) timers left.")
    }
}
