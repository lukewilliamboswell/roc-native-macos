import HostCore
import Synchronization

/// Which jobs wait, which streams have updates and which jobs say how far they
/// have come, for the main thread. A job
/// changes this far faster than the main thread needs to know. So a job has one
/// entry however often it waits, and all that is here shares one message. While
/// no wait can change what the main thread does a wait sends none, and the main
/// thread takes the changes before it next looks at the schedule.
final class WaitBoard: Sendable {
    struct Change {
        let job: WorkerSchedule.JobID
        let worker: WorkerSchedule.WorkerID
        /// Where the job is now.
        var parked: Bool
        /// It has parked and resumed since the main thread last looked.
        var turned = false
        /// It waits between two looks for what other work frees.
        var looks: Bool
        /// It only looked again for what other work frees, and did not find it.
        var onlyLooked: Bool
    }

    /// The streams with updates and the jobs with a report of progress, in the
    /// order in which they had their first.
    struct News {
        var updated: [WorkerSchedule.JobID] = []
        var reported: [WorkerSchedule.JobID] = []
    }

    private struct State {
        var changes: [Change] = []
        var places: [WorkerSchedule.JobID: Int] = [:]
        var news = News()
        var listens = true
        /// A message is on its way. Whatever comes before it arrives needs no other.
        var isTold = false
        var messages = 0
    }
    private let state = Mutex(State())
    /// How many jobs wait for work that no clock and no other job ends, such as
    /// that of the disk. A job counts until it has gone on and taken the answer.
    /// Its wait is on the board too, and matters as any other does.
    private let elsewhere = Atomic(0)

    func waitsElsewhere(_ waits: Bool) { elsewhere.add(waits ? 1 : -1, ordering: .sequentiallyConsistent) }

    /// Look at this before `take`: a job that has just gone on is in the changes.
    var noneElsewhere: Bool { elsewhere.load(ordering: .sequentiallyConsistent) == 0 }

    /// Whether the caller must tell the main thread to take the changes.
    @inline(never)
    func note(_ job: WorkerSchedule.JobID, on worker: WorkerSchedule.WorkerID, parked: Bool, looks: Bool = false) -> Bool {
        state.withLock { state in
            if let place = state.places[job] {
                state.changes[place].parked = parked
                state.changes[place].turned = true
                state.changes[place].looks = parked && looks
                if !looks { state.changes[place].onlyLooked = false }
                return false
            }
            state.places[job] = state.changes.count
            state.changes.append(Change(job: job, worker: worker, parked: parked, looks: parked && looks, onlyLooked: looks))
            return state.listens && tell(&state)
        }
    }

    private func tell(_ state: inout State) -> Bool {
        if state.isTold { return false }
        state.isTold = true
        state.messages += 1
        return true
    }

    /// Whether the main thread has yet to hear a message about this. A job
    /// changes the board before it posts, so the main thread's queue may not have
    /// the message yet.
    var isMessageOnItsWay: Bool { state.withLock { $0.isTold } }

    /// The stream of `job` has an update to take, and had none before. The answer
    /// is that of `note`.
    @inline(never)
    func noteUpdates(of job: WorkerSchedule.JobID) -> Bool {
        state.withLock { state in
            state.news.updated.append(job)
            return tell(&state)
        }
    }

    /// The same for a report of how far `job` has come. The caller holds no lock.
    @inline(never)
    func noteReport(of job: WorkerSchedule.JobID) -> Bool {
        state.withLock { state in
            state.news.reported.append(job)
            return tell(&state)
        }
    }

    /// What jobs sent. `arrives` says that the message brought the caller here.
    func takeNews(arrives: Bool) -> News {
        state.withLock { state in
            if arrives { state.isTold = false }
            defer { state.news = News() }
            return state.news
        }
    }

    /// Give all changes to `apply`, and then listen if `matters` says so. A change
    /// can come while the caller applies those before it. When waits did not matter
    /// until now, nobody was told of it, so it is applied here too.
    @discardableResult
    func heed(_ apply: (Change) -> Void, matters: () -> Bool) -> [Change] {
        var changes: [Change] = []
        repeat {
            let taken = take()
            for change in taken { apply(change) }
            changes += taken
        } while listen(matters())
        return changes
    }

    private func take() -> [Change] {
        state.withLock { state in
            defer { (state.changes, state.places) = ([], [:]) }
            return state.changes
        }
    }

    /// Whether the next change sends a message. The answer is true when changes
    /// matter now that came while none did, and nobody was told of them.
    @discardableResult
    func listen(_ listens: Bool) -> Bool {
        state.withLock { state in
            defer { state.listens = listens }
            return listens && !state.listens && !state.isTold && !state.changes.isEmpty
        }
    }

    #if HOST_TEST
    var isEmpty: Bool { state.withLock { $0.changes.isEmpty } }
    var updated: [WorkerSchedule.JobID] { state.withLock { $0.news.updated } }
    /// The messages that the main thread was sent.
    var messages: Int { state.withLock { $0.messages } }
    #endif
}
