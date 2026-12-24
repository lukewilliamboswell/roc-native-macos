import EngineStub
import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

/// Jobs that give way after their slice, with Swift's frames below them. The app's
/// timer asks them to, because an older job computes on the only thread that a job
/// past its slice can keep (host/zig/src/turns.zig). The pool here has room for one job
/// of each task, so jobs that are to have begun together are of different tasks.
@MainActor
enum WorkerSliceTests {
    static let cases: [Case] = [
        Case("WorkerSliceTests.preparationsAndReleasesMove", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, preparationsAndReleasesMove),
        Case("WorkerSliceTests.aStopEndsAPreparationThatIsAway", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, aStopEndsAPreparationThatIsAway),
        Case("WorkerSliceTests.aJobThatIsAwayIsNotAtRest", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, aJobThatIsAwayIsNotAtRest),
        Case("WorkerSliceTests.aSaveGoesBeforeEndlessJobs", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, aSaveGoesBeforeEndlessJobs),
        Case("WorkerSliceTests.aCertainQuitStopsWhatDoesNotSave", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, aCertainQuitStopsWhatDoesNotSave),
        Case("WorkerSliceTests.aTimeoutEndsAJobInTheLine", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, aTimeoutEndsAJobInTheLine),
        Case("WorkerSliceTests.aSecondJobOfATaskWaitsForTheFirst", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, aSecondJobOfATaskWaitsForTheFirst),
        Case("WorkerSliceTests.jobsComeAfterThePage", jobsComeAfterThePage),
    ]

    private static func preparationsAndReleasesMove() throws {
        try withStub { recording in
            let worker = Worker(1, recording)
            let first = try worker.run(.prepare, input: 7, moves: 1)
            guard case .done(let answer, _, .state) = first, answer == bytes(of: 7) else { throw problem("The first preparation: \(first)") }
            try check(roc_test_preparation_status() == 254, "A preparation could wait after it had given way.")
            // The release of the state before it, and then the preparation.
            let second = try worker.run(.prepare, input: 8, moves: 2)
            guard case .done(bytes(of: 8), _, .state) = second else { throw problem("The second preparation: \(second)") }
            let asked = try worker.run(.ask, input: 0, moves: 0)
            guard case .done(bytes(of: 8), _, .state) = asked else { throw problem("The state after the moves: \(asked)") }
            try worker.forget()
            guard case .done(let left, _, .nothing) = try worker.run(.work, input: 1, moves: 0), left.dropFirst() == [0] else { throw problem("The instance still holds memory after the release.") }
            try worker.stop()

            try check(recording?.writer.stop() == .complete, "The capture failed to close.")
            let db = try SqliteLibrary(path: recording!.output.path, flags: SqliteLibrary.reader)
            // Each of two preparations and two releases, with the thread that each part had.
            let sizes = [ROC_TEST_PREPARE_BYTES, ROC_TEST_FORGET_BYTES].flatMap { ["\($0)", "\($0 + 1)"] }.joined(separator: ",")
            try ObserveAllocationTests.expect(db, """
                WITH a AS (SELECT thread_id, bytes, ROW_NUMBER() OVER (PARTITION BY bytes ORDER BY id) AS call FROM allocations WHERE kind='alloc' AND bytes IN (\(sizes)))
                SELECT COUNT(*) || ' ' || SUM(b.thread_id<>a.thread_id) FROM a JOIN a AS b ON b.call=a.call AND b.bytes=a.bytes+1
                """, "4 \(roc_test_thread_changes())")
        }
    }

    private static func aStopEndsAPreparationThatIsAway() throws {
        try withStub { _ in
            let worker = Worker(1, nil)
            let before = roc_test_computing()
            worker.send(.prepare, input: UInt32(ROC_TEST_ENDLESS))
            try wait("The preparation did not start.") { roc_test_computing() > before }
            let elder = Worker(2, nil)
            elder.sendEndless()
            // Nothing counts on while it is away.
            var last = roc_test_turned(), since = HostClock.now()
            try wait("The preparation did not give way.") {
                _ = zl_skip(10)
                let turned = roc_test_turned()
                if turned != last { (last, since) = (turned, HostClock.now()) }
                return HostClock.now() - since > 30_000_000
            }
            worker.stopSoon()
            try wait("The stopped preparation kept its worker.") { worker.isRetired }
            try check(worker.answers == 0 && roc_test_turned() == last, "A preparation that was stopped while it was away went on.")
            // The next job is the first of an instance that has no state.
            let next = Worker(3, nil)
            let outcome = try next.run(.prepare, input: 9, moves: 1, elder: elder)
            guard case .done(bytes(of: 9), _, .state) = outcome else { throw problem("The next preparation: \(outcome)") }
            try next.forget()
            try next.stop()
        }
    }

