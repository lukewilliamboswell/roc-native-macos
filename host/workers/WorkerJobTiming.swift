import HostCore
import HostObserve
import Synchronization

/// The most memory that one job of a pool had, for a spec.
final class JobMemory: Sendable {
    private let most = Atomic<Int>(0)

    func note(peak: Int) { most.max(peak, ordering: .relaxed) }

    /// In MiB, rounded up.
    var peakMib: Int { (most.load(ordering: .relaxed) + (1 << 20) - 1) >> 20 }
}

/// A job's times. The worker marks where it runs Roc and records each stretch
/// between two waits as it ends. The main thread records the job, and what
/// still runs when the host is torn down.
final class WorkerJobTiming: Sendable {
    let token: ObservedEffect
    let task: String
    let queued: Int64
    @MainActor var started: Int64?
    @MainActor var waited = false
    /// When the running job was told to stop.
    @MainActor var stopRequested: Int64?
    private let ended = Atomic<Int64>(-1)
    private let tries = Atomic<Int64>(0)

    private struct Running {
        /// When the current stretch began.
        var since: Int64?
        /// The thread of the last stretch, or zero before the first.
        var thread: Int64 = 0
        var total: Int64 = 0
        var waits: Int64 = 0
        var closed = false
    }
    private let running = Mutex(Running())

    /// The job's own allocations, apart from those of the state it prepared.
    /// Which job prepares a state, or replaces another's, depends on the pool.
    let workCost = Cost()
    let prepareCost = Cost()
    private let limit = Atomic<Int64>(0), peak = Atomic<Int64>(0), kept = Atomic<Int64>(0)

    init(_ token: ObservedEffect, task: String) {
        self.token = token
        self.task = task
        queued = token.now()
    }

    /// Roc runs on this thread from now, until `pause`.
    func run(on thread: Int64) {
        running.withLock {
            $0.since = token.now()
            $0.thread = thread
        }
    }

    /// The call returned.
    func pause() {
        running.withLock { state in end(&state) }
    }

    /// The job lets its thread go.
    func wait() {
        running.withLock { state in
            end(&state)
            if !state.closed { state.waits += 1 }
        }
    }

    private func end(_ state: inout Running) {
        guard let start = state.since else { return }
        state.since = nil
        if !state.closed { note(&state, from: start, to: token.now()) }
    }

    private func note(_ state: inout Running, from start: Int64, to end: Int64) {
        token.span(.roc, thread: state.thread, start: start, end: end)
        state.total += end - start
    }

    /// The task's limit or zero, the most bytes the job had live, and what its
    /// worker still holds. Call it before `markEnded`.
    func setMemory(limit: Int, peak: Int, kept: Int) {
        self.limit.store(Int64(limit), ordering: .relaxed)
        self.peak.store(Int64(peak), ordering: .relaxed)
        self.kept.store(Int64(kept), ordering: .relaxed)
    }

    /// `tries` counts how often a stop tried to interrupt it.
    func markEnded(tries: UInt32 = 0) {
        self.tries.store(Int64(tries), ordering: .relaxed)
        ended.store(token.now(), ordering: .releasing)
    }

    /// When the job ended, or nil while it runs.
    var endedAt: Int64? {
        let end = ended.load(ordering: .acquiring)
        return end >= 0 ? end : nil
    }

    @MainActor
    func record(outcome: ObserveOutcome, cutoff: Int64? = nil) {
        let cutoff = cutoff ?? token.now()
        let actualEnd = ended.load(ordering: .acquiring)
        let end = actualEnd >= 0 ? min(actualEnd, cutoff) : cutoff
        let start = started ?? end
        let (thread, run, waits) = running.withLock { state in
            state.closed = true
            if let start = state.since, start <= end { note(&state, from: start, to: end) }
            return (state.thread, state.total, state.waits)
        }
        // A job that never ran has no worker thread. Its end belongs to the UI.
        token.workerJob(thread: thread == 0 ? token.session.ui : thread, task: task,
                        queued: queued, started: start, ended: end, waited: waited, run: run, waits: waits,
                        tries: actualEnd >= 0 ? tries.load(ordering: .relaxed) : 0,
                        stop: stopRequested.map { ($0, actualEnd >= 0 ? end : nil) }, outcome: outcome,
                        work: actualEnd >= 0 ? workCost.value : .none, prepare: actualEnd >= 0 ? prepareCost.value : .none,
                        memory: actualEnd >= 0 ? (limit.load(ordering: .relaxed), peak.load(ordering: .relaxed), kept.load(ordering: .relaxed)) : (0, 0, 0))
    }

    /// Written before `markEnded`, and read after it.
    final class Cost: Sendable {
        private let calls = Atomic<Int64>(0)
        private let bytes = Atomic<Int64>(0)

        func set(_ after: AllocTally, since before: AllocTally) {
            calls.store(after.allocs - before.allocs, ordering: .relaxed)
            bytes.store(after.allocatedBytes - before.allocatedBytes, ordering: .relaxed)
        }

        fileprivate var value: AllocationCost {
            AllocationCost(calls: calls.load(ordering: .relaxed), bytes: bytes.load(ordering: .relaxed))
        }
    }
}
