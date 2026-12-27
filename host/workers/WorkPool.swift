import AppKit
import HostCore
import HostObserve
import RocABI
import RocHost
import class RocHost.Host

/// One job in flight, on the main thread.
@MainActor
final class WorkJob {
    let request: ServiceRequest
    var id: UInt64 { request.id }
    let task: String
    let payload: [UInt8]
    let handles: SentHandles
    let prepared: (key: PrepKey, input: PreparationInput)?
    let memoryLimit: Int
    /// A quit waits for it (`on_quit: Finish`).
    let saves: Bool
    /// What the job of a stream sent and the page has yet to read.
    let stream: StreamQueue?
    /// How often the page wants to know how far the job has come, or 0.
    let progressMs: UInt32
    /// When the job's time is over.
    var deadline: UInt64?
    /// It waits for what other work frees, and no clock says when that is.
    var looks = false
    private let performed = zl_clock()
    /// Its place in the line for a thread, from when the page asked for it.
    private(set) var place = zl_place()
    /// A quit waits for it, so it goes before all that nobody waits for then.
    var goesFirst = false {
        didSet { if goesFirst { place = zl_place_first(place) } }
    }
    let timing: WorkerJobTiming?
    /// Where the job counts what it does, or nil when nobody asks.
    let work: RequestWork?
    let system = JobSystem.Ledger()
    /// A job that saves did not do so: its answer is an `Err` or a fault, or it was asked
    /// again after one and has not answered yet.
    var isUnsaved = false

    func isSame(as job: WorkJob) -> Bool {
        handles.count + job.handles.count == 0 && prepared?.key == job.prepared?.key && task == job.task && payload == job.payload
    }

    /// A cancelled job that finishes. The revoked request has no reply, and
    /// its worker still owes its native completion to await-work.
    var finishingClaim: Pending.Request?

    var elapsedMS: UInt64 { HostClock.elapsed(from: performed, to: zl_clock()) / 1_000_000 }
    func end(after milliseconds: UInt32) -> UInt64 { performed + UInt64(milliseconds) * 1_000_000 }

    init(request: ServiceRequest, task: String, payload: [UInt8], handles: SentHandles, prepared: (key: PrepKey, input: PreparationInput)?,
         memoryLimit: Int, saves: Bool, stream: StreamQueue?, progressMs: UInt32 = 0, token: ObservedEffect?, work: RequestWork?) {
        self.request = request
        self.task = task
        self.payload = payload
        self.handles = handles
        self.prepared = prepared
        self.memoryLimit = memoryLimit
        self.saves = saves
        self.stream = stream
        self.progressMs = progressMs
        self.work = work
        timing = token.map { WorkerJobTiming($0, task: task) }
    }
}

/// Answers that a spec holds, by the id of their request.
struct HeldAnswers {
    private(set) var answers: [WorkerSchedule.JobID: (job: WorkJob, outcome: JobOutcome)] = [:]

    var count: Int { answers.count }

    mutating func hold(_ job: WorkJob, _ outcome: JobOutcome) {
        answers[job.request.id] = (job, outcome)
    }

    mutating func remove(_ job: WorkJob) -> JobOutcome? {
        answers.removeValue(forKey: job.request.id)?.outcome
    }
}

/// The worker pool: the workers and the jobs that its schedule names. The
/// schedule decides and `WorkService` carries it out. Main thread only.
@MainActor
final class WorkPool {
    /// How long after its request a cancelled job without a timeout may take to finish.
    static let finishLimitMs: UInt32 = 600_000

    /// At most one job computes per core but the main thread's (the UI keeps
    /// a core), at least one and at most eight (roc-signals' default
    /// `maxWorkers`). A job that waits does not count. `ROC_WORKERS` sets the limit, as does a spec's
    /// `(worker-pool N)` before the first job.
    var schedule = WorkerSchedule(limit: Settings.current.workers, slices: zl_gives_way() != 0)

