import EngineStub
import Foundation
import Synchronization
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost
import Synchronization

@_cdecl("roc_test_job_blocks")
public func testJobBlocks() -> UInt64 { UInt64(WorkerContext.current?.pointee.liveCount ?? 0) }

@_cdecl("roc_test_job_bytes")
public func testJobBytes() -> UInt64 { UInt64(WorkerContext.current?.pointee.liveBytes ?? 0) }

/// Real jobs that wait in a hosted function, on the real worker runtime.
@MainActor
enum WorkerWaitTests {
    static let cases: [Case] = [
        Case("WorkerWaitTests.manyWaitOnFewThreads", manyWaitOnFewThreads),
        Case("WorkerWaitTests.givenTimeIsEachJobsOwn", givenTimeIsEachJobsOwn),
        Case("WorkerWaitTests.causeDecidesKeysNotArrival", causeDecidesKeysNotArrival),
        Case("WorkerWaitTests.nothingGivenReadsTheSystem", nothingGivenReadsTheSystem),
        Case("WorkerWaitTests.shortWaitsShareMessages", shortWaitsShareMessages),
        Case("WorkerWaitTests.answerBringsItsWaits", answerBringsItsWaits),
        Case("WorkerWaitTests.aJobAfterAnUnheardWaitStarts", aJobAfterAnUnheardWaitStarts),
        Case("WorkerWaitTests.aLateNoteIsOfItsOwnRun", aLateNoteIsOfItsOwnRun),
        Case("WorkerWaitTests.heldAnswersComeInTheOrderOfTheRequests", heldAnswersComeInTheOrderOfTheRequests),
        Case("WorkerWaitTests.aHeldClockAloneEndsWaits", aHeldClockAloneEndsWaits),
        Case("WorkerWaitTests.aMessageOnItsWayIsNoRest", aMessageOnItsWayIsNoRest),
        Case("WorkerWaitTests.awaitWorkSaysThatOnlyTheClockIsLeft", awaitWorkSaysThatOnlyTheClockIsLeft),
        Case("WorkerWaitTests.aLookGoesOnWhileTheClockIsHeld", aLookGoesOnWhileTheClockIsHeld),
        Case("WorkerWaitTests.stopEndsEndlessJobs", sanitizerSkip: .signalHandlerLongJump, stopEndsEndlessJobs),
        Case("WorkerWaitTests.stopEndsEachWait", stopEndsEachWait),
        Case("WorkerWaitTests.onlyTheJobOfATaskWaits", onlyTheJobOfATaskWaits),
        Case("WorkerWaitTests.crashedPreparationLosesOnlyTheJob", crashedPreparationLosesOnlyTheJob),
        Case("WorkerWaitTests.stopEndsPreparations", sanitizerSkip: .signalHandlerLongJump, stopEndsPreparations),
        Case("WorkerWaitTests.stopEndsAPreparationThatAllocates", stopEndsAPreparationThatAllocates),
        Case("WorkerWaitTests.hungReadsKeepNoPlace", hungReadsKeepNoPlace),
        Case("WorkerWaitTests.stopsInTheMiddleOfAFile", stopsInTheMiddleOfAFile),
        Case("WorkerWaitTests.noStackLosesOnlyTheJob", noStackLosesOnlyTheJob),
    ]

    // A sanitizer keeps shadow memory for each stack.
    #if HOST_TEST_SANITIZED
    private static let crowd = 200
    #else
    private static let crowd = Int(ROC_TEST_WAITS)
    #endif

    static func withService(job: @escaping @convention(c) (RocList, RocList) -> RocList = roc_test_waiting_job,
                                    preparation: @escaping @convention(c) (RocList, RocList) -> PrepareForHost = roc_test_waiting_preparation,
                                    _ body: (Host, WorkService) throws -> Void) throws {
        registerWorkers()
        try ServiceTableTests.recording(configure: {
            $0.workCall = job
            $0.prepareCall = preparation
            $0.askCall = roc_test_keeping_job
        }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = 2
            try body(host, service)
        }
    }

