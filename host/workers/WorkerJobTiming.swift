import Synchronization

/// The worker publishes timestamps outside the guarded frames. The main
/// thread records them at completion, or snapshots them at host teardown.
final class WorkerJobTiming: Sendable {
    let token: ObservedEffect
    let task: String
    let queued: Int64
    @MainActor var started: Int64?
    @MainActor var waited = false
    private let ended = Atomic<Int64>(-1)

    let forget: GuardedCall
    let prepare: GuardedCall
    let work: GuardedCall

    init(_ token: ObservedEffect, task: String) {
        self.token = token
        self.task = task
        queued = token.now()
        forget = GuardedCall(token)
        prepare = GuardedCall(token)
        work = GuardedCall(token)
    }

    func markEnded() { ended.store(token.now(), ordering: .releasing) }

    @MainActor
    func record(thread: Int64, outcome: ObserveOutcome, cutoff: Int64? = nil) {
        let cutoff = cutoff ?? token.now()
        let actualEnd = ended.load(ordering: .acquiring)
        let end = actualEnd >= 0 ? min(actualEnd, cutoff) : cutoff
        let start = started ?? end
        var run: Int64 = 0
        if thread != 0 {
            for call in [forget, prepare, work] {
                if let (lower, upper) = call.interval(until: end) {
                    token.span(.roc, thread: thread, start: lower, end: upper)
                    run += upper - lower
                }
            }
        }
        // A job cancelled while queued or before its worker registers has
        // no recorded worker thread; its terminal event belongs to the UI.
        token.workerJob(thread: thread == 0 ? token.session.ui : thread, task: task,
                        queued: queued, started: start, ended: end, waited: waited, run: run, outcome: outcome)
    }

    final class GuardedCall: Sendable {
        private let token: ObservedEffect
        private let started = Atomic<Int64>(-1)
        private let ended = Atomic<Int64>(-1)

        init(_ token: ObservedEffect) { self.token = token }

        func begin() { started.store(token.now(), ordering: .releasing) }
        func end() { ended.store(token.now(), ordering: .releasing) }

        fileprivate func interval(until limit: Int64) -> (Int64, Int64)? {
            let start = started.load(ordering: .acquiring)
            guard start >= 0, start <= limit else { return nil }
            let end = ended.load(ordering: .acquiring)
            return (start, end >= 0 ? min(end, limit) : limit)
        }
    }
}