    /// `await-work` and `advance-time` end when all is at rest, so a job that has no
    /// thread and could go on must count as one that computes.
    private static func aJobThatIsAwayIsNotAtRest() throws {
        try WorkerWaitTests.withService(job: roc_test_endless_job) { host, service in
            service.work.schedule.limit = 1
            service.holdClock()
            defer { zl_hold(0) }
            host.apply([0] + WorkerWaitTests.start(0) + WorkerWaitTests.start(1, task: "other"), layout: false)
            for (count, computing) in [1, 2, 2].enumerated() {
                try MainLoop.wait { service.computing() == computing }
                try check(service.work.tally.preempted == count / 2, "\(service.work.tally.preempted) jobs gave way after \(count) slices.")
                try check(!service.isAtRest() && service.restingWork == nil, "\(computing) jobs compute, and all was at rest.")
                if count < 2 { try check(service.moveClock(by: 10), "The clock did not move.") }
            }
            try check(service.work.schedule.live == 2 && service.work.schedule.running == 2, "The job that is away lost its worker.")
            var ended: Host.WorkEnd?
            Task { @MainActor in ended = await host.awaitWorkOrTimeout(.milliseconds(50)) }
            try MainLoop.wait { ended != nil }
            try check(ended == .timedOut, "The wait for all work ended while a job was away.")
            host.apply([0] + ServiceTableTests.cancel(1) + ServiceTableTests.cancel(2), layout: false)
            try MainLoop.wait { service.isAtRest() && service.work.schedule.leaving == 0 }
        }
    }

    /// An endless job, and a younger one that gave way to it after its slice.
    private static func withJobAway(_ younger: (Host) throws -> [UInt8], _ body: (Host, WorkService) throws -> Void) throws {
        try WorkerWaitTests.withService(job: roc_test_computing_job) { host, service in
            service.work.schedule.limit = 1
            service.holdClock()
            defer { zl_hold(0) }
            roc_test_computing_begin(false)
            host.apply([0] + WorkerWaitTests.start(0) + (try younger(host)), layout: false)
            for computing in 1...2 {
                try MainLoop.wait { service.computing() == computing && roc_test_computing_begun() == computing }
                try check(service.moveClock(by: 10), "The clock did not move.")
            }
            try MainLoop.wait { service.work.tally.preempted == 1 && service.computing() == 2 }
            try body(host, service)
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            try MainLoop.wait { service.isAtRest() && service.work.schedule.leaving == 0 }
        }
    }

    private static func aSaveGoesBeforeEndlessJobs() throws {
        let files = InFlight()
        try withJobAway({ host in
            (host.serviceTable[8] as? WorkService)?.inFlight = files
            return WorkerWaitTests.start(1, task: "save", saves: true)
        }) { host, service in
            let quit = QuitWait(for: files, ask: nil)
            var ends: [Bool] = []
            try check(quit.begin(canStay: true) { ends.append($0) }, "The quit did not wait for the save.")
            host.apply([0] + WorkerWaitTests.start(1, id: 3, task: "other save", saves: true), layout: false)
            try check(service.work.jobs[3]?.goesFirst == true && service.work.jobs[1]?.goesFirst == false, "A save that began during the quit waits behind an endless job.")
            roc_test_computing_end()
            try MainLoop.wait { ends == [true] }
            try MainLoop.wait { ServiceTableTests.received.count == 2 }
            // Both end at once, each on its own thread.
            try check(Set(ServiceTableTests.received.map(\.id)) == [2, 3] && service.work.schedule.running == 1, "The saves ended as \(ServiceTableTests.received.map(\.id)).")
        }
    }

    private static func aCertainQuitStopsWhatDoesNotSave() throws {
        let files = InFlight()
        try withJobAway({ host in
            (host.serviceTable[8] as? WorkService)?.inFlight = files
            return WorkerWaitTests.start(1, task: "save", saves: true)
        }) { _, service in
            service.stopStarting()
            try check(service.work.schedule.counts.stopped == 1 && service.isSaving, "The endless job goes on, or the save does not.")
            roc_test_computing_end()
            try MainLoop.wait { !service.isSaving && service.work.schedule.leaving == 0 }
            try check(service.work.schedule.counts.answered == 1, "The save did not end.")
        }
    }