    /// The jobs the page still waits for, by their request's id.
    var requested: [UInt64: WorkJob] = [:]
    /// Every job in the schedule, with those that only finish.
    var jobs: [WorkerSchedule.JobID: WorkJob] = [:]
    var workers: [WorkerSchedule.WorkerID: WorkerThread] = [:]
    let waits = WaitBoard()
    let tally = JobTally()
    let pace = StreamPace()
    /// The mark of the last thing that can have freed what a job looks for.
    var lastChange = zl_mark()
    /// How many resources had closed at that mark.
    var lastClosed = 0
    /// The clock of the jobs stands still until a spec moves it.
    var isClockHeld = false
    // A stopped worker can still be running. Keep its timing until its
    // coroutine ends or the host tears down, after its request has closed.
    // Until then `await-work` waits for it too.
    fileprivate var stoppedJobs: [WorkerSchedule.WorkerID: (timing: WorkerJobTiming?, work: RequestWork?, outcome: ObserveOutcome, claim: Pending.Request)] = [:]
    /// The answers that a spec holds, or nil when it holds none. Their jobs have
    /// ended and left the schedule.
    var heldAnswers: HeldAnswers?
    /// An answer of these left the hold because the app cancelled its job.
    fileprivate var heldThenCancelled = 0
    /// One timer, for the earliest deadline of any job.
    fileprivate var timer: Timer?
    fileprivate var timerDeadline: UInt64 = 0
    var pumpQueued = false
    /// The jobs that a spec's step counted as computing, and whether one answered since.
    var watched: [UInt64] = []
    var watchedEnded = false
    /// Wakes of the pool that found nothing to do.
    var idleWakes: Int64 = 0
    /// The app is about to end, so the jobs that wait never start.
    var closed = false

    /// Whether a wait can change what the pool does. A closed one places no job.
    /// Whatever makes it true is followed by a pump (docs/architecture-services.adoc,
    /// "Jobs that wait").
    var heedsWaits: Bool { !closed && schedule.heedsWaits }

    init() { schedule.record = Observe.current?.workerPool() }

    /// The schedule's counts, with an answer that the app cancelled while a
    /// spec held it among the dropped ones.
    var counts: WorkerSchedule.Counts {
        var counts = schedule.counts
        counts.answered -= heldThenCancelled
        counts.dropped += heldThenCancelled
        return counts
    }

    var summary: String {
        return "workers: limit \(schedule.limit), \(schedule.live) live, \(schedule.running) running, \(schedule.asleep) waiting, \(schedule.waiting) queued; \(counts.started) started, \(counts.answered) answered, \(counts.lost) lost, \(counts.stopped) stopped, \(counts.timedOut) timed out, \(counts.dropped) dropped, \(counts.prepared) prepared; \(schedule.forgetting) workers that let go of a state, \(schedule.leaving) that leave"
    }
}

extension WorkService {
    // MARK: Placement

    func submit(_ job: WorkJob, finish: Bool, timeoutMs: UInt32) {
        let id = job.request.id
        job.system.key = context.requests.key(of: job.request)
        job.system.time = JobTimes.submitted()
        work.requested[job.id] = job
        work.jobs[id] = job
        job.deadline = timeoutMs > 0 ? job.end(after: timeoutMs) : nil
        work.schedule.submit(id, task: job.task, key: job.prepared?.key, finish: finish,
                             deadline: job.deadline,
                             lastEnd: job.end(after: WorkPool.finishLimitMs))
        if job.goesFirst { perform(work.schedule.goFirst(id)) }
        setTimer()
        // After the batch: a CANCEL later in it still wins over a free worker.
        pumpSoon(for: job)
    }

    /// A quit waits for the job, wherever it is by now.
    func goFirst(_ job: WorkJob) {
        guard !job.goesFirst else { return }
        job.goesFirst = true
        guard work.jobs[job.request.id] === job else { return }
        perform(work.schedule.goFirst(job.request.id))
        if let worker = work.schedule.worker(of: job.request.id) { work.workers[worker]?.goFirst() } else { pumpSoon(for: job) }
    }

