import Darwin
import HostCore
import HostObserve
import Synchronization

/// What the jobs of a pool did that no answer says, for a spec.
final class JobTally: Sendable {
    private let most = Atomic<Int>(0)
    private let slices = Atomic<Int>(0)

    func gaveWay() { slices.add(1, ordering: .relaxed) }
    /// How often a job gave way after its slice.
    var preempted: Int { slices.load(ordering: .relaxed) }

    func note(peak: Int) { most.max(peak, ordering: .relaxed) }

    /// The most memory that one job had, in MiB rounded up.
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
    private let tries = Atomic<Int64>(0), gaveWay = Atomic<Int64>(0), refusals = Atomic<Int64>(0)

    private struct Running {
        /// When the current stretch began.
        var since: Int64?
        /// The processor time of its thread then, and the thread.
        var cpuSince: Int64 = 0
        var port: mach_port_t = 0
        /// Added up over the stretches, since each can be on another thread.
        var cpu: Int64 = 0
        /// The thread of the last stretch, or zero before the first.
        var thread: Int64 = 0
        var total: Int64 = 0
        var waits: Int64 = 0
        /// Since when it could have run but had no thread, and how long that was in all.
        var readySince: Int64?
        var ready: Int64 = 0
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
            let now = token.now()
            if let ready = $0.readySince { $0.ready += now - ready }
            $0.readySince = nil
            $0.since = now
            $0.port = pthread_mach_thread_np(pthread_self())
            $0.cpuSince = HostClock.threadCPU()
            $0.thread = thread
        }
    }

    /// A worker has the job, or what it waited for has come. It runs when its turn comes.
    func becomesReady() {
        running.withLock { if $0.readySince == nil { $0.readySince = token.now() } }
    }

    /// The call returned.
    func pause() {
        running.withLock { state in end(&state) }
    }

    /// The job lets its thread go, to wait or only to let others go first.
    func wait(isWait: Bool = true) {
        running.withLock { state in
            end(&state)
            if !isWait { state.readySince = token.now() }
            if isWait, !state.closed { state.waits += 1 }
        }
    }

    private func end(_ state: inout Running) {
        guard let start = state.since else { return }
        state.since = nil
        if !state.closed { note(&state, from: start, to: token.now(), cpu: HostClock.threadCPU()) }
    }

    private func note(_ state: inout Running, from start: Int64, to end: Int64, cpu: Int64) {
        token.span(.roc, thread: state.thread, start: start, end: end)
        state.total += end - start
        state.cpu += max(0, cpu - state.cpuSince)
    }

    /// The task's limit or zero, the most bytes the job had live, and what its
    /// worker still holds. Call it before `markEnded`.
    func setMemory(limit: Int, peak: Int, kept: Int) {
        self.limit.store(Int64(limit), ordering: .relaxed)
        self.peak.store(Int64(peak), ordering: .relaxed)
        self.kept.store(Int64(kept), ordering: .relaxed)
    }

    /// `tries` counts how often a stop tried to interrupt it, and `slices` how often
    /// it gave way after its slice and was asked to once more.
    func markEnded(tries: UInt32 = 0, slices: (gaveWay: UInt32, refusals: UInt32) = (0, 0)) {
        self.tries.store(Int64(tries), ordering: .relaxed)
        gaveWay.store(Int64(slices.gaveWay), ordering: .relaxed)
        refusals.store(Int64(slices.refusals), ordering: .relaxed)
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
        let (thread, run, cpu, waits, ready) = running.withLock { state in
            state.closed = true
            if let start = state.since, start <= end {
                // It still runs, and can't leave its thread before this returns.
                note(&state, from: start, to: end, cpu: ObserveSampler.threadCPU(state.port) ?? state.cpuSince)
            }
            return (state.thread, state.total, state.cpu, state.waits, state.ready + (state.readySince.map { max(0, end - $0) } ?? 0))
        }
        // A job that never ran has no worker thread. Its end belongs to the UI.
        token.workerJob(thread: thread == 0 ? token.session.ui : thread, task: task,
                        queued: queued, started: start, ended: end, waited: waited, run: run, cpu: cpu, waits: waits,
                        tries: actualEnd >= 0 ? tries.load(ordering: .relaxed) : 0,
                        slices: (actualEnd >= 0 ? gaveWay.load(ordering: .relaxed) : 0, actualEnd >= 0 ? refusals.load(ordering: .relaxed) : 0, ready),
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