    /// A job woke behind first slices that have every thread, and its time is over.
    private static func aTimeoutEndsAJobInTheLine() throws {
        try WorkerWaitTests.withService(job: roc_test_computing_job) { host, service in
            service.work.schedule.limit = 1
            service.holdClock()
            roc_test_waits_begin()
            defer {
                roc_test_waits_end()
                zl_hold(0)
            }
            roc_test_computing_begin(true)
            host.apply([0] + WorkerWaitTests.start(1, id: 1, timeout: 1_000), layout: false)
            try MainLoop.wait {
                service.heedWaits()
                return service.work.schedule.asleep == 1
            }
            for id in 2...3 {
                host.apply([0] + WorkerWaitTests.start(0, id: UInt64(id), task: id == 3 ? "other" : "wait"), layout: false)
                try MainLoop.wait { roc_test_computing_begun() == id - 1 }
                if id == 2 { try check(service.moveClock(by: 10), "The clock did not move.") }
            }
            let end = try require(service.work.jobs[1], "The job has gone.").end(after: 1_000)
            roc_test_wake(1)
            try MainLoop.wait {
                service.heedWaits()
                return service.work.schedule.asleep == 0
            }
            service.endOverdue(at: end)
            try MainLoop.wait { service.work.schedule.leaving == 0 }
            try check(roc_test_computing_begun() == 2 && service.work.schedule.counts.timedOut == 1, "The job went on after its time: \(service.updatedJobSummary())")
            try check(ServiceTableTests.received.map(\.id) == [1] && ServiceTableTests.received[0].bytes == Wire.serviceAnswer(tag: 7, [], handleCount: 0, last: true), "The job had another end.")
            host.apply([0] + ServiceTableTests.cancel(2) + ServiceTableTests.cancel(3), layout: false)
            try MainLoop.wait { service.isAtRest() && service.work.schedule.leaving == 0 }
        }
    }

    /// A job of another task passes it, and it begins once the first has ended.
    private static func aSecondJobOfATaskWaitsForTheFirst() throws {
        try WorkerWaitTests.withService(job: roc_test_computing_job) { host, service in
            service.work.schedule.limit = 1
            service.holdClock()
            defer { zl_hold(0) }
            roc_test_computing_begin(false)
            host.apply([0] + WorkerWaitTests.start(0) + WorkerWaitTests.start(1), layout: false)
            try MainLoop.wait { roc_test_computing_begun() == 1 }
            try check(service.moveClock(by: 10), "The clock did not move.")
            // The pool has a place now, which the other task's job takes.
            host.apply([0] + WorkerWaitTests.start(1, id: 3, task: "other"), layout: false)
            try MainLoop.wait { service.work.schedule.isRunning(3) }
            try check(service.work.schedule.isRunning(1) && !service.work.schedule.isRunning(2), "The second job of the task began beside the first.")
            try MainLoop.wait { roc_test_computing_begun() == 2 }
            try check(service.moveClock(by: 10), "The clock did not move.")
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            try MainLoop.wait { service.work.schedule.isRunning(2) }
            roc_test_computing_end()
            try MainLoop.wait { service.isAtRest() && service.work.schedule.leaving == 0 }
            try check(service.work.schedule.counts.answered == 2 && service.work.schedule.counts.stopped == 1, "The jobs ended otherwise: \(service.updatedJobSummary())")
        }
    }