    private func pumpSoon(for job: WorkJob) {
        guard !work.pumpQueued else { return }
        work.pumpQueued = true
        context.postAnswer(for: job.work) { [weak self] in
            guard let self else { return }
            self.work.pumpQueued = false
            self.pumpWork()
        }
    }

    /// Hand waiting jobs to workers, as the schedule decides.
    func pumpWork() {
        guard !halted, !work.closed else { return }
        heedWaits()
        let commands = work.schedule.pump()
        // A pump can make waits matter less, and never more.
        work.waits.listen(work.heedsWaits)
        perform(commands)
    }

    /// Bring the schedule up to where the jobs are.
    @discardableResult
    func heedWaits() -> [WaitBoard.Change] {
        let changes = work.waits.heed({ apply($0) }, matters: { work.heedsWaits })
        // A job that went on can free what another one looks for.
        if !changes.allSatisfy(\.onlyLooked) { work.lastChange = zl_mark() }
        return changes
    }

    /// Carry out what the schedule decided, in order.
    private func perform(_ commands: [WorkerSchedule.Command]) {
        for command in commands {
            switch command {
            case .start(let id):
                WorkerRuntime.start(limit: work.schedule.limit)
                work.workers[id] = WorkerThread(seq: id, waits: work.waits, tally: work.tally) { [weak self] worker, reply in
                    MainActorFIFO.shared.post { self?.workerReplied(worker, reply) }
                }
                context.trace("worker \(id): started (limit \(work.schedule.limit))")
            case .run(let id, let worker, let mode, let turn):
                post(work.jobs[id]!, to: work.workers[worker]!, mode, turn: turn)
            case .forget(let id, let turn):
                work.workers[id]!.send(.forget(turn: turn))
                context.trace("worker \(id): state released")
            case .stop(let id, _):
                work.workers.removeValue(forKey: id)?.stop()
            }
        }
    }

    private func post(_ job: WorkJob, to worker: WorkerThread, _ mode: WorkerSchedule.Mode, turn: UInt64) {
        Observe.current?.writer.gauges.workers(1)
        let order = JobOrder(id: job.request.id, task: job.task, mode: mode, payload: job.payload, handles: job.handles,
                             prepare: job.prepared?.input ?? .none,
                             maxOutput: Settings.current.maxOutputBytes, memoryLimit: job.memoryLimit, saves: job.saves, stream: job.stream, timing: job.timing,
                             work: job.work, system: job.system, isFollowed: job.progressMs > 0, turn: turn)
        context.trace("work \(job.id) \(job.task): \(mode.name) on worker \(worker.seq)")
        if let timing = job.timing {
            timing.waited = work.schedule.hasWaited(job.request.id)
            timing.started = timing.token.now()
            timing.becomesReady()
            context.observe(job.id)?.step(.post, at: timing.started)
        }
        worker.send(.run(order), place: job.place)
    }

    // MARK: Answers

