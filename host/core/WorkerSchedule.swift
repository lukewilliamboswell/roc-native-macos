/// Decides which worker runs which job, and when a worker is started, stopped
/// or asked to release its prepared state (models/worker_pool.qnt). It starts
/// no thread and answers no request: each transition returns commands, and
/// `WorkPool` carries them out on the main thread.
///
/// The main thread pays for every transition, however many jobs wait. So no
/// transition looks through the jobs or the workers: each costs the same at
/// any size, or grows with the logarithm of the number waiting.
///
/// The limit is on workers that run or rest. A job that waits in a hosted
/// function is parked: its worker holds no thread and leaves its place to
/// another, so far more workers than the limit can be alive.
package struct WorkerSchedule {
    /// The id of the job's request. It is never used again, and a later job has
    /// a larger one.
    package typealias JobID = UInt64
    package typealias WorkerID = Int

    /// How a worker runs a job: over nothing, over a state it prepares first,
    /// or over the state it holds.
    package enum Mode: Hashable, Sendable {
        case work, prepare, ask

        package var name: String {
            switch self {
            case .work: return "work"
            case .prepare: return "prepare"
            case .ask: return "ask"
            }
        }
    }

    package enum Command: Hashable {
        case start(WorkerID)
        case run(JobID, on: WorkerID, Mode)
        case forget(WorkerID)
        case stop(WorkerID, job: JobID?)
    }

    /// Where a job was when it left the schedule.
    package enum Departure: Equatable { case waiting, running(WorkerID) }

    /// What an answer that reached the main thread is worth.
    package enum Verdict: Equatable {
        /// The page still wants it.
        case deliver
        /// Its job was cancelled, and was left to finish.
        case drop
        /// Its worker was stopped first.
        case stale
    }

    /// For a spec's `expect-workers` and ROC_TRACE.
    package struct Counts: Equatable {
        package var started = 0, answered = 0, lost = 0, stopped = 0, timedOut = 0, dropped = 0
        /// Workers let go because the pool was above its limit.
        var retired = 0
        /// Preparations that began.
        package var prepared = 0
    }

    /// Where a job is with its waits in hosted functions.
    enum Wait: Int64 {
        case never
        /// It does not count towards the limit.
        case parked
        /// It counts, because `waitingCap` jobs are parked already.
        case crowded
        case woken
    }

    /// The threads that a pool's workers share. Beyond the limit it has room
    /// for as many woken jobs, for a job that a run of resumes let start, and
    /// for one more, which stays free for a job that wakes (`mayStart`).
    package static func executors(limit: Int) -> Int { 2 * limit + 2 }
    /// The largest limit whose threads the runtime can start, which is
    /// `zl_max_threads` of them.
    package static let maxLimit = 31
    /// A job waits for a place after this many resumes at most.
    private static let resumesPerStart = 4

    private struct Job {
        let group: GroupID
        let finish: Bool
        /// When it is stopped. A cancelled job that finishes always has one.
        var deadline: UInt64?
        let lastEnd: UInt64
        /// The pumps before it was submitted. A later one left it waiting.
        let pumps: UInt64
        var worker: WorkerID?
        var waited = false
        var finishing = false
        var wait = Wait.never
        var previous: JobID?, next: JobID?
    }

    private struct Worker {
        var job: JobID?
        /// The preparation whose state it holds, or `plain`.
        var group = WorkerSchedule.plain
        var forgetting = false
        var previous: WorkerID?, next: WorkerID?
    }

    /// The waiting jobs that share a preparation, oldest first. The plain
    /// group has the jobs without one, and is never held.
    private struct Group {
        let key: PrepKey?
        var first: JobID?, last: JobID?
        var holder: WorkerID?
        /// The page released one of the key's files.
        var revoked = false
    }

    typealias GroupID = UInt64
    private static let plain: GroupID = 0

    /// Receives each transition by its name in the model, with its integers.
    /// An empty name gives the whole state.
    package typealias Record = (_ action: String, _ args: [Int64]) -> Void
    package var record: Record?
    private var steps: Int?

    /// The most workers at once. A spec sets it before the first job.
    package var limit: Int
    package private(set) var counts = Counts()
    private(set) var closed = false
    package private(set) var waiting = 0
    private(set) var pumps: UInt64 = 0

    private var jobs = Table<JobID, Job>()
    private var workers = Table<WorkerID, Worker>()
    private var groups = Table<GroupID, Group>()
    private var groupIDs: [PrepKey: GroupID] = [:]
    private var groupsOfToken: [UInt64: Set<GroupID>] = [:]
    private var nextGroup: GroupID = 1

    /// Workers that wait for a job and hold no state.
    private var idle: [WorkerID] = []
    /// Workers that wait and hold a state, in the order they became idle.
    private var firstHolder: WorkerID?, lastHolder: WorkerID?
    package private(set) var forgetting = 0
    /// Running jobs that have never waited, and those that are parked.
    private var fresh = 0, parked = 0
    /// Jobs that resumed since a job last started.
    private var resumes = 0
    /// Stopped workers that can still hold an executor.
    package private(set) var leaving = 0
    /// Whether a worker lets go of a state or is on its way out. A queued job can
    /// wait for either, so it may start soon although nothing runs.
    package var isChangingWorkers: Bool { !closed && (forgetting > 0 || leaving > 0) }
    /// The most jobs that can wait without counting towards the limit.
    let waitingCap: Int
    /// The first job of each group whose holder is idle. An entry goes stale
    /// as one in `ready` does.
    private var askable = EarliestFirst()
    /// The first job of each group no worker holds. An entry goes stale when
    /// that job leaves its place.
    private var ready = EarliestFirst()
    private var deadlines = EarliestFirst()

    package init(limit: Int, waitingCap: Int = 10_000) {
        self.limit = limit
        self.waitingCap = waitingCap
        groups[Self.plain] = Group(key: nil)
    }

    #if HOST_TEST
    /// The entries read so far. A test compares it at two numbers of waiting
    /// jobs, so a transition that looks through them all fails there.
    var reads: Int { jobs.meter.reads + workers.meter.reads + groups.meter.reads + ready.moves + askable.moves + deadlines.moves }
    #endif

    package var live: Int { workers.count }
    package var running: Int { jobs.count - waiting }
    /// Jobs that wait in a hosted function and count towards no limit.
    package var asleep: Int { parked }
    /// Whether it matters now that a job begins or ends a wait: a place can come
    /// free for a waiting job, and a woken job can take the pool above its limit
    /// while a worker has nothing to do.
    package var heedsWaits: Bool { waiting > 0 || workers.count > max(limit, running) }
    /// Whether a pump passed the job over before it got a worker.
    package func hasWaited(_ id: JobID) -> Bool {
        guard let job = jobs[id] else { return false }
        return job.worker == nil ? job.pumps < pumps : job.waited
    }
    /// Whether it waits in a hosted function.
    package func isAsleep(_ id: JobID) -> Bool {
        let wait = jobs[id]?.wait
        return wait == .parked || wait == .crowded
    }
    package func isFinishing(_ id: JobID) -> Bool { jobs[id]?.finishing == true }
    /// Whether the job has a place on a worker.
    package func isRunning(_ id: JobID) -> Bool { jobs[id].map { $0.worker != nil } ?? false }

    // MARK: Transitions

    /// A job to place at the next `pump`. `deadline` is its timeout, and
    /// `lastEnd` when it is stopped if it is cancelled and left to finish.
    package mutating func submit(_ id: JobID, key: PrepKey?, finish: Bool, deadline: UInt64? = nil, lastEnd: UInt64 = .max) {
        precondition(!closed && jobs[id] == nil)
        if record != nil, steps == nil { save() }
        let group = key.map { intern($0) } ?? Self.plain
        defer { note("submit", [Int64(id), Int64(group), finish ? 1 : 0]) }
        let last = groups[group]!.last
        jobs[id] = Job(group: group, finish: finish, deadline: deadline, lastEnd: lastEnd, pumps: pumps, previous: last)
        if let deadline { deadlines.insert(id, at: deadline) }
        waiting += 1
        groups[group]!.last = id
        if let last {
            jobs[last]!.next = id
        } else {
            groups[group]!.first = id
            offer(group)
        }
    }

    /// Hand waiting jobs to workers. A job whose state an idle worker holds
    /// goes there first. The others follow in order, each to an idle worker
    /// that holds nothing, to a new worker while there is room, or to the
    /// holder idle the longest. A job whose state a busy worker holds waits.
    package mutating func pump() -> [Command] {
        guard !closed else { return [] }
        var commands: [Command] = []
        while mayStart, let (group, id) = nextAskable() {
            askable.removeFirst()
            let holder = groups[group]!.holder!
            unlinkHolder(holder)
            place(id, on: holder, .ask, &commands)
        }
        while mayStart, let (group, id) = nextReady(), let worker = freeWorker(&commands) {
            ready.removeFirst()
            if group == Self.plain {
                place(id, on: worker, .work, &commands)
                offer(group)
            } else {
                abandon(workers[worker]!.group)
                workers[worker]!.group = group
                groups[group]!.holder = worker
                place(id, on: worker, .prepare, &commands)
            }
        }
        trim(&commands)
        pumps += 1
        note("pump", [])
        return commands
    }

    /// A worker's answer to `id`. `held` says whether it still holds a state.
    /// `failed` says that it holds only the error of the preparation that this job
    /// ran. The jobs that wait for it get that error, and a later one prepares again.
    package mutating func answered(_ id: JobID, by worker: WorkerID, held: Bool, lost: Bool, failed: Bool = false) -> (Verdict, [Command]) {
        guard !closed, workers[worker]?.job == id else { return (.stale, []) }
        if failed { giveUp(workers[worker]!.group) }
        let job = jobs.removeValue(forKey: id)!
        stopCounting(job)
        defer { note("answered", [Int64(id), Int64(worker), held ? 1 : 0, lost ? 1 : 0]) }
        trimDeadlines()
        if lost { counts.lost += 1 } else if !job.finishing { counts.answered += 1 }
        if job.finishing { counts.dropped += 1 }
        workers[worker]!.job = nil
        if !held {
            abandon(workers[worker]!.group)
            workers[worker]!.group = Self.plain
        }
        var commands: [Command] = []
        settle(worker, &commands)
        trim(&commands)
        return (job.finishing ? .drop : .deliver, commands)
    }

    /// The worker released its state.
    package mutating func forgot(_ worker: WorkerID) -> [Command] {
        guard !closed, workers[worker]?.forgetting == true else { return [] }
        workers[worker]!.forgetting = false
        forgetting -= 1
        idle.append(worker)
        var commands: [Command] = []
        trim(&commands)
        note("forgot", [Int64(worker)])
        return commands
    }

    /// `id` waits in a hosted function on `worker`, which holds no thread.
    package mutating func parked(_ id: JobID, on worker: WorkerID) {
        guard !closed, workers[worker]?.job == id else { return }
        if jobs[id]!.wait == .never { fresh -= 1 }
        jobs[id]!.wait = parked < waitingCap ? .parked : .crowded
        if jobs[id]!.wait == .parked { parked += 1 }
        note("parked", [Int64(id)])
    }

    /// Its wait ended, and it runs again whatever the limit.
    package mutating func resumed(_ id: JobID, on worker: WorkerID) -> [Command] {
        guard !closed, workers[worker]?.job == id else { return [] }
        if jobs[id]!.wait == .parked { parked -= 1 }
        jobs[id]!.wait = .woken
        resumes += 1
        var commands: [Command] = []
        trim(&commands)
        note("resumed", [Int64(id)])
        return commands
    }

    /// A worker that was stopped has ended, and holds no executor.
    package mutating func left() {
        guard !closed else { return }
        leaving -= 1
        note("left", [])
    }

    /// `CANCEL`. A running job that may finish keeps its worker.
    package mutating func cancel(_ id: JobID) -> (Departure, [Command])? {
        guard let job = jobs[id], !job.finishing else { return nil }
        defer { note("cancel", [Int64(id)]) }
        guard let worker = job.worker else {
            return (.waiting, remove(waiting: id))
        }
        guard job.finish else { return (.running(worker), [stop(worker)]) }
        jobs[id]!.finishing = true
        if job.deadline == nil {
            jobs[id]!.deadline = job.lastEnd
            deadlines.insert(id, at: job.lastEnd)
        }
        return (.running(worker), [])
    }

    /// The job's timeout. It is stopped even if it could finish.
    package mutating func timedOut(_ id: JobID) -> (Departure, [Command])? {
        guard let job = jobs[id], !job.finishing else { return nil }
        defer { note("timedOut", [Int64(id)]) }
        counts.timedOut += 1
        guard let worker = job.worker else {
            return (.waiting, remove(waiting: id))
        }
        return (.running(worker), [stop(worker)])
    }

    /// A cancelled job was still finishing at its deadline.
    package mutating func overran(_ id: JobID) -> (Departure, [Command])? {
        guard let job = jobs[id], job.finishing, let worker = job.worker else { return nil }
        defer { note("overran", [Int64(id)]) }
        return (.running(worker), [stop(worker)])
    }

    /// The page released these files. No state that was made from one stays,
    /// except to answer the jobs that are already here.
    package mutating func release(_ tokens: [UInt64]) -> [Command] {
        var commands: [Command] = []
        guard !closed else { return commands }
        for token in tokens {
            for group in groupsOfToken[token] ?? [] {
                groups[group]!.revoked = true
                commands += letGo(group)
                trim(&commands)
                note("release", [Int64(group)])
            }
        }
        return commands
    }

    /// The preparation of `group` failed. Its key is free for a later job, and
    /// what its worker holds goes once the jobs that wait now are answered.
    private mutating func giveUp(_ group: GroupID) {
        guard let found = groups[group], let key = found.key, !found.revoked else { return }
        freeKey(key, of: group)
        groups[group]!.revoked = true
        note("release", [Int64(group)])
    }

    /// Stop every worker and drop every job.
    package mutating func teardown() -> [Command] {
        guard !closed else { return [] }
        let commands = workers.map { Command.stop($0.key, job: $0.value.job) }
        note("teardown", [])
        let last = counts
        self = WorkerSchedule(limit: limit, waitingCap: waitingCap)
        counts = last
        closed = true
        return commands
    }

    // MARK: Deadlines

    /// When `due` next has a job.
    package var nextDeadline: UInt64? { deadlines.first?.key }

    /// The job with the earliest deadline, once that has passed. The caller
    /// ends it with `timedOut` or `overran` before it asks again.
    package func due(at now: UInt64) -> JobID? {
        guard let first = deadlines.first, first.key <= now else { return nil }
        return first.value
    }

    /// Keep a live entry in front, so no timer is set for a job that has gone.
    private mutating func trimDeadlines() {
        while let first = deadlines.first, jobs[first.value]?.deadline != first.key { deadlines.removeFirst() }
        if deadlines.count > 2 * jobs.count + 64 { deadlines.keep { jobs[$0.value]?.deadline == $0.key } }
    }

    // MARK: Workers

    /// The workers that count towards the limit.
    private var active: Int { workers.count - parked }

    /// Whether the executors have room for one more job. Those that compute
    /// from their start, and workers on their way out, never take the last
    /// one, so a job that wakes does not wait for them. After some resumes a
    /// job starts above the limit too, or woken jobs could keep the pool full
    /// for good.
    private var mayStart: Bool {
        fresh + leaving < Self.executors(limit: limit) - 1
            && (running - parked < limit || resumes >= Self.resumesPerStart)
    }

    private mutating func freeWorker(_ commands: inout [Command]) -> WorkerID? {
        if let worker = idle.popLast() { return worker }
        if active >= limit {
            // One that is letting go is free soon. Do not replace another's state.
            if forgetting > 0 { return nil }
            if let worker = firstHolder {
                unlinkHolder(worker)
                return worker
            }
        }
        counts.started += 1
        workers[counts.started] = Worker()
        commands.append(.start(counts.started))
        return counts.started
    }

    /// Woken jobs took the pool above its limit. Let a worker go that has no
    /// job, unless a job waits for the state it holds.
    private mutating func trim(_ commands: inout [Command]) {
        while active > limit {
            let worker: WorkerID
            if let last = idle.popLast() {
                worker = last
            } else if let first = firstHolder, groups[workers[first]!.group]!.first == nil {
                unlinkHolder(first)
                worker = first
            } else {
                return
            }
            let gone = workers.removeValue(forKey: worker)!
            abandon(gone.group)
            counts.retired += 1
            leaving += 1
            commands.append(.stop(worker, job: nil))
        }
    }

    /// A running job left the pool.
    private mutating func stopCounting(_ job: Job) {
        switch job.wait {
        case .never: fresh -= 1
        case .parked: parked -= 1
        case .crowded, .woken: break
        }
    }

    private mutating func place(_ id: JobID, on worker: WorkerID, _ mode: Mode, _ commands: inout [Command]) {
        unlink(id)
        jobs[id]!.waited = jobs[id]!.pumps < pumps
        jobs[id]!.worker = worker
        workers[worker]!.job = id
        if mode == .prepare { counts.prepared += 1 }
        fresh += 1
        resumes = 0
        commands.append(.run(id, on: worker, mode))
    }

    /// The worker has no job. Keep what it holds, unless the page let go.
    private mutating func settle(_ worker: WorkerID, _ commands: inout [Command]) {
        let id = workers[worker]!.group
        guard id != Self.plain, let group = groups[id] else { return idle.append(worker) }
        if group.revoked, group.first == nil { return evict(worker, &commands) }
        workers[worker]!.previous = lastHolder
        if let lastHolder { workers[lastHolder]!.next = worker } else { firstHolder = worker }
        lastHolder = worker
        offer(id)
    }

    /// Ask an idle holder to release a state whose file the page released,
    /// once no job waits for it.
    private mutating func letGo(_ id: GroupID) -> [Command] {
        guard let group = groups[id], group.revoked, group.first == nil,
              let holder = group.holder, workers[holder]!.job == nil else { return [] }
        var commands: [Command] = []
        unlinkHolder(holder)
        evict(holder, &commands)
        return commands
    }

    private mutating func evict(_ worker: WorkerID, _ commands: inout [Command]) {
        abandon(workers[worker]!.group)
        workers[worker]!.group = Self.plain
        workers[worker]!.forgetting = true
        forgetting += 1
        commands.append(.forget(worker))
    }

    private mutating func stop(_ worker: WorkerID) -> Command {
        let gone = workers.removeValue(forKey: worker)!
        stopCounting(jobs.removeValue(forKey: gone.job!)!)
        trimDeadlines()
        counts.stopped += 1
        leaving += 1
        abandon(gone.group)
        return .stop(worker, job: gone.job)
    }

    private mutating func unlinkHolder(_ worker: WorkerID) {
        let (previous, next) = (workers[worker]!.previous, workers[worker]!.next)
        if let previous { workers[previous]!.next = next } else { firstHolder = next }
        if let next { workers[next]!.previous = previous } else { lastHolder = previous }
        workers[worker]!.previous = nil
        workers[worker]!.next = nil
    }

    // MARK: Groups

    private mutating func intern(_ key: PrepKey) -> GroupID {
        if let id = groupIDs[key] { return id }
        let id = nextGroup
        nextGroup += 1
        groupIDs[key] = id
        groups[id] = Group(key: key)
        for token in key.tokens { groupsOfToken[token, default: []].insert(id) }
        return id
    }

    /// The holder has gone or no longer has the state. Another worker can
    /// prepare it, if a job still waits for it.
    private mutating func abandon(_ id: GroupID) {
        guard id != Self.plain else { return }
        groups[id]!.holder = nil
        offer(id)
        collect(id)
    }

    /// A failed preparation gives its key up early, and another group can have it by now.
    private mutating func freeKey(_ key: PrepKey, of id: GroupID) {
        if groupIDs[key] == id { groupIDs.removeValue(forKey: key) }
    }

    /// Drop a group that has no waiting job and no holder.
    private mutating func collect(_ id: GroupID) {
        guard let group = groups[id], let key = group.key, group.first == nil, group.holder == nil else { return }
        _ = groups.removeValue(forKey: id)
        freeKey(key, of: id)
        for token in key.tokens {
            groupsOfToken[token]?.remove(id)
            if groupsOfToken[token]?.isEmpty == true { groupsOfToken.removeValue(forKey: token) }
        }
    }

    /// Let the next pump see the group's first job.
    private mutating func offer(_ id: GroupID) {
        guard let group = groups[id], let first = group.first else { return }
        if let holder = group.holder {
            if workers[holder]!.job == nil { askable.insert(id, at: first) }
        } else {
            ready.insert(id, at: first)
        }
    }

    private func isReady(_ entry: (key: UInt64, value: GroupID)) -> Bool {
        groups[entry.value]?.first == entry.key && groups[entry.value]?.holder == nil
    }

    private func isAskable(_ entry: (key: UInt64, value: GroupID)) -> Bool {
        guard let group = groups[entry.value], group.first == entry.key, let holder = group.holder else { return false }
        return workers[holder]!.job == nil
    }

    private mutating func nextAskable() -> (GroupID, JobID)? {
        while let first = askable.first {
            if isAskable(first) { return (first.value, first.key) }
            askable.removeFirst()
        }
        return nil
    }

    private mutating func nextReady() -> (GroupID, JobID)? {
        while let first = ready.first {
            if isReady(first) { return (first.value, first.key) }
            ready.removeFirst()
        }
        return nil
    }

    private mutating func remove(waiting id: JobID) -> [Command] {
        let group = jobs[id]!.group
        let wasFirst = groups[group]!.first == id
        unlink(id)
        _ = jobs.removeValue(forKey: id)
        trimDeadlines()
        if wasFirst { offer(group) }
        // The last job that kept a released state is gone.
        var commands = letGo(group)
        collect(group)
        trim(&commands)
        if ready.count > 2 * groups.count + 64 { ready.keep(isReady) }
        if askable.count > 2 * groups.count + 64 { askable.keep(isAskable) }
        return commands
    }

    private mutating func unlink(_ id: JobID) {
        let job = jobs[id]!
        if let previous = job.previous { jobs[previous]!.next = job.next } else { groups[job.group]!.first = job.next }
        if let next = job.next { jobs[next]!.previous = job.previous } else { groups[job.group]!.last = job.previous }
        jobs[id]!.previous = nil
        jobs[id]!.next = nil
        waiting -= 1
    }
}

