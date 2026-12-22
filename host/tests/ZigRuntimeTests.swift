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
    // zio informs TSan of stack switches. It has no ASan switch hooks.
    #if HOST_TEST_ASAN
    private static let unsupported: UnsafeUnwind? = .coroutineStackSwitch
    #else
    private static let unsupported: UnsafeUnwind? = nil
    #endif

    static let cases: [Case] = [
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

            // Bind a test context only for these allocator calls. No job
            // or handle runs, so the worker pointer is never followed.
            let jump = UnsafeMutablePointer<jmp_buf>.allocate(capacity: 1)
            let stop = UnsafeMutablePointer<Atomic<UInt8>>.allocate(capacity: 1)
            stop.initialize(to: Atomic(0))
            let message = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
            let context = UnsafeMutablePointer<WorkerContext>.allocate(capacity: 1)
            context.initialize(to: WorkerContext(jump: jump, stop: stop, message: message,
                                                 tableStart: .init(message), worker: .init(message)))
            defer {
                context.discardHeap()
                context.deinitialize(count: 1)
                context.deallocate()
                message.deallocate()
                stop.deinitialize(count: 1)
                stop.deallocate()
                jump.deallocate()
            }
            try check(pthread_setspecific(workerKey, context) == 0, "Could not bind the test context.")
            defer { pthread_setspecific(workerKey, nil) }
            let block = rocAlloc(8, 8)
            block.storeBytes(of: UInt64(42), as: UInt64.self)
            try check(context.pointee.liveCount == 1 && context.pointee.liveBytes == 8,
                      "The worker allocation did not reach its heap.")
            let larger = rocRealloc(block, 24, 8)
            try check(larger.load(as: UInt64.self) == 42 && context.pointee.liveBytes == 24,
                      "The worker reallocation lost its value or its heap.")
            rocDealloc(larger, 8)
            try check(context.pointee.liveCount == 0 && context.pointee.head == nil,
                      "The worker deallocation left a live block.")
        },
        Case("ZigRuntimeTests.fatalThroughHeader",
             fatalMessage: "the worker runtime stopped: test panic") {
            "test panic".withCString { message -> Void in zl_host_fatal(message, 10) }
        },
        Case("ZigRuntimeTests.contextFollowsTask", unsafeUnwind: unsupported) {
            try check(zl_current() == nil, "The test thread has a worker context.")
            try check(zl_start(0, 0) == 0, "A runtime without executors started.")
            try check(zl_start(4, 0) == 1, "The runtime could not start four executors.")
            try check(zl_start(1, 0) == 0, "A second runtime started.")

            let count = 2_000
            let counters = UnsafeMutablePointer<UInt32>.allocate(capacity: count)
            counters.initialize(repeating: 0, count: count)
            let initial = zl_stat(ZL_STAT_COMPLETED)
            let before = zl_stat(ZL_STAT_MIGRATIONS)
            let yields = zl_stat(ZL_STAT_YIELDS)
            let tasks = (0..<count).map { zl_spawn(roc_test_zig_job, counters + $0) }
            let deadline = ContinuousClock.now + .seconds(45)
            while zl_stat(ZL_STAT_COMPLETED) < initial + UInt64(count) {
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