    /// A worker's reply, on the main thread. The schedule says whether the
    /// answer still counts, and it enters Roc only while its request is the
    /// one in flight. A stopped worker's retirement can still close its
    /// timing record.
    func workerReplied(_ worker: WorkerThread, _ reply: WorkerReply) {
        // A worker notes its waits before it replies, but their message can come
        // later than this one.
        let isNews = if case .board = reply { true } else { false }
        let news = work.waits.takeNews(arrives: isNews)
        let changes = heedWaits()
        // So can an answer or an end.
        if !isNews { work.lastChange = zl_mark() }
        let sending = news.updated.compactMap { work.jobs[$0] }
        // A report that the end of its request has already brought is not due any more.
        defer { for id in news.reported { followReports(of: id) } }
        // A take can run the app's turn, which can cancel jobs.
        let waited = changes.compactMap { job(on: $0.worker)?.work ?? work.stoppedJobs[$0.worker]?.work }.first
        for job in sending { takeSoon(from: job) }
        switch reply {
        case .retired:
            if let stopped = work.stoppedJobs.removeValue(forKey: worker.seq) {
                stopped.work?.count(.mainWake)
                stopped.timing?.record(outcome: stopped.outcome)
                stopped.claim.finish()
            }
            work.schedule.left()
            pumpWork()
        case .forgot:
            perform(work.schedule.forgot(worker.seq))
            pumpWork()
        case .wantsPlace(let request):
            // The page ends its group of answers before this runs.
            context.post(for: nil) { [weak self] in
                DatabasePlaces.pageLetGo(request)
                self?.work.lastChange = zl_mark()
            }
        case .board:
            // Another reply can have brought all of it already.
            if let counts = waited ?? sending.first?.work ?? news.reported.lazy.compactMap({ self.work.requested[$0]?.work }).first {
                counts.count(.mainWake)
            } else {
                work.idleWakes += 1
            }
            pumpWork()
        case .answered(let id, let outcome):
            guard work.workers[worker.seq] === worker, let job = work.jobs[id] else {
                work.stoppedJobs[worker.seq]?.work?.count(.mainWake)
                return context.trace("worker \(worker.seq): reply after it was stopped: dropped")
            }
            job.work?.count(.mainWake)
            let holds: Held, lost: Bool
            switch outcome {
            case .done(_, _, let held): (holds, lost) = (held, false)
            case .lost(_, _, let held): (holds, lost) = (held, true)
            }
            let (verdict, commands) = work.schedule.answered(id, by: worker.seq, held: holds != .nothing, lost: lost, failed: holds == .failure)
            guard verdict != .stale else { fatal("worker \(worker.seq) answered a job that it does not hold") }
            work.jobs.removeValue(forKey: id)
            if work.watched.contains(id) { work.watchedEnded = true }
            defer { finished(job) }
            Observe.current?.writer.gauges.workers(-1)
            perform(commands)
            if verdict == .deliver, work.heldAnswers != nil {
                work.heldAnswers?.hold(job, outcome)
            } else {
                answer(job, outcome, verdict)
            }
            if work.closed { letQuit(job) }
            setTimer()
            pumpWork()
        }
    }

    private func job(on worker: WorkerSchedule.WorkerID) -> WorkJob? {
        work.schedule.job(on: worker).flatMap { work.jobs[$0] }
    }

    private func apply(_ change: WaitBoard.Change) {
        job(on: change.worker)?.looks = change.looks
        perform(work.schedule.heard(change.note, from: change.worker))
    }

    /// Give the app the answers that a spec held, and what each open stream has
    /// for it, in the order of the requests and as one group.
    func releaseHeldAnswers(_ together: (() -> Void) -> Void) {
        let held = work.heldAnswers?.answers ?? [:]
        let open = work.jobs.filter { $0.value.stream != nil }
        work.heldAnswers = nil
        together {
            // A held job has left the pool, so no id is in both.
            for id in (Array(held.keys) + open.keys).sorted() {
                if let (job, outcome) = held[id] {
                    answer(job, outcome, .deliver)
                } else if let job = open[id] {
                    takeUpdates(of: job)
                }
            }
        }
    }

    /// A stream is ready once it has no more room, or once it sleeps and no other job
    /// can go on, because what it sent until then is the same on any Mac. A full one
    /// needs no look at the others: only the page's read lets it go on.
    func heldRequests() -> [HeldRequest]? {
        guard let held = work.heldAnswers else { return nil }
        if !heedWaits().isEmpty { pumpWork() }
        let atRest = isAtRest()
        return work.requested.values.map { job in
            let isFull = job.stream?.isFull == true && work.schedule.isAsleep(job.id)
            let state: HeldRequest.State = if held.answers[job.id] != nil || isFull {
                .ready
            } else if !atRest {
                .underWay
            } else if restsForPage(job) {
                .ready
            } else {
                work.isClockHeld && !job.looks ? .waitsForClock : .underWay
            }
            return HeldRequest(request: job.request, name: job.task, state: state)
        }
    }