    /// The system gives a core to the page first when both want one.
    private static func jobsComeAfterThePage() throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        var stub = EngineStubResults()
        stub.workCall = plainJob
        roc_test_engine_set_results(stub)
        let worker = Worker(1, nil)
        guard case .done(let answer, _, _) = try worker.run(.work, input: 1, moves: 0) else { throw problem("The job failed.") }
        let job = UInt32(answer[0]), page = QOS_CLASS_USER_INTERACTIVE.rawValue
        try check(job != QOS_CLASS_UNSPECIFIED.rawValue && job < page, "A job has the class \(job), and the page \(page).")
        try worker.stop()
    }

    // MARK: The stage

    private static func withStub(_ body: (Observe?) throws -> Void) throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        var stub = EngineStubResults()
        stub.prepareCall = roc_test_moving_preparation
        stub.askCall = roc_test_telling_job
        stub.forgetCall = roc_test_moving_forget
        stub.workCall = plainJob
        roc_test_engine_set_results(stub)
        // A slice ends when the test says so, and the rest of the timer is the app's.
        zl_hold(1)
        defer { zl_hold(0) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = try Observe(options: .init(detail: .full, lossless: true, destination: directory.path, sampleRate: 1, detailBuffer: 1),
                                    onFailure: { print($0) }, onLimit: {})
        defer { recording.writer.stop() }
        try body(recording)
    }

    private static func problem(_ message: String, line: UInt = #line) -> CheckFailure {
        CheckFailure(message: message, file: #filePath, line: line)
    }

    nonisolated private static func bytes(of state: UInt64) -> [UInt8] { withUnsafeBytes(of: state.littleEndian, Array.init) }

    private static func wait(_ why: String, until done: () -> Bool) throws {
        let began = HostClock.now()
        while !done(), HostClock.now() - began < 20_000_000_000 { usleep(1_000) }
        try check(done(), why)
    }

    /// One worker, with orders that come after all others in line.
    @MainActor
    private final class Worker {
        private final class Said: Sendable {
            let outcomes = Mutex<[JobOutcome]>([])
            let forgot = Atomic(0), retired = Atomic(false)
        }
        private let said = Said()
        private let thread: WorkerThread
        private let tally = JobTally()
        private var runs: UInt64 = 0

        init(_ seq: Int, _ recording: Observe?) {
            thread = WorkerThread(seq: seq, observation: recording, tally: tally) { [said] _, reply in
                switch reply {
                case .answered(_, let outcome): said.outcomes.withLock { $0.append(outcome) }
                case .forgot: said.forgot.add(1, ordering: .relaxed)
                case .retired: said.retired.store(true, ordering: .releasing)
                default: break
                }
            }
        }

        var answers: Int { said.outcomes.withLock { $0.count } }
        var isRetired: Bool { said.retired.load(ordering: .acquiring) }

        private func order(_ mode: WorkerSchedule.Mode, input: UInt32) -> JobOrder {
            runs += 1
            let input = withUnsafeBytes(of: input.littleEndian, Array.init)
            return JobOrder(id: runs, task: "slice", mode: mode, payload: input, handles: .none,
                            prepare: mode == .prepare ? PreparationInput(name: "", bytes: input, handles: .none) : .none,
                            maxOutput: 0, turn: runs)
        }

        func send(_ mode: WorkerSchedule.Mode, input: UInt32) { thread.send(.run(order(mode, input: input))) }

        /// It is older than every other, so the others give way to it.
        func sendEndless() { thread.send(.run(order(.work, input: 0)), place: 0) }

        /// Run an order in which `moves` calls give way.
        func run(_ mode: WorkerSchedule.Mode, input: UInt32, moves: UInt32, elder: Worker? = nil) throws -> JobOutcome {
            let before = answers, moved = roc_test_moves()
            send(mode, input: input)
            if moves == 0 {
                try WorkerSliceTests.wait("The job did not answer.") { self.answers > before }
            } else {
                try giveWay(elder) { self.answers > before }
            }
            try check(roc_test_moves() - moved == moves, "\(roc_test_moves() - moved) calls gave way, and not \(moves).")
            return said.outcomes.withLock { $0.last! }
        }

        func forget() throws {
            let before = said.forgot.load(ordering: .relaxed), moved = roc_test_moves()
            runs += 1
            thread.send(.forget(turn: runs))
            try giveWay(nil) { self.said.forgot.load(ordering: .relaxed) > before }
            try check(roc_test_moves() - moved == 1, "A release did not give way.")
        }

        /// Older jobs take its thread, again and again, until it is done.
        private func giveWay(_ elder: Worker?, until done: () -> Bool) throws {
            var elder = elder
            for round in 0..<2_000 where !done() {
                let other = elder ?? Worker(100 + round, nil)
                if elder == nil { other.sendEndless() }
                elder = nil
                for _ in 0..<4 where !done() {
                    _ = zl_skip(10)
                    usleep(300)
                }
                try other.stop()
            }
            try check(done(), "The call did not end.")
        }

        func stopSoon() { thread.stop() }
        func stop() throws {
            thread.stop()
            try WorkerSliceTests.wait("A stopped worker did not end.") { self.isRetired }
        }
    }
}

/// It never ends for the input 0. Else it answers its thread's class, and whether its
/// instance held memory before it.
private func plainJob(_ job: RocList, _ handles: RocList) -> RocList {
    if job.bytes.first == 0 { return roc_test_endless_job(job, handles) }
    job.releaseBytes()
    let held: UInt8 = WorkerContext.current!.pointee.liveBytes == 0 ? 0 : 1
    return .ownedBytes([0, 0, 0, 0, UInt8(truncatingIfNeeded: qos_class_self().rawValue), held])
}