// MARK: - The state, for the model and its tests

extension WorkerSchedule {
    struct View: Equatable {
        struct Job: Equatable { let id: JobID, group: GroupID, finish: Bool, finishing: Bool, worker: WorkerID?, wait: Wait }
        struct Worker: Equatable { let id: WorkerID, job: JobID?, group: GroupID, forgetting: Bool }
        /// In order of id, so those without a worker are the queue.
        let jobs: [Job]
        let workers: [Worker]
        let idle: [WorkerID]
        let holders: [WorkerID]
        let revoked: [GroupID]
        let resumes: Int
    }

    /// Reads every job and worker, so a capture takes one now and then.
    var view: View {
        var holders: [WorkerID] = []
        var next = firstHolder
        while let worker = next {
            holders.append(worker)
            next = workers[worker]!.next
        }
        return View(
            jobs: jobs.sorted { $0.key < $1.key }.map { .init(id: $0.key, group: $0.value.group, finish: $0.value.finish, finishing: $0.value.finishing, worker: $0.value.worker, wait: $0.value.wait) },
            workers: workers.sorted { $0.key < $1.key }.map { .init(id: $0.key, job: $0.value.job, group: $0.value.group, forgetting: $0.value.forgetting) },
            idle: idle, holders: holders,
            revoked: groups.filter { $0.value.revoked }.map(\.key).sorted(), resumes: resumes)
    }