    func giveHeld(_ request: ServiceRequest, host: Host) async -> HeldRequest.End {
        guard let job = work.requested[request.id] else { return .gone }
        host.answeringTogether(limit: .max) {
            if let outcome = work.heldAnswers?.remove(job) {
                answer(job, outcome, .deliver)
            } else {
                takeUpdates(of: job)
            }
        }
        return .given
    }

    // MARK: Streams

    /// Take a stream's updates at its next turn. While a spec holds the answers
    /// nothing is taken, and their release takes from every stream.
    private func takeSoon(from job: WorkJob) {
        guard work.heldAnswers == nil else { return }
        work.pace.take { [weak self] wakes in
            guard let self, work.heldAnswers == nil else { return }
            takeUpdates(of: job, wakes: wakes)
        }
    }

    /// Give the page all that a stream has for it, as one answer. `wakes` says that
    /// the main thread runs for this and not for another request.
    private func takeUpdates(of job: WorkJob, wakes: Bool = false) {
        guard let frame = job.stream?.take() else { return }
        if wakes { job.work?.count(.mainWake) }
        job.work?.count(.updateGiven, by: frame.count)
        // The page knows of the frame's marks from here on.
        JobTimes.answered(frame.time)
        context.answer(job.request, tag: 192, frame.payload, .update)
        work.pace.took()
    }

    func follow(_ job: WorkJob, _ stream: StreamQueue) {
        context.requests.whenRead(job.request) { stream.finishReading() }
    }

    /// Whether every job is a stream's that sends nothing more until the held clock
    /// moves, or, while a spec holds the answers, until the page has read. What it
    /// sent before has been read, unless the spec holds that.
    private var onlyStreamsWait: Bool {
        work.jobs.values.allSatisfy(restsForPage)
    }

    private func restsForPage(_ job: WorkJob) -> Bool {
        guard let stream = job.stream, work.schedule.isAsleep(job.id) else { return false }
        if work.heldAnswers != nil, stream.isFull { return true }
        return work.isClockHeld && !job.looks && (work.heldAnswers != nil || !stream.hasUnread)
    }

    enum HoldEnd { case held, waitsForClock, timedOut }

    /// Before a spec releases the answers that it holds: wait until each job has
    /// ended, or is a stream's and waits.
    func answersAreHeld() async -> HoldEnd {
        let began = HostClock.now()
        // `isAtRest` brings the schedule up to date, so it comes first.
        while !work.jobs.isEmpty, !(isAtRest() && onlyStreamsWait) {
            if restingWork == .waitsForClock { return .waitsForClock }
            guard HostClock.now() - began < 30_000_000_000, !Task.isCancelled else { return .timedOut }
            try? await ContinuousClock().sleep(for: .milliseconds(1))
        }
        return .held
    }

    // MARK: Progress

    /// The page gets the newest of what this job reports when its interval is over.
    private func followReports(of id: WorkerSchedule.JobID) {
        guard let job = work.requested[id] else { return }
        reports.heard(from: job.request, every: job.progressMs) { job.system.progress.take() }
    }

    /// Nobody wants to know any more how far this job has come.
    func forgetReports(of job: WorkJob) {
        reports.drop(job.request)
        if let unread = job.system.progress.finish() { job.work?.count(.progressMade, by: unread.made, isKnown: true) }
    }

    // MARK: The end of a job

    private func answer(_ job: WorkJob, _ outcome: JobOutcome, _ verdict: WorkerSchedule.Verdict) {
        guard verdict == .deliver else { return give(job, outcome, current: false) }
        // The end comes after every update and report.
        takeUpdates(of: job)
        work.requested.removeValue(forKey: job.id)
        reports.end(job.request, { job.system.progress.finish() }) {
            context.observe(job.id)?.accept(outcome.observed, ended: job.timing?.endedAt)
            JobTimes.answered(job.system.time)
            give(job, outcome, current: true)
        }
    }

