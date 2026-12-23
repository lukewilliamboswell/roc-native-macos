import Synchronization

/// A task per callback can reorder events from different priorities.
/// Serialize submission, then run what waits on the main actor without
/// holding the lock. Even a nested run loop cannot start another drain.
///
/// A pass runs at least one job and starts no other once `share` has passed,
/// so input waits for this pass and at most one more, however many jobs wait.
/// A job runs its turn and that turn's layout, so both count. Jobs that share a
/// turn end it after the last of them, in `atEndOfPass`. The pass then stops
/// earlier by what the last such end took.
///
/// Every pass begins with a message to a port. The run loop serves one message
/// at a time, input's too, but runs a block between any two of them.
package final class MainActorFIFO: Sendable {
    package static let shared = MainActorFIFO()

    package typealias Job = @MainActor @Sendable () -> Void

    /// Half a frame at 60 Hz, in nanoseconds.
    package static let share: UInt64 = 8_000_000

    private struct Pending: Sendable {
        var jobs: [Job] = []
        var scheduled = false
    }
    private let pending = Mutex(Pending())
    private let now: @Sendable () -> UInt64

    /// The jobs taken from `pending`, and the next of them to run. A pass that
    /// stops early leaves the rest here, so no pass moves them.
    @MainActor private var batch: [Job?] = []
    @MainActor private var next = 0

    /// How many jobs have started, and ends of a pass.
    @MainActor package private(set) var started: UInt64 = 0
    @MainActor private var running = false
    @MainActor private var ends: [Job] = []
    @MainActor private var after: [Job] = []
    @MainActor private var idle: [Job] = []
    /// What the last end of a shared turn took, at most half of `share`.
    @MainActor private var reserve: UInt64 = 0

    package init(now: @escaping @Sendable () -> UInt64 = HostClock.now) {
        self.now = now
    }

    package func post(_ job: @escaping Job) {
        let schedule = pending.withLock { state in
            state.jobs.append(job)
            if state.scheduled { return false }
            state.scheduled = true
            return true
        }
        if schedule { MainActorHop.post { MainActorHop.nextPass { self.drain() } } }
    }

    /// Do `body` after the last job of the pass that runs now. Outside a pass
    /// there is none to wait for, and this returns false.
    @MainActor package func atEndOfPass(_ body: @escaping Job) -> Bool {
        guard running else { return false }
        ends.append(body)
        return true
    }

    /// Do `body` when the pass that runs now has ended, or else the next one,
    /// whatever its jobs are and however many wait behind it.
    @MainActor package func afterPass(_ body: @escaping Job) { after.append(body) }

    /// Whether no job waits and no pass runs. A thread that posted is heard here
    /// from then on, so nothing that it sent is still on its way.
    package var isIdle: Bool { pending.withLock { !$0.scheduled } }

    /// Do `body` once, when the queue is idle.
    @MainActor package func whenIdle(_ body: @escaping Job) {
        guard !isIdle else { return body() }
        idle.append(body)
    }

    @MainActor private func drain() {
        if next == batch.count {
            batch = pending.withLock { state in
                let jobs = state.jobs
                state.jobs = []
                return jobs
            }
            next = 0
        }
        let start = now()
        running = true
        repeat {
            guard next < batch.count, let job = batch[next] else { break }
            batch[next] = nil
            next += 1
            started += 1
            job()
        } while HostClock.elapsed(from: start, to: now()) < Self.share - (ends.isEmpty ? 0 : reserve)
        running = false
        started += 1
        if !ends.isEmpty {
            let ending = now(), bodies = ends
            ends = []
            for body in bodies { body() }
            reserve = min(HostClock.elapsed(from: ending, to: now()), Self.share / 2)
        }
        let bodies = after
        after = []
        for body in bodies { body() }
        // Callbacks posted by a job still run on a later pass.
        let left = next < batch.count
        let more = pending.withLock { state in
            state.scheduled = left || !state.jobs.isEmpty
            return state.scheduled
        }
        if more { return MainActorHop.nextPass { self.drain() } }
        let ready = idle
        idle = []
        for body in ready { body() }
    }
}