    func key(of group: GroupID) -> PrepKey? { groups[group]?.key }

    /// The caller has made the transition and not yet published it.
    private mutating func note(_ action: String, _ args: @autoclosure () -> [Int64]) {
        guard let record, steps != nil else { return }
        record(action, args())
        steps! += 1
        if steps == 64 { save() }
    }

    /// The head of a snapshot, in the order that the capture's model reads.
    static func totals(limit: Int, counts: Counts, resumes: Int, leaving: Int) -> [Int64] {
        [limit, counts.started, counts.answered, counts.lost, counts.stopped, counts.timedOut,
         counts.dropped, counts.retired, resumes, leaving].map(Int64.init)
    }

    private mutating func save() {
        let view = view
        var state = Self.totals(limit: limit, counts: counts, resumes: resumes, leaving: leaving)
        state.append(Int64(view.jobs.count))
        for job in view.jobs {
            state += [Int64(job.id), Int64(job.group), job.finish ? 1 : 0, job.finishing ? 1 : 0, Int64(job.worker ?? 0),
                      job.wait.rawValue]
        }
        state.append(Int64(view.workers.count))
        for worker in view.workers {
            state += [Int64(worker.id), Int64(worker.job ?? 0), Int64(worker.group), worker.forgetting ? 1 : 0]
        }
        for list in [view.idle.map(Int64.init), view.holders.map(Int64.init), view.revoked.map(Int64.init)] {
            state.append(Int64(list.count))
            state += list
        }
        record?("", state)
        steps = 0
    }
}