    private func give(_ job: WorkJob, _ outcome: JobOutcome, current: Bool) {
        switch outcome {
        case .done(let output, let handles, _) where current:
            context.trace("work \(job.id) \(job.task): answered in \(job.elapsedMS) ms (\(output.count) bytes, \(handles.count) handles)")
            deliverWork(job.request, output, handles) {
                job.timing?.record(outcome: $0)
                // The flag byte of an answer is 0 for `Ok` alone (`platform/Worker.roc`).
                if $0 != .cancelled { job.isUnsaved = $0 != .ok || output.last != 0 }
            }
        case .done(let output, _, _):
            if output.last == 0 { job.isUnsaved = false }
            job.timing?.record(outcome: .cancelled)
            context.trace("work \(job.id) \(job.task): finished after it was cancelled; answer dropped")
        case .lost(let code, let message, _):
            job.timing?.record(outcome: current ? outcome.observed : .cancelled)
            let fault = WorkFault.of(code)
            guard current else {
                return context.trace("work \(job.id) \(job.task): lost [\(fault.name)] after it was cancelled; dropped")
            }
            context.say("roc worker fault [\(fault.name)] in task \"\(job.task)\": \(message)")
            job.isUnsaved = true
            context.answer(job.request, tag: 11, [fault.rawValue], .last(.fault(fault.rawValue)))
        }
    }

    // MARK: Cancellation, timeouts, teardown

    /// `CANCEL` of a job: a waiting job is dropped; a running one is stopped
    /// (its worker discarded and replaced), or with `on_cancel: Finish` runs
    /// on until its end bound and its answer is dropped. Returns whether `id`
    /// was a job.
    func cancel(_ id: UInt64) -> Bool {
        guard let job = work.requested[id] else { return false }
        forgetReports(of: job)
        if let outcome = work.heldAnswers?.remove(job) {
            if case .lost = outcome {} else { work.heldThenCancelled += 1 }
            work.requested.removeValue(forKey: id)
            job.timing?.record(outcome: .cancelled)
            context.trace("work \(id) \(job.task): cancelled while a spec held its answer; dropped")
            return true
        }
        job.timing?.waited = work.schedule.hasWaited(id)
        guard let (from, commands) = work.schedule.cancel(id) else { return false }
        work.requested.removeValue(forKey: id)
        if work.schedule.isFinishing(id) {
            job.finishingClaim = context.requests.claimWork()
            context.trace("work \(id) \(job.task): cancelled; finishing")
        } else {
            left(job, from, commands, "cancelled", outcome: .cancelled)
        }
        setTimer()
        pumpSoon(for: job)
        return true
    }

    /// A cancelled job that was to finish has ended, however it did.
    private func finished(_ job: WorkJob) {
        guard let claim = job.finishingClaim else { return }
        claim.finish()
        letQuit(job)
    }

    /// A job left the schedule without an answer.
    private func left(_ job: WorkJob, _ from: WorkerSchedule.Departure, _ commands: [WorkerSchedule.Command],
                      _ why: String, outcome: ObserveOutcome) {
        work.jobs.removeValue(forKey: job.request.id)
        job.stream?.close()
        if work.closed { letQuit(job) }
        switch from {
        case .waiting:
            job.timing?.record(outcome: outcome)
            context.trace("work \(job.id) \(job.task): \(why) while waiting")
        case .running(let id):
            job.timing?.stopRequested = job.timing?.token.now()
            work.stoppedJobs[id] = (job.timing, job.work, outcome, context.requests.claimWork())
            Observe.current?.writer.gauges.workers(-1)
            finished(job)
            context.trace("worker \(id): stopped (\(why))")
        }
        // The worker unwinds the job at its next allocation or hosted call, or
        // out of its wait. It then discards the instance and ends.
        perform(commands)
    }

