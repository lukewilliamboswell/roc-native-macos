import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
import RocHost
import Synchronization

/// Register the workers with the ABI, as an app with their grant does before it starts.
/// A process keeps the hooks from then on. A stopped worker unwinds its job after the page
/// has gone, so a case that took them away could end while the job still allocates.
@MainActor
func registerWorkers() {
    if workerRuntimeHooks == nil { installWorkerHooks() }
}

/// One worker outside a pool, which gets its jobs one at a time. A worker says more than
/// its answers, such as that a job has computed past its slice, so this waits for the
/// answer. `stop` returns when the coroutine has ended, and only then can a test take
/// away what the job uses.
@MainActor
final class TestWorker {
    private final class Said: Sendable {
        let outcome = Mutex<(job: UInt64, outcome: JobOutcome)?>(nil)
        let answered = DispatchSemaphore(value: 0), retired = DispatchSemaphore(value: 0)
    }
    private let said = Said()
    private let thread: WorkerThread
    private var isStopped = false

    /// `board` runs on the thread that has news of a job, and `atAnswer` on the worker's
    /// before `run` returns.
    init(observation: Observe? = Observe.current, onBoard: @escaping @Sendable () -> Void = {},
         atAnswer: @escaping @Sendable (WorkerThread) -> Void = { _ in }) {
        thread = WorkerThread(seq: 0, observation: observation) { [said] worker, reply in
            switch reply {
            case .answered(let job, let outcome):
                atAnswer(worker)
                said.outcome.withLock { $0 = (job, outcome) }
                said.answered.signal()
            case .retired: said.retired.signal()
            case .board: onBoard()
            case .forgot, .wantsPlace: break
            }
        }
    }

    func run(_ task: String, id: UInt64 = 1, payload: [UInt8] = [], handles: SentHandles = .none) throws -> JobOutcome {
        thread.send(.run(JobOrder(id: id, task: task, mode: .work, payload: payload, handles: handles,
                                  prepare: .none, maxOutput: 0)))
        guard said.answered.wait(timeout: .now() + 10) == .success else { fatal("the job \"\(task)\" of a test did not answer") }
        let last = try require(said.outcome.withLock { $0 }, "The job \"\(task)\" has no outcome.")
        try check(last.job == id, "The worker answered job \(last.job), not \(id).")
        return last.outcome
    }

    func stop() {
        if isStopped { return }
        isStopped = true
        thread.stop()
        guard said.retired.wait(timeout: .now() + 10) == .success else { fatal("the worker of a test did not end") }
    }
}
