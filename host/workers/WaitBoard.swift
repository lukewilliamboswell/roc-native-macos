import HostCore
import Synchronization

/// Which jobs wait, for the main thread. A job that waits often changes this
/// far faster than the main thread needs to know. So a job has one entry
/// however often it waits, and all entries share one message.
final class WaitBoard: Sendable {
    struct Change {
        let job: WorkerSchedule.JobID
        let worker: WorkerSchedule.WorkerID
        /// Where the job is now.
        var parked: Bool
        /// It has parked and resumed since the main thread last looked.
        var turned = false
        /// It only looked again for what other work frees, and did not find it.
        var onlyLooked: Bool
    }

    private struct State {
        var changes: [Change] = []
        var places: [WorkerSchedule.JobID: Int] = [:]
        var messages = 0
    }
    private let state = Mutex(State())
    /// How many jobs wait for work that no clock and no other job ends, such as
    /// that of the disk. A job counts until it has gone on and taken the answer.
    private let elsewhere = Atomic(0)

    func waitsElsewhere(_ waits: Bool) { elsewhere.add(waits ? 1 : -1, ordering: .sequentiallyConsistent) }

    /// Look at this before `isTaken`: a job that has just gone on is in the changes.
    var noneElsewhere: Bool { elsewhere.load(ordering: .sequentiallyConsistent) == 0 }

    /// Whether the caller must tell the main thread to take the changes.
    @inline(never)
    func note(_ job: WorkerSchedule.JobID, on worker: WorkerSchedule.WorkerID, parked: Bool, looks: Bool = false) -> Bool {
        state.withLock { state in
            if let place = state.places[job] {
                state.changes[place].parked = parked
                state.changes[place].turned = true
                if !looks { state.changes[place].onlyLooked = false }
                return false
            }
            state.places[job] = state.changes.count
            state.changes.append(Change(job: job, worker: worker, parked: parked, onlyLooked: looks))
            guard state.changes.count == 1 else { return false }
            state.messages += 1
            return true
        }
    }

    func take() -> [Change] {
        state.withLock { state in
            defer { (state.changes, state.places) = ([], [:]) }
            return state.changes
        }
    }

    /// Whether the main thread knows where every job is.
    var isTaken: Bool { state.withLock { $0.changes.isEmpty } }

    #if HOST_TEST
    /// The messages that the main thread was sent.
    var messages: Int { state.withLock { $0.messages } }
    #endif
}