#if HOST_TEST
private final class Meter { var reads = 0 }

/// A dictionary that counts the entries it gives out.
private struct Table<Key: Hashable, Value>: Sequence {
    private var entries: [Key: Value] = [:]
    let meter = Meter()

    var count: Int { entries.count }

    subscript(key: Key) -> Value? {
        get {
            meter.reads += 1
            return entries[key]
        }
        _modify {
            meter.reads += 1
            yield &entries[key]
        }
    }

    mutating func removeValue(forKey key: Key) -> Value? {
        meter.reads += 1
        return entries.removeValue(forKey: key)
    }

    func makeIterator() -> [Key: Value].Iterator {
        meter.reads += entries.count
        return entries.makeIterator()
    }
}
#else
private typealias Table = Dictionary
#endif

/// A binary heap, the smallest key first. Its owner decides which entries
/// have gone stale.
struct EarliestFirst {
    typealias Entry = (key: UInt64, value: UInt64)
    private var entries: [Entry] = []
    #if HOST_TEST
    private(set) var moves = 0
    #endif

    var count: Int { entries.count }
    var first: Entry? { entries.first }

    mutating func insert(_ value: UInt64, at key: UInt64) {
        entries.append((key, value))
        var child = entries.count - 1
        while child > 0, entries[child].key < entries[(child - 1) / 2].key {
            entries.swapAt(child, (child - 1) / 2)
            moved(1)
            child = (child - 1) / 2
        }
    }

    @inline(__always)
    private mutating func moved(_ steps: Int) {
        #if HOST_TEST
        moves += steps
        #endif
    }

    mutating func removeFirst() {
        guard let last = entries.popLast(), !entries.isEmpty else { return }
        entries[0] = last
        sink(0)
    }

    mutating func keep(_ wanted: (Entry) -> Bool) {
        moved(entries.count)
        entries = entries.filter(wanted)
        for parent in (0..<(entries.count / 2)).reversed() { sink(parent) }
    }

    private mutating func sink(_ start: Int) {
        var parent = start
        while true {
            var least = parent
            for child in [2 * parent + 1, 2 * parent + 2] where child < entries.count && entries[child].key < entries[least].key {
                least = child
            }
            if least == parent { return }
            entries.swapAt(parent, least)
            moved(1)
            parent = least
        }
    }
}