    /// A job that waits until `roc_test_wake(index)`. Its request is `index + 1`.
    static func start(_ index: Int, id: UInt64? = nil, task: String = "wait", timeout: UInt32 = 0, preparing: Bool = false, saves: Bool = false, file: UInt64? = nil) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, task)
        Wire.putU32(&body, 4)  // input byte count
        Wire.putU32(&body, UInt32(index))
        Wire.putU32(&body, file == nil ? 0 : 1)  // file count
        if file != nil {
            for number in [0, UInt64(index)] { Wire.putU64(&body, number) }
        }
        Wire.putU32(&body, timeout)
        Wire.putU32(&body, 0)  // memory limit
        body += [saves ? 2 : 1, 1, preparing ? 1 : 0]  // quit, cancel, preparation
        if preparing {
            Wire.putStr(&body, "prepare")
            Wire.putU32(&body, 4)  // its share of the input
            Wire.putU32(&body, file == nil ? 0 : 1)  // and of the files
        }
        return ServiceTableTests.effect(id ?? UInt64(index) + 1, kind: 8, handles: file.map { [$0] } ?? [], body: body)
    }

    private static func wait(_ why: @autoclosure () -> String, until done: () -> Bool) throws {
        let began = HostClock.now()
        while !done(), HostClock.now() - began < 60_000_000_000 {
            _ = CFRunLoopRunInMode(.defaultMode, 0.005, true)
        }
        if !done() { try check(false, why()) }
    }

    /// The jobs that wait, also those that nobody told the main thread about.
    private static func asleep(_ service: WorkService) -> Int {
        service.heedWaits()
        return service.work.schedule.asleep
    }

    /// In 200 ms. A thread that polls does so every time, and what else happens
    /// in the process does not, so the quietest of three counts.
    private static func wakeups() -> Int64 {
        var fewest = Int64.max
        for _ in 0..<3 where fewest > 2 {
            let before = ObserveSampler.wakeups()
            usleep(200_000)
            fewest = min(fewest, ObserveSampler.wakeups() - before)
        }
        return fewest
    }

    private static func manyWaitOnFewThreads() throws {
        try withService { host, service in
            roc_test_waits_begin()
            // Earlier cases and a sanitizer keep threads of their own.
            let before = ObserveSampler.systemThreads()
            host.apply([0] + (0..<crowd).flatMap { start($0) }, layout: false)
            try wait("Not every job could wait at once: \(service.updatedJobSummary())") { asleep(service) == crowd }
            let threads = ObserveSampler.systemThreads()
            try check(before > 0 && threads - before < 40, "\(crowd) waiting jobs took the process from \(before) to \(threads) threads.")
            let crowded = wakeups()
            // A set can come before a job parks again, so wake them in any order.
            for index in (0..<crowd).reversed() { roc_test_wake(UInt32(index)) }
            try wait("A job that was woken did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == crowd }
            let answer = Wire.serviceAnswer(tag: 10, [0, 0, 0, 0, 0], handleCount: 0, last: true)
            try check(ServiceTableTests.received.allSatisfy { $0.bytes == answer }
                      && Set(ServiceTableTests.received.map(\.id)).count == crowd, "A job got another answer.")
            try wait("A worker above the limit stayed: \(service.updatedJobSummary())") {
                service.work.schedule.live <= service.work.schedule.limit && service.work.schedule.leaving == 0
            }
            try check(service.work.schedule.counts.answered == crowd && host.pending.requests == 0, "A job was lost.")
            // A poll every 10 ms would add 20.
            let idle = wakeups()
            try check(idle <= 10, "An idle pool woke threads \(idle) times in 200 ms.")
            try check(crowded <= idle + 10, "\(crowd) waiting jobs woke threads \(crowded) times, and an idle pool \(idle) times.")
            roc_test_waits_end()
        }
    }

    /// Under a held clock and a given seed, what two jobs that overlap read does
    /// not depend on which of them goes on first, and only `advance-time` ends
    /// their sleeps.
    private static func givenTimeIsEachJobsOwn() throws {
        var first: [[UInt8]] = []
        for run in 0..<4 {
            try withService(job: roc_test_clock_job) { host, service in
                service.holdClock()
                defer { zl_hold(0) }
                JobTimes.give(clock: 1_000)
                JobTimes.give(seed: 7)
                defer { JobTimes.giveNothing() }
                roc_test_waits_begin()
                defer { roc_test_waits_end() }
                host.apply([0] + start(0) + start(1), layout: false)
                try wait("Both jobs did not wait: \(service.updatedJobSummary())") { asleep(service) == 2 }
                roc_test_wake(UInt32(run % 2))
                roc_test_wake(UInt32(1 - run % 2))
                // One jump ends both sleeps, of 1 and 2 ms.
                // Nothing counts an event that the test sets, so the jobs say that
                // they got it.
                try wait("Both jobs did not sleep: \(service.updatedJobSummary())") { roc_test_woken() == 2 && service.isAtRest() }
                try check(service.moveClock(by: 2), "The clock did not move.")
                try wait("The jobs did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 2 }
                host.apply([0] + start(2), layout: false)
                try wait("The later job did not wait: \(service.updatedJobSummary())") { asleep(service) == 1 }
                roc_test_wake(2)
                try wait("The later job did not sleep: \(service.updatedJobSummary())") { roc_test_woken() == 3 && service.isAtRest() }
                try check(service.moveClock(by: 3), "The clock did not move.")
                try wait("The later job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 3 }
                let answers = ServiceTableTests.received.sorted { $0.id < $1.id }.map(\.bytes)
                if run == 0 { first = answers }
                try check(answers.allSatisfy { $0.last == 1 }, "A call allocated more than its answer: \(answers)")
                try check(answers == first, "Run \(run) read \(answers), and the first run \(first).")
            }
        }
        // Both first jobs read 1000 and wake at the clock's 1002. The third reads
        // that and then 1005.
        for (index, times) in [(1_000, 1_002), (1_000, 1_002), (1_002, 1_005)].enumerated() {
            var reading: [UInt8] = []
            Wire.putI64(&reading, Int64(times.0))
            Wire.putI64(&reading, Int64(times.1))
            try check(first[index].contains(reading), "Job \(index) did not read \(times): \(first[index])")
        }
        var split = SeededBytes(seed: 7, job: 1), whole = SeededBytes(seed: 7, job: 1)
        var parts = [UInt8](repeating: 0, count: 20), one = parts
        parts.withUnsafeMutableBytes { bytes in
            split.fill(.init(rebasing: bytes[..<3]))
            split.fill(.init(rebasing: bytes[3...]))
        }
        one.withUnsafeMutableBytes { whole.fill($0) }
        try check(parts == one && Set(one).count > 8, "Two draws gave \(parts), and one gave \(one).")
    }

    /// Jobs A and B overlap, A's answer asks for C and B's for D. Which of A and
    /// B answers first changes neither C's key nor D's.
    private static func causeDecidesKeysNotArrival() throws {
        defer { JobTimes.giveNothing() }
        func keys(_ order: [UInt64]) -> [UInt64] {
            JobTimes.give(seed: 7)
            let requests = Requests(pending: Pending())
            defer { requests.teardown() }
            func begin(_ id: UInt64) { requests.begin(id, kind: 8, handler: nil, allowsUpdates: false) }
            begin(1)
            begin(2)
            // Ids count up in the order of asking, so each parent's child
            // gets another one in each order.
            var last: UInt64 = 2, children: [UInt64: UInt64] = [:]
            for parent in order {
                requests.answering([requests[parent]!.request]) {
                    last += 1
                    begin(last)
                    children[parent] = last
                }
            }
            // A stream answers again, with a later update.
            requests.answering([requests[1]!.request]) { begin(last + 1) }
            return [1, 2, children[1]!, children[2]!, last + 1].map { requests.key(of: requests[$0]!.request) }
        }
        let first = keys([1, 2]), other = keys([2, 1])
        try check(first == other && Set(first).count == 5, "The keys were \(first) in one order and \(other) in the other.")

        /// What a stream asks for over `turns`, each with its number of asks. The
        /// last turn can have its end too, as the stream twice.
        func streamed(_ turns: [Int], endShares: Bool = false) -> [UInt64] {
            JobTimes.give(seed: 7)
            let requests = Requests(pending: Pending())
            defer { requests.teardown() }
            func begin(_ id: UInt64) { requests.begin(id, kind: 8, handler: nil, allowsUpdates: false) }
            begin(1)
            let stream = requests[1]!.request
            var last: UInt64 = 1
            for (index, asks) in turns.enumerated() {
                let shared = endShares && index == turns.count - 1
                requests.answering(shared ? [stream, stream] : [stream]) {
                    for _ in 0..<asks {
                        last += 1
                        begin(last)
                    }
                }
            }
            return (2...last).map { requests.key(of: requests[$0]!.request) }
        }
        let apart = streamed([1, 1, 1])
        try check(Set(apart).count == 3 && streamed([2, 1]) == apart && streamed([3]) == apart && streamed([1, 2], endShares: true) == apart,
                  "How a stream's updates fell into turns changed the keys: \(apart), \(streamed([2, 1])) and \(streamed([3])).")

        // A turn that a run loop lets in during another one counts on.
        let requests = Requests(pending: Pending())
        defer { requests.teardown() }
        func begin(_ id: UInt64) { requests.begin(id, kind: 8, handler: nil, allowsUpdates: false) }
        begin(1)
        begin(2)
        let one = requests[1]!.request, two = requests[2]!.request
        requests.answering([one]) {
            begin(3)
            requests.answering([one]) { begin(4) }
            begin(5)
        }
        requests.answering([one, two]) {
            begin(6)
            requests.answering([one, two]) { begin(7) }
        }
        let nested = (3...7).map { requests.key(of: requests[$0]!.request) }
        try check(Set(nested).count == 5, "Turns inside turns gave two jobs one key: \(nested).")
    }

    private static func nothingGivenReadsTheSystem() throws {
        try withService(job: roc_test_live_job) { host, service in
            host.apply([0] + start(0), layout: false)
            try wait("The job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 1 }
            let answer = ServiceTableTests.received[0].bytes
            // The job's answer ends with the wall clock, two marks and two
            // draws of 16 bytes.
            let bytes = Array(answer.suffix(56))
            func number(_ at: Int) -> Int64 { bytes[at..<at + 8].reversed().reduce(0) { $0 << 8 | Int64($1) } }
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            try check(abs(now - number(0)) < 60_000, "The wall clock read \(number(0)) at \(now).")
            try check(number(16) - number(8) >= 5, "A sleep of 5 ms took \(number(16) - number(8)) ms of marks.")
            try check(bytes[24..<40] != bytes[40..<56], "Two draws gave the same bytes.")
        }
    }

    /// Nobody is queued when a job begins to wait, so the main thread hears
    /// nothing. The next job must find the place that this one left.
    private static func aJobAfterAnUnheardWaitStarts() throws {
        try withService { host, service in
            service.work.schedule.limit = 1
            roc_test_waits_begin()
            host.apply([0] + start(0), layout: false)
            service.pumpWork()
            let began = HostClock.now()
            while service.work.waits.isEmpty, HostClock.now() - began < 60_000_000_000 { usleep(1_000) }
            try check(service.work.waits.messages == 0 && service.work.schedule.asleep == 0, "A wait that changes nothing sent a message.")
            host.apply([0] + start(1) + start(2), layout: false)
            // The third job starts on the message of the second one's wait.
            try wait("A queued job did not start: \(service.updatedJobSummary())") { service.work.schedule.waiting == 0 }
            for index in 0..<3 { roc_test_wake(UInt32(index)) }
            try wait("A job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 3 }
            roc_test_waits_end()
        }
    }

    /// The timer thread saw that a job was past its slice, and says so when the worker
    /// has the next one. That job must still be able to say that it waits.
    private static func aLateNoteIsOfItsOwnRun() throws {
        try withService(job: roc_test_napping_job) { host, service in
            service.work.schedule.limit = 1
            service.holdClock()
            defer { zl_hold(0) }
            // It lets its thread go 50 times without a wait that counts.
            roc_test_naps_begin(0)
            host.apply([0] + start(50, id: 1), layout: false)
            try wait("The first job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 1 }
            roc_test_naps_begin(20)
            host.apply([0] + start(1, id: 2), layout: false)
            service.pumpWork()
            let worker = try require(service.work.workers.values.first, "The worker has gone.")
            try check(service.work.workers.count == 1, "The next job got another worker.")
            worker.past(turn: 51)
            service.heedWaits()
            try wait("The wait of the next job was taken for an earlier one: \(service.updatedJobSummary())") { service.isAtRest() }
            try check(service.restingWork == .waitsForClock && service.moveClock(by: 20), "The next job does not sleep.")
            try wait("The next job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 2 }
        }
    }

    /// The jobs end in another order than the one in which the page asked.
    private static func heldAnswersComeInTheOrderOfTheRequests() throws {
        try withService { host, service in
            service.work.heldAnswers = HeldAnswers()
            roc_test_waits_begin()
            host.apply([0] + (0..<4).flatMap { start($0) }, layout: false)
            try wait("Not every job waits: \(service.updatedJobSummary())") { asleep(service) == 4 }
            for (held, index) in [2, 0, 3, 1].enumerated() {
                roc_test_wake(UInt32(index))
                try wait("Job \(index) did not end: \(service.updatedJobSummary())") { service.work.heldAnswers?.count == held + 1 }
            }
            try check(ServiceTableTests.received.isEmpty, "An answer was not held.")
            service.releaseHeldAnswers { host.answeringTogether(limit: .max, $0) }
            try check(ServiceTableTests.received.map(\.id) == [1, 2, 3, 4], "The answers came as \(ServiceTableTests.received.map(\.id)).")
            roc_test_waits_end()
        }
    }

    /// A job's answer can come before the main thread knows of its waits.
    private static func answerBringsItsWaits() throws {
        try withService { host, service in
            roc_test_waits_begin()
            host.apply([0] + start(0), layout: false)
            service.pumpWork()
            let began = HostClock.now()
            while service.work.waits.isEmpty, HostClock.now() - began < 60_000_000_000 { usleep(1_000) }
            try check(service.work.schedule.asleep == 0, "The main thread took the change early.")
            let worker = try require(service.work.workers.values.first, "No worker started.")
            service.workerReplied(worker, .answered(.max, .lost(0, "")))
            try check(service.work.schedule.asleep == 1, "The answer overtook the wait.")
            roc_test_wake(0)
            try wait("The job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 1 }
            roc_test_waits_end()
        }
    }

    /// Two jobs wait again and again, and no job is queued. What the main thread
    /// has to do must not depend on how often they wait. A third job is queued
    /// while the main thread is busy, and all their waits share one message.
    private static func shortWaitsShareMessages() throws {
        // A job that only yields keeps its place, so it sends nothing either.
        for (ms, naps, third, messages) in [(UInt64(0), 5_000, false, 0), (1, 60, false, 0), (1, 60, true, 1)] {
            try withService(job: roc_test_napping_job) { host, service in
                roc_test_naps_begin(ms)
                // The naps are the last bytes of a job's input.
                host.apply([0] + start(naps, id: 1) + start(naps, id: 2) + (third ? start(naps, id: 3) : []), layout: false)
                service.pumpWork()
                let began = HostClock.now()
                while roc_test_napped() < 2, HostClock.now() - began < 60_000_000_000 { usleep(1_000) }
                try check(roc_test_napped() == 2, "The jobs did not end.")
                try check(service.work.waits.messages == messages,
                          "\(naps) waits of \(ms) ms sent the main thread \(service.work.waits.messages) messages.")
                let jobs = third ? 3 : 2
                try wait("A job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == jobs }
                try check(service.work.schedule.counts.answered == jobs && service.work.schedule.asleep == 0, "A wait stayed: \(service.updatedJobSummary())")
            }
        }
    }

    /// After a move the main thread stays busy here, so the jobs cannot be at
    /// rest until it has heard from them, whatever they do meanwhile.
    private static func aHeldClockAloneEndsWaits() throws {
        try withService(job: roc_test_napping_job) { host, service in
            service.holdClock()
            defer { zl_hold(0) }
            roc_test_naps_begin(20)
            host.apply([0] + start(2, id: 1) + start(1, id: 2, timeout: 30), layout: false)
            try check(!service.isAtRest(), "A job that is still to start was at rest.")
            try wait("The jobs did not wait: \(service.updatedJobSummary())") { service.isAtRest() }
            service.work.waits.waitsElsewhere(true)
            try check(!service.isAtRest() && service.restingWork == nil, "A job that waits for the disk was at rest.")
            service.work.waits.waitsElsewhere(false)
            usleep(50_000)
            try check(service.moveClock(by: 19) && service.isAtRest() && service.restingWork == .waitsForClock && roc_test_napped() == 0,
                      "A wait ended before its time: \(service.updatedJobSummary())")
            try check(service.moveClock(by: 1), "The clock did not move.")
            let moved = HostClock.now()
            while HostClock.now() - moved < 30_000_000 {
                try check(!service.isAtRest(), "The jobs were at rest before the main thread knew where they are.")
            }
            try wait("The jobs did not go on: \(service.updatedJobSummary())") { service.isAtRest() }
            try check(ServiceTableTests.received.map(\.id) == [2] && service.work.schedule.asleep == 1, "The second wait of a job ended with its first.")
            try check(!service.moveClock(by: .max) && service.isAtRest(), "The clock moved further than it can.")
            try check(service.moveClock(by: 20), "The clock did not move.")
            try wait("A job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 2 }
        }
    }

    /// The one job sleeps, so all that is left is what somebody sent.
    private static func aMessageOnItsWayIsNoRest() throws {
        try withService(job: roc_test_napping_job) { host, service in
            service.holdClock()
            defer { zl_hold(0) }
            roc_test_naps_begin(20)
            host.apply([0] + start(1, id: 1), layout: false)
            try wait("The job did not sleep: \(service.updatedJobSummary())") { service.isAtRest() }
            // Another thread has sent something, and the main thread has yet to run it.
            let sent = DispatchSemaphore(value: 0), arrived = Atomic<Bool>(false)
            Thread.detachNewThread {
                MainActorFIFO.shared.post { arrived.store(true, ordering: .relaxed) }
                sent.signal()
            }
            sent.wait()
            try check(!service.isAtRest() && service.restingWork == nil, "A message was on its way, and all was at rest.")
            try wait("The message kept the job from its rest.") { service.isAtRest() }
            try check(arrived.load(ordering: .relaxed) && service.restingWork == .waitsForClock, "The rest began before the message arrived.")
            // Its worker has changed the board and has yet to post the message.
            let board = service.work.waits, worker = try require(service.work.workers.keys.first, "The job has no worker.")
            _ = board.listen(true)
            try check(board.note(.init(.parked, turn: 0), on: worker), "The change sends no message.")
            for _ in 0..<3 {
                try check(!service.isAtRest(), "The worker was about to send a message, and all was at rest.")
                usleep(5_000)
            }
            _ = board.takeNews(arrives: true)
            try wait("The message kept the job from its rest: \(service.updatedJobSummary())") { service.isAtRest() }
            try check(service.moveClock(by: 20), "The clock did not move.")
            try wait("The job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 1 }
        }
    }

    /// One job has answered and a spec holds that answer. The other sleeps.
    private static func awaitWorkSaysThatOnlyTheClockIsLeft() throws {
        try withService(job: roc_test_napping_job) { host, service in
            service.holdClock()
            defer { zl_hold(0) }
            service.work.heldAnswers = HeldAnswers()
            roc_test_naps_begin(20)
            host.apply([0] + start(2, id: 1) + start(1, id: 2), layout: false)
            try wait("The jobs did not wait: \(service.updatedJobSummary())") { service.isAtRest() }
            try check(service.moveClock(by: 20), "The clock did not move.")
            let said = try StreamTests.give(1, host)
            try check(said == "(await-work 1) can't give wait: \(Host.onlyClockIsLeftText)", "One answer gave another reason: \(said ?? "none")")
            let line = SpecSteps("roc-spec 1\n1\tawait-work\n").lines[0]
            guard case .later(let work) = service.specStep(line, host: host) else { throw ItfProblem("Await-work did not wait for the jobs.") }
            var why: String?
            Task { @MainActor in
                if case .failed(let message, _) = await work() { why = message } else { why = "" }
            }
            try wait("Await-work did not end: \(service.updatedJobSummary())") { why != nil }
            try check(why?.hasPrefix(Host.onlyClockIsLeftText) == true && service.work.heldAnswers?.count == 1,
                      "Await-work gave another reason: \(why ?? "none")")
        }
    }

    private static func aLookGoesOnWhileTheClockIsHeld() throws {
        try withService(job: roc_test_looking_job) { host, service in
            service.holdClock()
            defer { zl_hold(0) }
            roc_test_looks_begin()
            host.apply([0] + start(0), layout: false)
            try wait("The job never came to rest: \(service.updatedJobSummary())") { service.isAtRest() }
            let looks = roc_test_looks()
            service.work.lastChange = zl_mark()
            try check(!service.isAtRest(), "The job was at rest before it looked again.")
            try wait("The job never came to rest again: \(service.updatedJobSummary())") { service.isAtRest() }
            try check(roc_test_looks() > looks, "The job did not look again.")
            roc_test_looks_find()
            try wait("The job did not answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 1 }
        }
    }

    /// Each endless job would keep its thread, and there are fewer threads than
    /// jobs here. Half are cancelled and half time out.
    private static func stopEndsEndlessJobs() throws {
        try withService(job: roc_test_endless_job) { host, service in
            let count = 16
            for index in 0..<count {
                let id = UInt64(index) + 1, timesOut = index % 2 == 1
                host.apply([0] + start(index, timeout: timesOut ? 5 : 0), layout: false)
                service.pumpWork()
                try check(service.work.schedule.running == 1, "No thread was left for job \(id): \(service.updatedJobSummary())")
                if !timesOut { host.apply([0] + ServiceTableTests.cancel(id), layout: false) }
                try wait("Job \(id) did not end: \(service.updatedJobSummary())") {
                    service.work.schedule.running == 0 && service.work.schedule.leaving == 0
                }
            }
            try check(service.work.schedule.counts.stopped == count && service.work.schedule.counts.timedOut == count / 2
                      && ServiceTableTests.received.count == count / 2, "A stop was lost: \(service.updatedJobSummary())")
        }
    }

    private static func stopEndsEachWait() throws {
        try withService { host, service in
            roc_test_waits_begin()
            let count = 100
            struct Seen { weak var worker: WorkerThread? }
            host.apply([0] + (0..<count).flatMap { start($0) }, layout: false)
            try wait("Not every job could wait: \(service.updatedJobSummary())") { asleep(service) == count }
            let seen = service.work.workers.values.map { Seen(worker: $0) }
            // Some are cancelled, and the host goes with the rest.
            host.apply([0] + (0..<count / 2).flatMap { ServiceTableTests.cancel(UInt64($0) + 1) }, layout: false)
            try wait("A cancelled job kept its thread: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 }
            try check(service.work.schedule.counts.stopped == count / 2 && service.work.schedule.asleep == count / 2,
                      "A cancel stopped another job: \(service.updatedJobSummary())")
            host.stop()
            try wait("A stopped worker did not end.") { seen.allSatisfy { $0.worker == nil } }
            try check(ServiceTableTests.received.isEmpty, "A stopped job answered.")
            roc_test_waits_end()
        }
    }

    private static func onlyTheJobOfATaskWaits() throws {
        try withService { host, service in
            try check(zl_host_wait_begins(0) == 254 && roc_wait_sleep(1) == 254, "The page may not wait.")
            // The stub's preparation tries to wait for an event that nothing sets.
            host.apply([0] + start(0, preparing: true), layout: false)
            try wait("The preparation waited.") { ServiceTableTests.received.count == 1 }
            try check(roc_test_preparation_status() == 254 && service.work.schedule.asleep == 0, "A preparation may not wait.")
        }
    }

    /// A preparation that ends early leaves no state, also not for a job that
    /// asks for the same one.
    private static func crashedPreparationLosesOnlyTheJob() throws {
        try withService(preparation: roc_test_ending_preparation) { host, service in
            let fault = Wire.serviceAnswer(tag: 11, [WorkFault.appCrash.rawValue], handleCount: 0, last: true)
            for id in 1...2 {
                host.apply([0] + start(Int(ROC_TEST_CRASHES), id: UInt64(id), preparing: true), layout: false)
                try wait("Job \(id) had no answer: \(service.updatedJobSummary())") { ServiceTableTests.received.count == id }
                try check(ServiceTableTests.received[id - 1].bytes == fault && service.work.schedule.counts.lost == id, "Job \(id) was not lost.")
            }
            try check(preparations() == 2, "A preparation that crashed left a state.")
            try prepareAgain(host, service)
        }
    }

    private static func stopEndsPreparations() throws {
        try withService(preparation: roc_test_ending_preparation) { host, service in
            host.apply([0] + start(Int(ROC_TEST_ENDLESS), id: 1, preparing: true), layout: false)
            service.pumpWork()
            try wait("The preparation did not begin: \(service.updatedJobSummary())") { preparations() == 1 }
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            try wait("The stopped preparation did not end: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 }
            host.apply([0] + start(Int(ROC_TEST_ENDLESS), id: 2, timeout: 200, preparing: true), layout: false)
            service.pumpWork()
            try wait("The preparation did not time out: \(service.updatedJobSummary())") {
                ServiceTableTests.received.count == 1 && service.work.schedule.leaving == 0
            }
            try check(service.work.schedule.counts.stopped == 2 && service.work.schedule.counts.timedOut == 1
                      && service.work.schedule.counts.lost == 0, "A stop was lost: \(service.updatedJobSummary())")
            try prepareAgain(host, service)
        }
    }

    /// No signal ends this one. It looks for a stop where it allocates.
    private static func stopEndsAPreparationThatAllocates() throws {
        try withService(preparation: allocatingPreparation) { host, service in
            host.apply([0] + start(Int(ROC_TEST_ENDLESS), id: 1, preparing: true), layout: false)
            service.pumpWork()
            try wait("The preparation did not begin: \(service.updatedJobSummary())") { preparations() == 1 }
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            try wait("The stopped preparation did not end: \(service.updatedJobSummary())") { service.work.schedule.leaving == 0 }
            try check(service.work.schedule.counts.stopped == 1 && service.work.schedule.counts.lost == 0 && ServiceTableTests.received.isEmpty,
                      "The stopped preparation answered: \(service.updatedJobSummary())")
            try prepareAgain(host, service)
        }
    }

    /// The next job prepares a state of its own, and the one after it uses that.
    private static func prepareAgain(_ host: Host, _ service: WorkService) throws {
        let answers = ServiceTableTests.received.count, before = preparations()
        for more in 1...2 {
            host.apply([0] + start(Int(ROC_TEST_PREPARES), id: UInt64(90 + more), preparing: true), layout: false)
            try wait("The next job did not run: \(service.updatedJobSummary())") { ServiceTableTests.received.count == answers + more }
        }
        try check(service.work.schedule.counts.answered == 2 && preparations() == before + 1, "The next job was lost: \(service.updatedJobSummary())")
    }

    private static func preparations() -> Int {
        var calls = [EngineStubCall](repeating: ROC_TEST_VERSION, count: 256)
        let count = roc_test_engine_calls(&calls, calls.count)
        return calls[..<count].count { $0 == ROC_TEST_PREPARE }
    }

    /// Readers of one file on a pool of two, whose reads the test can hold.
    private final class HeldReads: Sendable {
        private let gate = DispatchSemaphore(value: 0), holds = Atomic(true), free: Int
        /// Reads that have begun.
        let begun = Atomic(0)

        init(after free: Int = 0) { self.free = free }

        /// Reads as `pread` does, later.
        func read(_ descriptor: Int32, _ bytes: UnsafeMutableRawPointer?, _ count: Int, _ offset: off_t) -> Int {
            if begun.add(1, ordering: .relaxed).newValue > free, holds.load(ordering: .acquiring) { gate.wait() }
            return pread(descriptor, bytes, count, offset)
        }

        /// Every read that has started or will start goes on.
        func open() {
            holds.store(false, ordering: .releasing)
            for _ in 0..<64 { gate.signal() }
        }
    }

    private static func withFile(_ path: String, in host: Host, held: HeldReads, _ body: (UInt64) throws -> Void) throws {
        let entry = try require(FileEntry.open(path, read: held.read).file, "The test has no file.")
        let box = try require(host.pageHandles.mint(entry, as: .file), "The page holds too many files.")
        defer { host.pageHandles.releaseUnsent(box) }
        try body(RocBoxU64.value(of: box))
    }

    /// A job that reads holds the memory for its bytes. So it keeps its place while
    /// the read moves, and gives it away when the read stalls.
    private static func hungReadsKeepNoPlace() throws {
        try withService(job: roc_test_reading_job, preparation: roc_test_reading_preparation) { host, service in
            let held = HeldReads()
            try withFile(#filePath, in: host, held: held) { file in
                defer { held.open() }
                let count = 6
                startReaders(host, count, of: file)
                try wait("The reads did not begin.") { held.begun.load(ordering: .relaxed) == 2 }
                let reading: Int = FileService.reading.load.running
                try check(asleep(service) == 0, "A job that reads gave its thread away: \(service.updatedJobSummary())")
                try check(service.work.schedule.running == 2 && reading == 2,
                          "More jobs hold memory for a file than there are places: \(service.updatedJobSummary())")

                try wait("A job that only computes waited for a file: \(service.updatedJobSummary())") {
                    FileService.reading.lookNow()
                    return ServiceTableTests.received.count == 1 && asleep(service) == count
                }
                try check(ServiceTableTests.received[0].id == 7, "A read that hung kept its place: \(service.updatedJobSummary())")

                try endsWhileReadsHang(host, service, file: file, held: held)
            }
        }
    }

    /// The first job prepares its answer from the file. One more job only computes.
    private static func startReaders(_ host: Host, _ count: Int, of file: UInt64) {
        var batch: [UInt8] = [0]
        for index in 0..<count {
            batch += start(100, id: UInt64(index + 1), preparing: index == 0, file: file)
        }
        host.apply(batch, layout: false)
        host.apply([0] + start(0, id: 7), layout: false)
    }

    /// Of six jobs whose reads hang, three are cancelled, and three more that come
    /// time out. The rest get their bytes when the reads go on.
    private static func endsWhileReadsHang(_ host: Host, _ service: WorkService, file: UInt64, held: HeldReads) throws {
        host.apply([0] + (1...3).flatMap { ServiceTableTests.cancel($0) }, layout: false)
        host.apply([0] + (8...10).flatMap { start(100, id: $0, timeout: 5, file: file) }, layout: false)
        try wait("A stopped job waited for its file: \(service.updatedJobSummary())") {
            asleep(service) == 3 && service.work.schedule.leaving == 0 && service.work.schedule.counts.timedOut == 3
        }
        // A job whose time ends in the queue has no worker, so nothing stops it.
        try check(service.work.schedule.counts.stopped >= 3, "A stop was lost: \(service.updatedJobSummary())")

        held.open()
        try wait("A read did not end: \(service.updatedJobSummary())") { ServiceTableTests.received.count == 7 && FileService.reading.load.running == 0 }
        let whole = Wire.serviceAnswer(tag: 10, [0, 0, 0, 0, 1], handleCount: 0, last: true)
        try check(ServiceTableTests.received.filter { (4...6).contains($0.id) && $0.bytes == whole }.count == 3, "A job did not get its bytes.")
    }

    /// The job has used one piece of 1 MiB and waits for the next, into its own
    /// memory or into a file that it builds. The read goes on when the job has gone.
    private static func stopsInTheMiddleOfAFile() throws {
        let size = 5 << 19, pieceReads = 16
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { unlink(path) }
        try Data(repeating: 7, count: size).write(to: URL(fileURLWithPath: path))
        let jobs: [@convention(c) (RocList, RocList) -> RocList] = [roc_test_reading_job, roc_test_copying_job]
        for job in jobs {
            try withService(job: job) { host, service in
                let held = HeldReads(after: pieceReads)
                try withFile(path, in: host, held: held) { file in
                    defer { held.open() }
                    host.apply([0] + start(size, id: 1, file: file), layout: false)
                    try wait("The second piece was not asked for.") { held.begun.load(ordering: .relaxed) == pieceReads + 1 }
                    host.apply([0] + ServiceTableTests.cancel(1), layout: false)
                    try wait("A stopped job waited for its file: \(service.updatedJobSummary())") {
                        service.work.schedule.leaving == 0 && service.work.schedule.running == 0
                    }
                    try check(service.work.schedule.counts.stopped == 1 && FileService.reading.load.running == 1, "The read did not outlast its job.")
                    held.open()
                    try wait("The read did not end.") { FileService.reading.load.running == 0 }
                    try check(held.begun.load(ordering: .relaxed) == pieceReads + 1, "A read went on for a job that had gone.")

                    host.apply([0] + start(size, id: 2, file: file), layout: false)
                    try wait("The next job did not get the file.") { ServiceTableTests.received.count == 1 }
                    try check(ServiceTableTests.received[0].bytes == Wire.serviceAnswer(tag: 10, [0, 0, 0, 0, 1], handleCount: 0, last: true), "The next job did not get its bytes.")
                }
            }
        }
    }

    private static func noStackLosesOnlyTheJob() throws {
        WorkerThread.refusesStacks = true
        defer { WorkerThread.refusesStacks = false }
        try withService { host, service in
            roc_test_waits_begin()
            host.apply([0] + start(0), layout: false)
            try wait("The job had no answer.") { ServiceTableTests.received.count == 1 }
            let fault = Wire.serviceAnswer(tag: 11, [WorkFault.resourceLimit.rawValue], handleCount: 0, last: true)
            try check(ServiceTableTests.received[0].bytes == fault && service.work.schedule.counts.lost == 1,
                      "A job without a stack must answer with ResourceLimit.")
            WorkerThread.refusesStacks = false
            roc_test_wake(1)
            host.apply([0] + start(1), layout: false)
            try wait("The next job did not run.") { ServiceTableTests.received.count == 2 }
            try check(service.work.schedule.counts.answered == 1, "The next job was lost.")
            roc_test_waits_end()
        }
    }
}

/// Allocates until it is stopped, or prepares a state.
private func allocatingPreparation(_ job: RocList, _ handles: RocList) -> PrepareForHost {
    // The name of the preparation comes first, and its index last.
    if job.elements!.loadUnaligned(fromByteOffset: job.length - 4, as: UInt32.self) == UInt32(ROC_TEST_ENDLESS) {
        job.releaseBytes()
        runUntilStopped()
    }
    return roc_test_ending_preparation(job, handles)
}