    /// Set the pool's timer for the earliest deadline. A later one than it
    /// is set for costs one early firing at most.
    private func setTimer() {
        guard !work.isClockHeld, let deadline = work.schedule.nextDeadline else {
            work.timer?.invalidate()
            work.timer = nil
            return
        }
        if work.timer != nil, work.timerDeadline <= deadline { return }
        work.timer?.invalidate()
        let wait = HostClock.elapsed(from: zl_clock(), to: deadline)
        let timer = Timer(timeInterval: HostClock.seconds(wait), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endOverdue(at: zl_clock()) }
        }
        RunLoop.main.add(timer, forMode: .common)
        work.timer = timer
        work.timerDeadline = deadline
    }

    /// Whether no job can go on until the held clock moves: each waits, and none
    /// starts, ends, closes something or waits for the disk. A job that looks for
    /// what another one may free has looked since that one last did anything.
    func isAtRest() -> Bool { computing() == 0 }

    /// How many jobs compute, when nothing changes until the held clock moves or one of
    /// them ends or waits. Nil otherwise. No slice is over, and nobody is to give way.
    func computing() -> Int? {
        // First, because a wait that ends is on the board before it counts as settled.
        // A job whose wait for the disk or a peer has ended can lack a thread until the
        // clock moves, because the others compute.
        let settled = zl_settled(work.lastChange, UInt64(work.waits.countElsewhere)) != 0
        guard !work.pumpQueued, !work.schedule.isChangingWorkers, !work.waits.isMessageOnItsWay,
              context.requests.isQuiet else {
            work.lastChange = zl_mark()
            return nil
        }
        // One can have closed since the last call. The count comes before the mark,
        // so another that ends in between is seen the next time.
        let closed = HandleClosing.closed
        guard closed == work.lastClosed else {
            work.lastClosed = closed
            work.lastChange = zl_mark()
            return nil
        }
        // Nobody told the main thread of a wait that did not matter to it. One that
        // begins now is of a job that runs, and one that ended is not settled.
        // The pump takes the board again and can start a job, so this decides by
        // what it knew before, and then asks whether that still holds.
        let changes = heedWaits()
        let computing = work.schedule.running - work.schedule.asleep
        let rested = settled && changes.allSatisfy(\.onlyLooked)
        if !changes.isEmpty { pumpWork() }
        // A job sends before it waits, so all that it sent is in its queue by now.
        guard rested, !work.pumpQueued, work.schedule.running - work.schedule.asleep == computing, !hasUpdatesOnTheirWay else { return nil }
        return computing
    }

    func watchComputing() {
        work.watched = work.jobs.keys.filter { work.schedule.isRunning($0) && !work.schedule.isAsleep($0) }
        work.watchedEnded = false
    }

    var watchedEnded: Bool { work.watchedEnded }

    /// The page has yet to read what a stream sent.
    private var hasUpdatesOnTheirWay: Bool {
        work.heldAnswers == nil && work.jobs.values.contains { $0.stream?.hasUnread == true }
    }

    /// What `await-work` does while jobs wait: a stream's job brings its next
    /// update later, and another one that waits for the clock never ends.
    var restingWork: RestingWork? {
        // Each job holds one claim, and so does each answer that a spec holds.
        // More of them are of something else.
        let held = (work.heldAnswers?.count ?? 0) + (context.fileService()?.heldRequests()?.count ?? 0)
        let claims = context.requests.claims - held
        guard !work.jobs.isEmpty, (1...work.jobs.count).contains(claims), isAtRest() else { return nil }
        if onlyStreamsWait { return .streams }
        return work.isClockHeld ? .waitsForClock : nil
    }

    func holdClock() {
        work.isClockHeld = true
        zl_hold(1)
        reports.hold()
    }

    func moveClock(by milliseconds: UInt64) -> Bool {
        guard zl_can_skip(milliseconds) != 0 else { return false }
        let time = zl_clock() + milliseconds * 1_000_000
        // A job that wakes can report at once. What was due before is taken by then, and
        // a job whose time will be over reports no more, so the page gets the same on any Mac.
        let ending = work.requested.values.filter { $0.progressMs > 0 && work.jobs[$0.id] != nil && ($0.deadline ?? .max) <= time }
        let due = reports.take(dueBy: time, ending: ending.map { job in (job.request, { job.system.progress.finish() }) })
        work.lastChange = zl_mark()
        let moved = zl_skip(milliseconds) != 0
        precondition(moved, "the clock of the jobs did not move")
        reports.give(due)
        return true
    }

    var givesWay: Bool { zl_gives_way() != 0 }
    func clock() -> UInt64 { zl_clock() }

    func endOverdue() { endOverdue(at: zl_clock()) }

    /// Stop each job whose deadline has passed, wherever it is, and answer
    /// `Timeout` for those the page still waits for.
    func endOverdue(at now: UInt64) {
        work.timer?.invalidate()
        work.timer = nil
        if let first = work.schedule.due(at: now) { work.jobs[first]?.work?.count(.mainWake) } else { work.idleWakes += 1 }
        context.fromTimer {
            while let id = work.schedule.due(at: now), let job = work.jobs[id] {
                job.timing?.waited = work.schedule.hasWaited(id)
                if let (from, commands) = work.schedule.timedOut(id) {
                    // What the job sent in time comes before the end.
                    takeUpdates(of: job)
                    work.requested.removeValue(forKey: job.id)
                    reports.end(job.request, { job.system.progress.finish() }) {
                        job.isUnsaved = true
                        left(job, from, commands, "timed out", outcome: .timeout)
                        context.answer(job.request, tag: 7, [], .last(.timeout))
                    }
                } else if let (from, commands) = work.schedule.overran(id) {
                    left(job, from, commands, "finishing job overran", outcome: .cancelled)
                }
            }
        }
        setTimer()
        pumpWork()
    }

    /// The page released these file tokens: no prepared state keyed on one
    /// outlives it (a busy holder lets go when its job answers).
    func releaseStates(_ tokens: [UInt64]) {
        guard !tokens.isEmpty else { return }
        perform(work.schedule.release(tokens))
    }

    func stopStarting() {
        work.closed = true
        letQuitWithoutPage()
        // Only those that save still matter to anybody.
        guard isSaving else { return }
        for (id, job) in work.jobs where !saves(job) {
            guard let (worker, commands) = work.schedule.quit(id) else { continue }
            work.requested.removeValue(forKey: id)
            left(job, .running(worker), commands, "stopped by the quit", outcome: .cancelled)
        }
        setTimer()
    }

    /// Teardown: every worker is stopped and every waiting job dropped;
    /// nothing a worker answers afterwards is delivered. The temporary files
    /// builders wrote are removed.
    func teardown() {
        for (job, _) in (work.heldAnswers?.answers ?? [:]).values { job.timing?.record(outcome: .cancelled) }
        work.heldAnswers = nil
        for job in work.requested.values { job.system.progress.finish() }
        reports.teardown()
        work.timer?.invalidate()
        work.timer = nil
        let cutoff = Observe.current?.now()
        for stopped in work.stoppedJobs.values {
            stopped.timing?.record(outcome: stopped.outcome, cutoff: cutoff)
            stopped.claim.finish()
        }
        work.stoppedJobs.removeAll()
        let commands = work.schedule.teardown()
        for case .stop(_, job: let id?) in commands {
            guard let job = work.jobs.removeValue(forKey: id) else { continue }
            job.stream?.close()
            Observe.current?.writer.gauges.workers(-1)
            job.timing?.record(outcome: .cancelled, cutoff: cutoff)
            finished(job)
        }
        for job in work.jobs.values { job.timing?.record(outcome: .cancelled, cutoff: cutoff) }
        work.jobs.removeAll()
        work.requested.removeAll()
        if !commands.isEmpty { context.trace("workers: \(commands.count) stopped at teardown") }
        perform(commands)
        TempFile.removeAll()
    }
}
