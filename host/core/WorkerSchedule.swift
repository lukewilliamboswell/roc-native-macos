/// Decides which worker runs which job, and when a worker is started, stopped
/// or asked to release its prepared state (models/worker_pool.qnt). It starts
/// no thread and answers no request: each transition returns commands, and
/// `WorkPool` carries them out on the main thread.
///
/// The main thread pays for every transition, however many jobs wait. So no
/// transition looks through the jobs or the workers: each costs the same at
/// any size, or grows with the logarithm of the number waiting. A start looks at
/// each task of the app once.
///
/// The limit is on workers that run or rest. A job that waits in a hosted
/// function is parked: its worker holds no thread and leaves its place to
/// another. So does one that has computed past its slice. So far more workers
/// than the limit can be alive.
///
/// No start takes the jobs of one task that have begun and are not parked above the
/// limit. So what they hold in memory does not grow with the queue, and a job of
/// another task passes those that wait for that.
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

    /// An order carries the number of the run that begins with it.
    package enum Command: Hashable {
        case start(WorkerID)
        case run(JobID, on: WorkerID, Mode, turn: UInt64)
        case forget(WorkerID, turn: UInt64)
        case stop(WorkerID, job: JobID?)
    }

    /// What a worker's coroutine or the timer thread says of a run. The end of a
    /// wait begins the next one.
    package struct Note: Hashable, Sendable {
        package enum Place: Int, Sendable { case resumed, past, parked }
        package let at: Place
        package let turn: UInt64

        package init(_ at: Place, turn: UInt64) {
            self.at = at
            self.turn = turn
        }

        /// The end of a run's slice comes after its start and before its wait,
        /// whichever is said first.
        package func isNewer(than other: Note) -> Bool { (turn, at.rawValue) > (other.turn, other.at.rawValue) }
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

    /// Where a worker is with what it was ordered to do.
    enum Wait: Int64 {
        /// It is in the first slice since its order.
        case never
        /// It waits in a hosted function, and does not count towards the limit.
        case parked
        /// It counts, because `waitingCap` jobs are parked already.
        case crowded
        case woken
        /// It computed past its slice, and does not count towards the limit.
        case past
    }

    /// The largest limit whose threads the runtime can start (`zl_start`).
    package static let maxLimit = 31

    private struct Job {
        let task: TaskID
        var group: GroupID
        /// It goes before those that do not, whoever was asked for earlier.
        var isFirst = false
        let finish: Bool
        /// When it is stopped. A cancelled job that finishes always has one.
        var deadline: UInt64?
        let lastEnd: UInt64
        /// The pumps before it was submitted. A later one left it waiting.
        let pumps: UInt64
        var worker: WorkerID?
        var waited = false
        var finishing = false
        var previous: JobID?, next: JobID?
    }

    private struct Worker {
        var job: JobID?
        /// Those of its job, or of its last one.
        var task: TaskID = 0, isFirst = false
        /// The preparation whose state it holds, or `plain`.
        var group = WorkerSchedule.plain
        var forgetting = false
        var wait = Wait.never
        /// The number of its run.
        var turn: UInt64 = 0
        /// Its place among the workers that rest and hold a state.
        var restsSince: UInt64?
    }

    /// The waiting jobs of one task in a group, oldest first.
    private struct Line {
        var first: JobID, last: JobID
        /// The entry that its task has for it in `askable` and in `ready`, so that it
        /// gets no second one, however often its state comes free.
        var askable: UInt64?, ready: UInt64?
    }

    /// The waiting jobs that share a preparation. The plain group has the jobs
    /// without one, and is never held.
    private struct Group {
        let key: PrepKey?
        var lines: [TaskID: Line] = [:]
        var isWanted: Bool { !lines.isEmpty }
        var holder: WorkerID?
        /// The page released one of the key's files, or the state is one of `ownGroups`.
        var revoked = false
        /// For jobs that go first, whatever became of the worker that others wait for.
        var isOwn = false
    }

    /// What the app registered under one name. There are as many as it registers.
    private struct NamedTask {
        let name: String
        /// Its first job in each group whose holder is idle. An entry goes stale
        /// as one in `ready` does.
        var askable = EarliestFirst()
        /// Its first job in each group no worker holds. An entry goes stale when
        /// that job leaves its place.
        var ready = EarliestFirst()
        /// Its jobs that have begun and are not parked, and those of them that go first.
        var begun = 0, begunFirst = 0
    }
    typealias TaskID = Int
    private var tasks: [NamedTask] = []
    private var taskIDs: [String: TaskID] = [:]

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
    /// Where jobs wait that go first: without a preparation, and for a state of their own.
    private var firstPlain: GroupID?
    private var ownGroups: [PrepKey: GroupID] = [:]

    /// Workers that wait for a job and hold no state.
    private var idle: [WorkerID] = []
    /// Workers that rest and hold a state which no job waits for, by `restsSince`.
    /// An entry goes stale when a job comes for the state or the worker goes on.
    private var unwanted = EarliestFirst()
    private var nextRest: UInt64 = 1
    package private(set) var forgetting = 0
    /// The jobs in their first slice since they started, those that have waited and
    /// run, and those that are parked.
    private var fresh = 0, woken = 0, parked = 0
    /// Workers that let go of a state in their first slice, and those past theirs.
    private var lettingGo = 0, past = 0
    /// Stopped workers that can still hold an executor.
    package private(set) var leaving = 0
    /// Whether a worker lets go of a state or is on its way out. A queued job can
    /// wait for either, so it may start soon although nothing runs.
    package var isChangingWorkers: Bool { !closed && (forgetting > 0 || leaving > 0) }
    /// The most jobs that can wait without counting towards the limit.
    let waitingCap: Int
    /// Whether a job gives way after its slice in this program.
    let slices: Bool
    private var deadlines = EarliestFirst()

    package init(limit: Int, slices: Bool, waitingCap: Int = 10_000) {
        self.limit = limit
        self.slices = slices
        self.waitingCap = waitingCap
        groups[Self.plain] = Group(key: nil)
    }

    #if HOST_TEST
    /// The entries read so far. A test compares it at two numbers of waiting
    /// jobs, so a transition that looks through them all fails there.
    var reads: Int { jobs.meter.reads + workers.meter.reads + groups.meter.reads + tasks.reduce(0) { $0 + $1.ready.moves + $1.askable.moves } + unwanted.moves + deadlines.moves }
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
        guard let worker = jobs[id]?.worker else { return false }
        let wait = workers[worker]?.wait
        return wait == .parked || wait == .crowded
    }
    /// The job of a worker that has one.
    package func job(on worker: WorkerID) -> JobID? { workers[worker]?.job }
    package func isFinishing(_ id: JobID) -> Bool { jobs[id]?.finishing == true }
    package func worker(of id: JobID) -> WorkerID? { jobs[id]?.worker }
    /// Whether the job has a place on a worker.
    package func isRunning(_ id: JobID) -> Bool { jobs[id].map { $0.worker != nil } ?? false }

    // MARK: Transitions

    /// A job to place at the next `pump`. `deadline` is its timeout, and
    /// `lastEnd` when it is stopped if it is cancelled and left to finish.
    package mutating func submit(_ id: JobID, task name: String, key: PrepKey?, finish: Bool, deadline: UInt64? = nil, lastEnd: UInt64 = .max) {
        precondition(!closed && jobs[id] == nil)
        if record != nil, steps == nil { save() }
        let group = key.map { intern($0) } ?? Self.plain, task = intern(name)
        defer { note("submit", [Int64(id), Int64(task), Int64(group), finish ? 1 : 0]) }
        jobs[id] = Job(task: task, group: group, finish: finish, deadline: deadline, lastEnd: lastEnd, pumps: pumps)
        if let deadline { deadlines.insert(id, at: deadline) }
        queue(id)
    }

    /// The job goes before all that were not told so. One that waits for a state on a
    /// busy worker gets a state of its own, because that worker's job may never end.
    package mutating func goFirst(_ id: JobID) -> [Command] {
        guard !closed, let job = jobs[id], !job.isFirst else { return [] }
        jobs[id]!.isFirst = true
        let old = job.group, new = job.worker == nil ? firstGroup(of: old) : old, number = recorded(new)
        defer { note("goFirst", [Int64(id), number]) }
        if let worker = job.worker {
            change(worker) { $0.isFirst = true }
            return []
        }
        let wasFirst = unlink(id)
        jobs[id]!.group = new
        queue(id)
        return leftGroup(old, job.task, wasFirst: wasFirst)
    }

    /// A job that waited is no longer in the group.
    private mutating func leftGroup(_ id: GroupID, _ task: TaskID, wasFirst: Bool) -> [Command] {
        if wasFirst { offer(id, task) }
        // It can be the last that kept a released state, or that wanted one.
        var commands = letGo(id)
        if let holder = groups[id]?.holder { noteUnwanted(holder) }
        collect(id)
        trim(&commands)
        // Swap each heap out while filtering so `self` stays uniquely referenced.
        if tasks[task].ready.count > 2 * groups.count + 64 {
            var ready = EarliestFirst()
            swap(&tasks[task].ready, &ready)
            let dropped = ready.keep { isReady($0, task) }
            swap(&tasks[task].ready, &ready)
            for entry in dropped { forgetReady(entry, task) }
        }
        if tasks[task].askable.count > 2 * groups.count + 64 {
            var askable = EarliestFirst()
            swap(&tasks[task].askable, &askable)
            let dropped = askable.keep { isAskable($0, task) }
            swap(&tasks[task].askable, &askable)
            for entry in dropped { forgetAskable(entry, task) }
        }
        return commands
    }

    private mutating func firstGroup(of id: GroupID) -> GroupID {
        let key = groups[id]!.key
        if let found = key.map({ ownGroups[$0] }) ?? firstPlain { return found }
        let new = nextGroup
        nextGroup += 1
        groups[new] = Group(key: key, revoked: key != nil, isOwn: true)
        if let key { ownGroups[key] = new } else { firstPlain = new }
        return new
    }

    private mutating func freeOwn(_ key: PrepKey, of group: GroupID) {
        if ownGroups[key] == group { ownGroups.removeValue(forKey: key) }
    }

    /// Put a job that waits in its line, in the order of the requests. That is at the
    /// end, but for a job that goes first after a later one did.
    private mutating func queue(_ id: JobID) {
        let group = jobs[id]!.group, task = jobs[id]!.task
        var line = groups[group]!.lines[task] ?? Line(first: id, last: id)
        var previous = groups[group]!.lines[task]?.last, next: JobID?
        while let later = previous, later > id { (previous, next) = (jobs[later]!.previous, later) }
        jobs[id]!.previous = previous
        jobs[id]!.next = next
        waiting += 1
        if let next { jobs[next]!.previous = id } else { line.last = id }
        if let previous { jobs[previous]!.next = id } else { line.first = id }
        groups[group]!.lines[task] = line
        if previous == nil { offer(group, task) }
    }

    /// The order in which jobs start.
    private func rank(_ id: JobID) -> UInt64 { jobs[id]?.isFirst == true ? id : id | 1 << 63 }

    /// Its number in the recording, where every job without a preparation has 0.
    private func recorded(_ group: GroupID) -> Int64 { groups[group]?.key == nil ? 0 : Int64(group) }

    /// Hand waiting jobs to workers, in the order in which they were asked for. Those of
    /// a task with as many jobs as the limit wait until it has fewer. A job
    /// goes to the worker that holds its state, and waits while that one is busy. A
    /// job without a held state gets a worker that rests and holds nothing, a new one
    /// while there is room, or the one that rests longest with a state that no job
    /// waits for.
    package mutating func pump() -> [Command] {
        guard !closed else { return [] }
        var commands: [Command] = []
        while mayStart, let (task, group, id, asks) = nextStart() {
            if asks {
                withdrawAskable(task)
                let holder = groups[group]!.holder!
                workers[holder]!.restsSince = nil
                place(id, on: holder, .ask, &commands)
            } else {
                withdrawReady(task)
                let worker = freeWorker(&commands)
                if groups[group]!.key == nil {
                    place(id, on: worker, .work, &commands)
                    offer(group, task)
                } else {
                    abandon(workers[worker]!.group)
                    workers[worker]!.group = group
                    groups[group]!.holder = worker
                    place(id, on: worker, .prepare, &commands)
                }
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
        defer { note("answered", [Int64(id), Int64(worker), held ? 1 : 0, lost ? 1 : 0]) }
        trimDeadlines()
        if lost { counts.lost += 1 } else if !job.finishing { counts.answered += 1 }
        if job.finishing { counts.dropped += 1 }
        change(worker) { ($0.job, $0.wait) = (nil, .never) }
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
        change(worker) { ($0.forgetting, $0.wait) = (false, .never) }
        forgetting -= 1
        idle.append(worker)
        var commands: [Command] = []
        trim(&commands)
        note("forgot", [Int64(worker)])
        return commands
    }

    /// Bring the schedule up to where a worker is. A note of an earlier run than the
    /// known one is late and counts for nothing.
    package mutating func heard(_ said: Note, from id: WorkerID) -> [Command] {
        guard !closed, let known = workers[id]?.turn, said.turn >= known else { return [] }
        var commands: [Command] = []
        // It can have waited more than once since the last note.
        if said.turn > known {
            change(id) { ($0.wait, $0.turn) = (.woken, said.turn) }
            trim(&commands)
            note("resumed", [Int64(id), Int64(said.turn)])
        }
        let worker = workers[id]!
        guard worker.wait == .never || worker.wait == .woken || worker.wait == .past else { return commands }
        switch said.at {
        case .resumed: break
        case .parked:
            guard worker.job != nil else { break }
            let wait = parked < waitingCap ? Wait.parked : .crowded
            change(id) { $0.wait = wait }
            // One past its slice counts again when this many wait.
            trim(&commands)
            note("parked", [Int64(id)])
        case .past:
            guard worker.wait != .past, worker.job != nil || worker.forgetting else { break }
            change(id) { $0.wait = .past }
            note("past", [Int64(id), Int64(said.turn)])
        }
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

    /// The app is certain to end, and nothing waits for this job. It holds no thread
    /// against those that save.
    package mutating func quit(_ id: JobID) -> (WorkerID, [Command])? {
        guard let worker = jobs[id]?.worker else { return nil }
        defer { note("quit", [Int64(id)]) }
        return (worker, [stop(worker)])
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
        guard let found = groups[group], let key = found.key else { return }
        if found.isOwn { return freeOwn(key, of: group) }
        guard !found.revoked else { return }
        freeKey(key, of: group)
        groups[group]!.revoked = true
        note("release", [Int64(group)])
    }

    /// Stop every worker and drop every job.
    package mutating func teardown() -> [Command] {
        guard !closed else { return [] }
        let commands = workers.map { Command.stop($0.key, job: $0.value.job) }
        let last = (counts, record, steps)
        self = WorkerSchedule(limit: limit, slices: slices, waitingCap: waitingCap)
        (counts, record, steps) = last
        closed = true
        note("teardown", [])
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
    private var active: Int { workers.count - parked - past }
    /// The jobs that may compute, whether they have a thread now or not.
    private var runnable: Int { running - parked }

    /// Whether one more job may start. At the limit one does only when each job
    /// before it has had its first slice, has waited or is over. So short jobs start
    /// nothing extra, and nothing long holds a waiting job up.
    ///
    /// The threads have room for two for each place of the limit, and for one more
    /// (`zl_start`). Where no job gives way, one that computes can keep its thread
    /// for good. So all that may compute leave one free, and no more than one starts
    /// above the limit.
    private var mayStart: Bool {
        fresh + leaving + (slices ? 0 : woken + lettingGo) < 2 * limit + 1
            && (runnable < limit || fresh == 0 && (slices || runnable < limit + 1))
    }

    /// Whether a job of the task has to wait until one of its others ends or waits. A
    /// quit waits for one that goes first, so only others like it hold it up.
    private func isFull(_ task: TaskID, isFirst: Bool) -> Bool {
        (isFirst ? tasks[task].begunFirst : tasks[task].begun) >= limit
    }

    private mutating func freeWorker(_ commands: inout [Command]) -> WorkerID {
        if let worker = idle.popLast() { return worker }
        if active >= limit, let worker = takeUnwanted() { return worker }
        counts.started += 1
        workers[counts.started] = Worker()
        commands.append(.start(counts.started))
        return counts.started
    }

    /// The worker that rests longest with a state that no job waits for.
    private mutating func takeUnwanted() -> WorkerID? {
        while let first = unwanted.first {
            unwanted.removeFirst()
            guard isUnwanted(first) else { continue }
            let worker = WorkerID(first.value)
            workers[worker]!.restsSince = nil
            return worker
        }
        return nil
    }

    private func isUnwanted(_ entry: (key: UInt64, value: UInt64)) -> Bool {
        guard let worker = workers[WorkerID(entry.value)], worker.restsSince == entry.key else { return false }
        return !groups[worker.group]!.isWanted
    }

    /// Woken jobs took the pool above its limit. Let a worker go that has no
    /// job, unless a job waits for the state it holds.
    private mutating func trim(_ commands: inout [Command]) {
        while active > limit, let worker = idle.popLast() ?? takeUnwanted() {
            abandon(workers.removeValue(forKey: worker)!.group)
            counts.retired += 1
            leaving += 1
            commands.append(.stop(worker, job: nil))
        }
    }

    /// Change what a worker does, and what counts it.
    private mutating func change(_ id: WorkerID, _ body: (inout Worker) -> Void) {
        count(workers[id]!, -1)
        body(&workers[id]!)
        count(workers[id]!, 1)
    }

    private mutating func count(_ worker: Worker, _ one: Int) {
        if worker.wait == .past { past += one }
        guard worker.job != nil else {
            if worker.forgetting, worker.wait != .past { lettingGo += one }
            return
        }
        if worker.wait != .parked {
            tasks[worker.task].begun += one
            if worker.isFirst { tasks[worker.task].begunFirst += one }
        }
        switch worker.wait {
        case .never: fresh += one
        case .parked: parked += one
        case .woken: woken += one
        case .crowded, .past: break
        }
    }

    private mutating func place(_ id: JobID, on worker: WorkerID, _ mode: Mode, _ commands: inout [Command]) {
        _ = unlink(id)
        let job = jobs[id]!
        jobs[id]!.waited = jobs[id]!.pumps < pumps
        jobs[id]!.worker = worker
        change(worker) {
            ($0.job, $0.task, $0.isFirst, $0.wait) = (id, job.task, job.isFirst, .never)
            $0.turn += 1
        }
        if mode == .prepare { counts.prepared += 1 }
        commands.append(.run(id, on: worker, mode, turn: workers[worker]!.turn))
    }

    /// The worker has no job. Keep what it holds, unless the page let go.
    private mutating func settle(_ worker: WorkerID, _ commands: inout [Command]) {
        let id = workers[worker]!.group
        guard id != Self.plain, let group = groups[id] else { return idle.append(worker) }
        if group.revoked, !group.isWanted { return evict(worker, &commands) }
        workers[worker]!.restsSince = nextRest
        nextRest += 1
        noteUnwanted(worker)
        offer(id)
    }

    private mutating func noteUnwanted(_ worker: WorkerID) {
        guard let since = workers[worker]!.restsSince, !groups[workers[worker]!.group]!.isWanted else { return }
        if unwanted.count > 2 * workers.count + 64 { unwanted.keep(isUnwanted) }
        unwanted.insert(UInt64(worker), at: since)
    }

    /// Ask an idle holder to release a state whose file the page released,
    /// once no job waits for it.
    private mutating func letGo(_ id: GroupID) -> [Command] {
        guard let group = groups[id], group.revoked, !group.isWanted,
              let holder = group.holder, workers[holder]!.job == nil else { return [] }
        var commands: [Command] = []
        workers[holder]!.restsSince = nil
        evict(holder, &commands)
        return commands
    }

    private mutating func evict(_ worker: WorkerID, _ commands: inout [Command]) {
        abandon(workers[worker]!.group)
        workers[worker]!.group = Self.plain
        change(worker) {
            ($0.forgetting, $0.wait) = (true, .never)
            $0.turn += 1
        }
        forgetting += 1
        commands.append(.forget(worker, turn: workers[worker]!.turn))
    }

    private mutating func stop(_ worker: WorkerID) -> Command {
        let gone = workers.removeValue(forKey: worker)!
        count(gone, -1)
        _ = jobs.removeValue(forKey: gone.job!)
        trimDeadlines()
        counts.stopped += 1
        leaving += 1
        abandon(gone.group)
        return .stop(worker, job: gone.job)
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

    private mutating func intern(_ name: String) -> TaskID {
        if let id = taskIDs[name] { return id }
        taskIDs[name] = tasks.count
        tasks.append(NamedTask(name: name))
        return tasks.count - 1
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
        guard let group = groups[id], let key = group.key, !group.isWanted, group.holder == nil else { return }
        _ = groups.removeValue(forKey: id)
        if group.isOwn {
            freeOwn(key, of: id)
            return
        }
        freeKey(key, of: id)
        for token in key.tokens {
            groupsOfToken[token]?.remove(id)
            if groupsOfToken[token]?.isEmpty == true { groupsOfToken.removeValue(forKey: token) }
        }
    }

    /// Let the next pump see the first job of each task in the group.
    private mutating func offer(_ id: GroupID) {
        for task in groups[id]?.lines.keys.map({ $0 }) ?? [] { offer(id, task) }
    }

    private mutating func offer(_ id: GroupID, _ task: TaskID) {
        guard let group = groups[id], let line = group.lines[task] else { return }
        let place = rank(line.first)
        if let holder = group.holder {
            guard workers[holder]!.job == nil, line.askable != place else { return }
            groups[id]!.lines[task]!.askable = place
            tasks[task].askable.insert(id, at: place)
        } else if line.ready != place {
            groups[id]!.lines[task]!.ready = place
            tasks[task].ready.insert(id, at: place)
        }
    }

    private mutating func withdrawAskable(_ task: TaskID) {
        if let first = tasks[task].askable.first { forgetAskable(first, task) }
        tasks[task].askable.removeFirst()
    }

    private mutating func withdrawReady(_ task: TaskID) {
        if let first = tasks[task].ready.first { forgetReady(first, task) }
        tasks[task].ready.removeFirst()
    }

    /// The task no longer has the entry.
    private mutating func forgetAskable(_ gone: EarliestFirst.Entry, _ task: TaskID) {
        if groups[gone.value]?.lines[task]?.askable == gone.key { groups[gone.value]!.lines[task]!.askable = nil }
    }

    private mutating func forgetReady(_ gone: EarliestFirst.Entry, _ task: TaskID) {
        if groups[gone.value]?.lines[task]?.ready == gone.key { groups[gone.value]!.lines[task]!.ready = nil }
    }

    private func isReady(_ entry: EarliestFirst.Entry, _ task: TaskID) -> Bool {
        guard let group = groups[entry.value] else { return false }
        return group.lines[task].map { rank($0.first) } == entry.key && group.holder == nil
    }

    private func isAskable(_ entry: EarliestFirst.Entry, _ task: TaskID) -> Bool {
        guard let group = groups[entry.value], group.lines[task].map({ rank($0.first) }) == entry.key, let holder = group.holder else { return false }
        return workers[holder]!.job == nil
    }

    /// The job that starts next, and whether a worker rests with its state.
    private mutating func nextStart() -> (TaskID, GroupID, JobID, asks: Bool)? {
        var found: (TaskID, GroupID, JobID, asks: Bool)?, least = UInt64.max
        for task in tasks.indices {
            while let first = tasks[task].askable.first, !isAskable(first, task) { withdrawAskable(task) }
            while let first = tasks[task].ready.first, !isReady(first, task) { withdrawReady(task) }
            for (entry, asks) in [(tasks[task].askable.first, true), (tasks[task].ready.first, false)] {
                guard let entry, entry.key < least, !isFull(task, isFirst: entry.key < 1 << 63) else { continue }
                (found, least) = ((task, entry.value, entry.key & ~(1 << 63), asks), entry.key)
            }
        }
        return found
    }

    private mutating func remove(waiting id: JobID) -> [Command] {
        let wasFirst = unlink(id), job = jobs.removeValue(forKey: id)!
        trimDeadlines()
        return leftGroup(job.group, job.task, wasFirst: wasFirst)
    }

    /// Whether it was the first of its line.
    private mutating func unlink(_ id: JobID) -> Bool {
        let job = jobs[id]!
        var line = groups[job.group]!.lines[job.task]!
        if let previous = job.previous { jobs[previous]!.next = job.next } else if let next = job.next { line.first = next }
        if let next = job.next { jobs[next]!.previous = job.previous } else if let previous = job.previous { line.last = previous }
        groups[job.group]!.lines[job.task] = job.previous == nil && job.next == nil ? nil : line
        jobs[id]!.previous = nil
        jobs[id]!.next = nil
        waiting -= 1
        return job.previous == nil
    }
}

// MARK: - The state, for the model and its tests

extension WorkerSchedule {
    struct View: Equatable {
        struct Job: Equatable { let id: JobID, task: TaskID, group: GroupID, isFirst: Bool, finish: Bool, finishing: Bool, worker: WorkerID? }
        struct Worker: Equatable { let id: WorkerID, job: JobID?, group: GroupID, forgetting: Bool, wait: Wait, turn: UInt64 }
        /// In the order in which they start, so those without a worker are the queue.
        let jobs: [Job]
        let workers: [Worker]
        let idle: [WorkerID]
        let holders: [WorkerID]
        let revoked: [GroupID]
    }

    /// Reads every job and worker, so a capture takes one now and then.
    var view: View {
        return View(
            jobs: jobs.map { (rank($0.key), $0) }.sorted { $0.0 < $1.0 }.map(\.1).map { .init(id: $0.key, task: $0.value.task, group: GroupID(recorded($0.value.group)), isFirst: $0.value.isFirst, finish: $0.value.finish, finishing: $0.value.finishing, worker: $0.value.worker) },
            workers: workers.sorted { $0.key < $1.key }.map { .init(id: $0.key, job: $0.value.job, group: $0.value.group, forgetting: $0.value.forgetting, wait: $0.value.wait, turn: $0.value.turn) },
            idle: idle,
            holders: workers.compactMap { id, worker in worker.restsSince.map { ($0, id) } }.sorted { $0.0 < $1.0 }.map(\.1),
            revoked: groups.filter { $0.value.revoked }.map(\.key).sorted())
    }

    #if HOST_TEST
    /// The entries that the tasks have for their waiting jobs, stale ones too.
    var offers: Int { tasks.reduce(0) { $0 + $1.askable.count + $1.ready.count } }
    func name(of task: TaskID) -> String { tasks[task].name }
    /// The jobs of each task that count towards its limit, and those of them that go first.
    var begun: [String: [Int]] {
        Dictionary(uniqueKeysWithValues: tasks.filter { $0.begun > 0 }.map { ($0.name, [$0.begun, $0.begunFirst]) })
    }
    #endif
    func key(of group: GroupID) -> PrepKey? { groups[group]?.key }
    /// Whether it is a state that only jobs that go first use.
    func isOwn(_ group: GroupID) -> Bool { groups[group]?.isOwn == true }

    /// The caller has made the transition and not yet published it.
    private mutating func note(_ action: String, _ args: @autoclosure () -> [Int64]) {
        guard let record, steps != nil else { return }
        record(action, args())
        steps! += 1
        if steps == 64 { save() }
    }

    /// The head of a snapshot, in the order that the capture's model reads.
    static func totals(limit: Int, slices: Bool, counts: Counts, leaving: Int) -> [Int64] {
        [limit, slices ? 1 : 0, counts.started, counts.answered, counts.lost, counts.stopped, counts.timedOut,
         counts.dropped, counts.retired, leaving].map(Int64.init)
    }

    private mutating func save() {
        let view = view
        var state = Self.totals(limit: limit, slices: slices, counts: counts, leaving: leaving)
        state.append(Int64(view.jobs.count))
        for job in view.jobs {
            state += [Int64(job.id), Int64(job.task), Int64(job.group), job.isFirst ? 1 : 0, job.finish ? 1 : 0, job.finishing ? 1 : 0, Int64(job.worker ?? 0)]
        }
        state.append(Int64(view.workers.count))
        for worker in view.workers {
            state += [Int64(worker.id), Int64(worker.job ?? 0), Int64(worker.group), worker.forgetting ? 1 : 0,
                      worker.wait.rawValue, Int64(worker.turn)]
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

    /// The entries that are not wanted, which it no longer has.
    @discardableResult
    mutating func keep(_ wanted: (Entry) -> Bool) -> [Entry] {
        moved(entries.count)
        let count = entries.partition { !wanted($0) }
        let gone = Array(entries[count...])
        entries.removeSubrange(count...)
        for parent in (0..<(entries.count / 2)).reversed() { sink(parent) }
        return gone
    }

    private mutating func sink(_ start: Int) {
        var parent = start
        while true {
            var least = parent
            // TODO(swift-unrolled-loop)
            let left = 2 * parent + 1, right = left + 1
            if left < entries.count, entries[left].key < entries[least].key { least = left }
            if right < entries.count, entries[right].key < entries[least].key { least = right }
            if least == parent { return }
            entries.swapAt(parent, least)
            moved(1)
            parent = least
        }
    }
}
