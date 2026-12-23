import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

@MainActor
enum ZigRuntimeTests {
    /// A child that a bad access ends, by the signal itself and after it named
    /// the thread and the function. The runner has installed the report before the
    /// worker runtime started, as an app does.
    private static func signal(_ name: String, reports place: String, _ fail: @escaping @MainActor () -> Void) -> Case {
        Case("ZigRuntimeTests.\(name)", process: .own { child in
            try check(child.reason == .uncaughtSignal && child.status == SIGSEGV,
                      "The child ended with \(child.status), not by its signal.\n\(child.errorText)")
            let lines = child.errorText.split(separator: "\n").map(String.init)
            let first = try require(lines.firstIndex { $0.hasSuffix("the app stopped on signal 11 at the address 0x8 \(place)") },
                                    "The signal or its thread is missing.\n\(child.errorText)")
            try check(lines[(first + 1)...].contains { $0.hasPrefix("  0 app _roc_test_bad_store + ") },
                      "The function is missing.\n\(child.errorText)")
            try check(lines.contains { $0.hasPrefix("  the recording ends ") } == (name == "aSignalInACoroutine"),
                      "The report is wrong about a recording.\n\(child.errorText)")
        }, sanitizerSkip: .ownSignalReport) {
            fail()
            Thread.sleep(forTimeInterval: 5)
        }
    }

    static let cases: [Case] = [
        signal("aSignalOnTheMainThread", reports: "on the main thread") { roc_test_bad_store() },
        signal("aSignalOnAnotherThread", reports: "on the thread \"a test thread\"") {
            let thread = Thread { roc_test_bad_store() }
            thread.name = "a test thread"
            thread.start()
        },
        // The worker runtime has its own handler, which passes the signal on.
        signal("aSignalInACoroutine", reports: "on a thread without a name") {
            zl_recorded(HostClock.now())
            _ = zl_spawn({ _ in roc_test_bad_store(); return 0 }, nil, nil)
        },
        Case("ZigRuntimeTests.runtimeHooks") {
            try check(workerRuntimeHooks == nil, "The test process started with worker hooks.")
            let page = rocAlloc(16, 8)
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            try check(workerRuntimeHooks != nil, "Worker registration left the hooks empty.")
            // Without a current worker, even a pre-registration block
            // must still be recognized as a page allocation.
            rocDealloc(rocRealloc(page, 32, 8), 8)
            try check(WorkerContext.current == nil, "Registration installed a worker on main.")

        },
        Case("ZigRuntimeTests.workerHeap") {
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            // The job checks its own heap, and answers with what it found.
            var stub = EngineStubResults()
            stub.workCall = { job, _ in
                job.releaseBytes()
                guard let context = WorkerContext.current, context.pointee.liveCount == 0 else { return .ownedBytes([0, 0, 0, 0, 1]) }
                let block = rocAlloc(8, 8)
                block.storeBytes(of: UInt64(42), as: UInt64.self)
                guard context.pointee.liveCount == 1, context.pointee.liveBytes == 8 else { return .ownedBytes([0, 0, 0, 0, 2]) }
                let larger = rocRealloc(block, 24, 8)
                guard larger.load(as: UInt64.self) == 42, context.pointee.liveBytes == 24 else { return .ownedBytes([0, 0, 0, 0, 3]) }
                rocDealloc(larger, 8)
                guard context.pointee.liveCount == 0, context.pointee.head == nil else { return .ownedBytes([0, 0, 0, 0, 4]) }
                return .ownedBytes([0, 0, 0, 0, 0])
            }
            roc_test_engine_set_results(stub)
            let replied = DispatchSemaphore(value: 0)
            let result = Mutex<[UInt8]>([])
            let worker = WorkerThread(seq: 0) { _, reply in
                if case .answered(_, .done(let output, _, _)) = reply { result.withLock { $0 = output } }
                replied.signal()
            }
            defer { worker.stop() }
            worker.send(.run(JobOrder(id: 1, task: "heap", mode: .work, payload: [1], handles: .none, prepare: .none, maxOutput: 0)))
            try check(replied.wait(timeout: .now() + 10) == .success, "The job did not answer.")
            try check(result.withLock { $0 } == [0], "The job's allocations did not use its own heap: \(result.withLock { $0 }).")
        },
        Case("ZigRuntimeTests.noCallInsideACall",
             fatalMessage: "a hosted function called back into the worker instance that called it") {
            installWorkerHooks()
            var stub = EngineStubResults()
            stub.workCall = callingJob
            roc_test_engine_set_results(stub)
            WorkerRuntime.start(limit: 1)
            let worker = WorkerThread(seq: 0) { _, _ in }
            for id: UInt64 in 1...2 {
                worker.send(.run(JobOrder(id: id, task: "inside", mode: .work, payload: [1], handles: .none, prepare: .none, maxOutput: 0)))
            }
            nextOrder.store(1, ordering: .releasing)
            Thread.sleep(forTimeInterval: 10)
        },
        Case("ZigRuntimeTests.fatalThroughHeader",
             fatalMessage: "the worker runtime stopped: test panic") {
            "test panic".withCString { message -> Void in zl_host_fatal(message, 10) }
        },
        Case("ZigRuntimeTests.contextFollowsTask") {
            try check(zl_current() == nil, "The test thread has a worker context.")
            try check(zl_max_threads() >= WorkerSchedule.executors(limit: WorkerSchedule.maxLimit),
                      "The largest pool needs more threads than the runtime starts.")
            try check(zl_start(1, 0) == 0, "A second runtime started.")

            let count = 2_000
            let counters = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
            counters.initialize(repeating: 0, count: count)
            let initial = roc_test_zig_jobs_finished()
            let before = zl_stat(ZL_STAT_MIGRATIONS)
            let yields = zl_stat(ZL_STAT_YIELDS)
            let tasks = (0..<count).map { zl_spawn(roc_test_zig_job, counters + $0, nil) }
            let deadline = ContinuousClock.now + .seconds(45)
            while roc_test_zig_jobs_finished() < initial + UInt32(count) {
                if ContinuousClock.now >= deadline {
                    // Running jobs still own their counters, so stop the runner.
                    fatal("The worker runtime timed out before all test jobs finished.")
                }
                Thread.sleep(forTimeInterval: 0.001)
            }
            defer {
                for task in tasks { zl_drop(task) }
                counters.deinitialize(count: count)
                counters.deallocate()
            }
            try check(tasks.allSatisfy { $0 != nil }, "A spawned job had no handle.")
            try check((0..<count).allSatisfy { counters[$0] == 100 },
                      "A worker resumed with another job's context.")
            try check(zl_stat(ZL_STAT_YIELDS) - yields == UInt64(count * 100),
                      "The runtime did not count every yield.")
            try check(zl_stat(ZL_STAT_MIGRATIONS) > before, "No job resumed on another thread.")
            try check(zl_current() == nil, "A job's context escaped onto the test thread.")
        },
    ]
}

/// Set once the second order is in the mailbox.
private let nextOrder = Atomic<Int>(0)

/// A job that has its worker take the next order, as a hosted function might.
private func callingJob(_ job: RocList, _ handles: RocList) -> RocList {
    job.releaseBytes()
    while nextOrder.load(ordering: .acquiring) == 0 { sched_yield() }
    _ = WorkerContext.current!.pointee.thread.step()
    return .ownedBytes([0, 0, 0, 0])
}
