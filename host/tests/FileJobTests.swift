import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost
import Synchronization

@MainActor
enum FileJobTests {
    static let cases: [Case] = [
        Case("FileJobTests.cancelWhileRunningOnFileQueue") {
            try check(Thread.isMainThread, "File jobs must be cancelled from the main thread.")
            let files = FileService(ServiceContext(requests: Requests(pending: Pending()), pageHandles: HandleTable()), ServiceWindow(nil))
            let ready = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let observed = Mutex(false)
            for round in 1...1_000 {
                let job = FileJob()
                try check(!job.isCancelled, "A new file job was already cancelled.")
                files.queue.async {
                    ready.signal()
                    let deadline = DispatchTime.now() + 2
                    var cancelled = false
                    while DispatchTime.now() < deadline {
                        // The worker checks this between chunks, while the
                        // main thread can cancel through the effect handler.
                        cancelled = job.isCancelled
                        if cancelled { break }
                        sched_yield()
                    }
                    let sawCancellation = cancelled && !Thread.isMainThread
                    observed.withLock { $0 = sawCancellation }
                    done.signal()
                }
                try check(ready.wait(timeout: .now() + 2) == .success, "File job \(round) did not start.")
                job.cancel()
                try check(done.wait(timeout: .now() + 3) == .success, "File job \(round) did not finish.")
                try check(observed.withLock { $0 }, "File job \(round) did not see cancellation on its queue.")
            }
        },
    ]
}
