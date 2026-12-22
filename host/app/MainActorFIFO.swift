import Synchronization

/// A task per callback can reorder events from different priorities.
/// Serialize submission, then run a batch on the main actor without
/// holding the lock. Even a nested run loop cannot start another drain.
package final class MainActorFIFO: Sendable {
    package static let shared = MainActorFIFO()

    package typealias Job = @MainActor @Sendable () -> Void

    private struct Pending: Sendable {
        var jobs: [Job] = []
        var scheduled = false
    }
    private let pending = Mutex(Pending())

    package func post(_ job: @escaping Job) {
        let schedule = pending.withLock { state in
            state.jobs.append(job)
            if state.scheduled { return false }
            state.scheduled = true
            return true
        }
        if schedule { scheduleDrain() }
    }

    private func scheduleDrain() {
        MainActorHop.post { self.drain() }
    }

    @MainActor private func drain() {
        let batch = pending.withLock { state in
            let jobs = state.jobs
            state.jobs = []
            return jobs
        }
        for job in batch { job() }
        // Callbacks posted by a job still run on a later turn.
        let more = pending.withLock { state in
            state.scheduled = !state.jobs.isEmpty
            return state.scheduled
        }
        if more { scheduleDrain() }
    }
}
