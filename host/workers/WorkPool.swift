import AppKit
import HostCore
import HostObserve
import RocABI
import RocHost

/// One job in flight, on the main thread.
@MainActor
final class WorkJob {
    let request: ServiceRequest
    var id: UInt32 { request.id }
    let task: String
    let payload: [UInt8]
    let handles: SentHandles
    let prepared: (key: PrepKey, prepare: [UInt8], handles: SentHandles)?
    let memoryLimit: Int
    private let performed = zl_clock()
    let timing: WorkerJobTiming?
    /// Where the job counts what it does, or nil when nobody asks.
    let work: RequestWork?
    /// A cancelled job that finishes. The revoked request has no reply, and
    /// its worker still owes its native completion to await-work.
    var finishingClaim: Pending.Request?

    var elapsedMS: UInt64 { HostClock.elapsed(from: performed, to: zl_clock()) / 1_000_000 }
    func end(after milliseconds: UInt32) -> UInt64 { performed + UInt64(milliseconds) * 1_000_000 }

    init(request: ServiceRequest, task: String, payload: [UInt8], handles: SentHandles, prepared: (key: PrepKey, prepare: [UInt8], handles: SentHandles)?,
         memoryLimit: Int, token: ObservedEffect?, work: RequestWork?) {
        self.request = request
        self.task = task
        self.payload = payload
        self.handles = handles
        self.prepared = prepared
        self.memoryLimit = memoryLimit
        self.work = work
        timing = token.map { WorkerJobTiming($0, task: task) }
    }
}

/// Answers that a spec holds, in the order in which they came.
struct HeldAnswers {
    private var order: [WorkerSchedule.JobID] = []
    private var answers: [WorkerSchedule.JobID: (job: WorkJob, outcome: JobOutcome)] = [:]

    var count: Int { answers.count }
    var inOrder: [(job: WorkJob, outcome: JobOutcome)] { order.compactMap { answers[$0] } }

    mutating func append(_ job: WorkJob, _ outcome: JobOutcome) {
        order.append(job.request.sequence)
        answers[job.request.sequence] = (job, outcome)
    }

    mutating func remove(_ job: WorkJob) -> JobOutcome? {
        answers.removeValue(forKey: job.request.sequence)?.outcome
    }
}

/// The worker pool: the workers and the jobs that its schedule names. The
/// schedule decides and `WorkService` carries it out. Main thread only.
@MainActor
final class WorkPool {
    /// The longest a request may run (design.md: ten minutes).
    static let maxTimeoutMs: UInt32 = 600_000

    /// At most one job computes per core but the main thread's (the UI keeps
    /// a core), at least one and at most eight (roc-signals' default
    /// `maxWorkers`). A job that waits does not count. `ROC_WORKERS` sets the limit, as does a spec's
    /// `(worker-pool N)` before the first job.
    var schedule = WorkerSchedule(limit: Settings.current.workers)

    /// The jobs the page still waits for, by their request's id.
    var requested: [UInt32: WorkJob] = [:]
    /// Every job in the schedule, with those that only finish.
    var jobs: [WorkerSchedule.JobID: WorkJob] = [:] {
        didSet { if jobs.isEmpty { noJobs(true) } }
    }
    var workers: [WorkerSchedule.WorkerID: WorkerThread] = [:]
    let waits = WaitBoard()
    let memory = JobMemory()
    /// The mark of the last thing that can have freed what a job looks for.
    var lastChange = zl_mark()
    /// How many resources had closed at that mark.
    var lastClosed = 0
    /// The clock of the jobs stands still until a spec moves it.
    var isClockHeld = false
    // A stopped worker can still be running. Keep its timing until its
    // coroutine ends or the host tears down, independently of the wire id.
    // Until then `await-work` waits for it too.
    fileprivate var stoppedJobs: [WorkerSchedule.WorkerID: (timing: WorkerJobTiming?, work: RequestWork?, outcome: ObserveOutcome, claim: Pending.Request)] = [:]
    /// The answers that a spec holds, or nil when it holds none. Their jobs have
    /// ended and left the schedule.
    var heldAnswers: HeldAnswers?
    /// An answer of these left the hold because the app cancelled its job.
    fileprivate var heldThenCancelled = 0
    private var jobsEnded: ((Bool) -> Void)?
    /// One timer, for the earliest deadline of any job.
    fileprivate var timer: Timer?
    fileprivate var timerDeadline: UInt64 = 0
    var pumpQueued = false
    /// Wakes of the pool that found nothing to do.
    var idleWakes: Int64 = 0
    /// The app is about to end, so the jobs that wait never start.
    var closed = false

    /// Whether a wait can change what the pool does. A closed one places no job.
    var heedsWaits: Bool { !closed && schedule.heedsWaits }

    init() { schedule.record = Observe.current?.workerPool() }

    /// Wait until no job runs or waits for a worker. False when that takes
    /// longer than `limit`, or as soon as `isStuck` says that it never ends.
    func settled(within limit: TimeInterval = 30, unless isStuck: @escaping @MainActor () -> Bool) async -> Bool {
        if jobs.isEmpty { return true }
        let timeout = Timer(timeInterval: limit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.noJobs(false) }
        }
        let look = Timer(timeInterval: 0.005, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if isStuck() { self?.noJobs(false) } }
        }
        for timer in [timeout, look] { RunLoop.main.add(timer, forMode: .common) }
        defer { for timer in [timeout, look] { timer.invalidate() } }
        return await withCheckedContinuation { continuation in
            jobsEnded = { continuation.resume(returning: $0) }
        }
    }

    private func noJobs(_ ended: Bool) {
        jobsEnded?(ended)
        jobsEnded = nil
    }

    /// The schedule's counts, with an answer that the app cancelled while a
    /// spec held it among the dropped ones.
    var counts: WorkerSchedule.Counts {
        var counts = schedule.counts
        counts.answered -= heldThenCancelled
        counts.dropped += heldThenCancelled
        return counts
    }

    var summary: String {
        return "workers: limit \(schedule.limit), \(schedule.live) live, \(schedule.running) running, \(schedule.asleep) waiting, \(schedule.waiting) queued; \(counts.started) started, \(counts.answered) answered, \(counts.lost) lost, \(counts.stopped) stopped, \(counts.timedOut) timed out, \(counts.dropped) dropped"
    }
}

extension WorkService {
    // MARK: Placement

    func submit(_ job: WorkJob, finish: Bool, timeoutMs: UInt32) {
        let id = job.request.sequence
        work.requested[job.id] = job
        work.jobs[id] = job
        work.schedule.submit(id, key: job.prepared?.key, finish: finish,
                             deadline: timeoutMs > 0 ? job.end(after: timeoutMs) : nil,
                             lastEnd: job.end(after: WorkPool.maxTimeoutMs))
        setTimer()
        // After the batch: a CANCEL later in it still wins over a free worker.
        pumpSoon(for: job)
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
        work.waits.listen(work.heedsWaits)
        perform(commands)
    }

    /// Bring the schedule up to where the jobs are.
    @discardableResult
    func heedWaits() -> [WaitBoard.Change] {
        let changes = work.waits.take()
        for change in changes { apply(change) }
        work.waits.listen(work.heedsWaits)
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
                work.workers[id] = WorkerThread(seq: id, waits: work.waits, memory: work.memory) { [weak self] worker, reply in
                    MainActorFIFO.shared.post { self?.workerReplied(worker, reply) }
                }
                context.trace("worker \(id): started (limit \(work.schedule.limit))")
            case .run(let id, let worker, let mode):
                post(work.jobs[id]!, to: work.workers[worker]!, mode)
            case .forget(let id):
                work.workers[id]!.send(.forget)
                context.trace("worker \(id): state released")
            case .stop(let id, _):
                work.workers.removeValue(forKey: id)?.stop()
            }
        }
    }

    private func post(_ job: WorkJob, to worker: WorkerThread, _ mode: WorkerSchedule.Mode) {
        Observe.current?.writer.gauges.workers(1)
        let order = JobOrder(id: job.request.sequence, task: job.task, mode: mode, payload: job.payload, handles: job.handles,
                             prepare: job.prepared?.prepare ?? [], prepareHandles: job.prepared?.handles ?? .none,
                             maxOutput: Settings.current.maxOutputBytes, memoryLimit: job.memoryLimit, timing: job.timing,
                             work: job.work)
        context.trace("work \(job.id) \(job.task): \(mode.name) on worker \(worker.seq)")
        if let timing = job.timing {
            timing.waited = work.schedule.hasWaited(job.request.sequence)
            timing.started = timing.token.now()
            context.observe(job.id)?.step(.post, at: timing.started)
        }
        worker.send(.run(order))
    }

    // MARK: Answers

    /// A worker's reply, on the main thread. The schedule says whether the
    /// answer still counts, and it enters Roc only while its request is the
    /// one in flight. A stopped worker's retirement can still close its
    /// timing record.
    func workerReplied(_ worker: WorkerThread, _ reply: WorkerReply) {
        // A worker notes its waits before it replies, but their message can come
        // later than this one.
        let changes = heedWaits()
        // So can an answer or an end.
        if case .waits = reply {} else { work.lastChange = zl_mark() }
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
        case .waits:
            // Another reply can have brought these changes already.
            if let first = changes.first, let counts = work.jobs[first.job]?.work ?? work.stoppedJobs[first.worker]?.work {
                counts.count(.mainWake)
            } else {
                work.idleWakes += 1
            }
            pumpWork()
        case .answered(let sequence, let outcome):
            guard work.workers[worker.seq] === worker, let job = work.jobs[sequence] else {
                work.stoppedJobs[worker.seq]?.work?.count(.mainWake)
                return context.trace("worker \(worker.seq): reply after it was stopped: dropped")
            }
            job.work?.count(.mainWake)
            var held = false, lost = true
            switch outcome {
            case .done(_, _, let holds): (held, lost) = (holds, false)
            case .lost(_, _, let holds): held = holds
            }
            let (verdict, commands) = work.schedule.answered(sequence, by: worker.seq, held: held, lost: lost)
            guard verdict != .stale else { fatal("worker \(worker.seq) answered a job that it does not hold") }
            work.jobs.removeValue(forKey: sequence)
            defer { job.finishingClaim?.finish() }
            Observe.current?.writer.gauges.workers(-1)
            perform(commands)
            if verdict == .deliver, work.heldAnswers != nil {
                work.heldAnswers?.append(job, outcome)
            } else {
                answer(job, outcome, verdict)
            }
            setTimer()
            pumpWork()
        }
    }

    /// Bring the schedule up to where the job is. A job that parked and resumed
    /// in between did so at least once, which lets a queued job start.
    private func apply(_ change: WaitBoard.Change) {
        func pass(parked: Bool) {
            if parked {
                work.schedule.parked(change.job, on: change.worker)
            } else {
                perform(work.schedule.resumed(change.job, on: change.worker))
            }
        }
        if work.schedule.isAsleep(change.job) != change.parked {
            pass(parked: change.parked)
        } else if change.turned {
            pass(parked: !change.parked)
            pass(parked: change.parked)
        }
    }

    /// Give the app the answers that a spec held, in the order in which they
    /// came, as one group.
    func releaseHeldAnswers(_ together: (() -> Void) -> Void) {
        let held = work.heldAnswers?.inOrder ?? []
        work.heldAnswers = nil
        together { for (job, outcome) in held { answer(job, outcome, .deliver) } }
    }

    private func answer(_ job: WorkJob, _ outcome: JobOutcome, _ verdict: WorkerSchedule.Verdict) {
        let current = verdict == .deliver
        if current {
            work.requested.removeValue(forKey: job.id)
            context.observe(job.id)?.accept(outcome.observed, ended: job.timing?.endedAt)
        }
        switch outcome {
        case .done(let output, let handles, _) where current:
            context.trace("work \(job.id) \(job.task): answered in \(job.elapsedMS) ms (\(output.count) bytes, \(handles.count) handles)")
            deliverWork(job.request, output, handles) { job.timing?.record(outcome: $0) }
        case .done:
            job.timing?.record(outcome: .cancelled)
            context.trace("work \(job.id) \(job.task): finished after it was cancelled; answer dropped")
        case .lost(let code, let message, _):
            job.timing?.record(outcome: current ? outcome.observed : .cancelled)
            let fault = WorkFault.of(code)
            guard current else {
                return context.trace("work \(job.id) \(job.task): lost [\(fault.name)] after it was cancelled; dropped")
            }
            context.say("roc worker fault [\(fault.name)] in task \"\(job.task)\": \(message)")
            context.answer(job.request, tag: 11, [fault.rawValue], last: true)
        }
    }

    // MARK: Cancellation, timeouts, teardown

    /// `CANCEL` of a job: a waiting job is dropped; a running one is stopped
    /// (its worker discarded and replaced), or with `on_cancel: Finish` runs
    /// on until its end bound and its answer is dropped. Returns whether `id`
    /// was a job.
    func cancel(_ id: UInt32) -> Bool {
        guard let job = work.requested[id] else { return false }
        if let outcome = work.heldAnswers?.remove(job) {
            if case .lost = outcome {} else { work.heldThenCancelled += 1 }
            work.requested.removeValue(forKey: id)
            job.timing?.record(outcome: .cancelled)
            context.trace("work \(id) \(job.task): cancelled while a spec held its answer; dropped")
            return true
        }
        let sequence = job.request.sequence
        job.timing?.waited = work.schedule.hasWaited(sequence)
        guard let (from, commands) = work.schedule.cancel(sequence) else { return false }
        work.requested.removeValue(forKey: id)
        if work.schedule.isFinishing(sequence) {
            job.finishingClaim = context.requests.claimWork()
            context.trace("work \(id) \(job.task): cancelled; finishing")
        } else {
            left(job, from, commands, "cancelled", outcome: .cancelled)
        }
        setTimer()
        pumpSoon(for: job)
        return true
    }

    /// A job left the schedule without an answer.
    private func left(_ job: WorkJob, _ from: WorkerSchedule.Departure, _ commands: [WorkerSchedule.Command],
                      _ why: String, outcome: ObserveOutcome) {
        work.jobs.removeValue(forKey: job.request.sequence)
        switch from {
        case .waiting:
            job.timing?.record(outcome: outcome)
            context.trace("work \(job.id) \(job.task): \(why) while waiting")
        case .running(let id):
            job.timing?.stopRequested = job.timing?.token.now()
            work.stoppedJobs[id] = (job.timing, job.work, outcome, context.requests.claimWork())
            Observe.current?.writer.gauges.workers(-1)
            job.finishingClaim?.finish()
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
    func isAtRest() -> Bool {
        // First, because a wait that ends is on the board before it counts as settled.
        let settled = zl_settled(work.lastChange) != 0
        guard !work.pumpQueued, context.requests.outstanding.posted == 0, work.stoppedJobs.isEmpty, HandleClosing.isIdle,
              work.waits.noneElsewhere else {
            work.lastChange = zl_mark()
            return false
        }
        // One can have closed since the last call. The count comes before the mark,
        // so another that ends in between is seen the next time.
        let closed = HandleClosing.closed
        guard closed == work.lastClosed else {
            work.lastClosed = closed
            work.lastChange = zl_mark()
            return false
        }
        // Nobody told the main thread of a wait that did not matter to it. One that
        // begins now is of a job that runs, and one that ended is not settled.
        // The pump takes the board again and can start a job, so this decides by
        // what it knew before, and then asks whether that still holds.
        let changes = heedWaits()
        let rested = settled && changes.allSatisfy(\.onlyLooked) && work.schedule.running == work.schedule.asleep
        if !changes.isEmpty { pumpWork() }
        return rested && work.schedule.running == work.schedule.asleep
    }

    /// Whether only the clock can end what the page waits for.
    var waitsForClock: Bool {
        // Each job holds one claim, and so does each held answer. More of them
        // are of something else.
        let claims = context.requests.outstanding.claims - (work.heldAnswers?.count ?? 0)
        guard work.isClockHeld, !work.jobs.isEmpty, (1...work.jobs.count).contains(claims) else { return false }
        return isAtRest()
    }

    func holdClock() {
        work.isClockHeld = true
        zl_hold(1)
    }

    func moveClock(by milliseconds: UInt64) -> Bool {
        work.lastChange = zl_mark()
        return zl_skip(milliseconds) != 0
    }

    func endOverdue() { endOverdue(at: zl_clock()) }

    /// Stop each job whose deadline has passed, wherever it is, and answer
    /// `Timeout` for those the page still waits for.
    func endOverdue(at now: UInt64) {
        work.timer?.invalidate()
        work.timer = nil
        if let first = work.schedule.due(at: now) { work.jobs[first]?.work?.count(.mainWake) } else { work.idleWakes += 1 }
        context.fromTimer {
            while let sequence = work.schedule.due(at: now), let job = work.jobs[sequence] {
                job.timing?.waited = work.schedule.hasWaited(sequence)
                if let (from, commands) = work.schedule.timedOut(sequence) {
                    work.requested.removeValue(forKey: job.id)
                    left(job, from, commands, "timed out", outcome: .timeout)
                    context.answer(job.request, tag: 7, [], last: true)
                } else if let (from, commands) = work.schedule.overran(sequence) {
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

    func stopStarting() { work.closed = true }

    /// Teardown: every worker is stopped and every waiting job dropped;
    /// nothing a worker answers afterwards is delivered. The temporary files
    /// builders wrote are removed.
    func teardown() {
        for (job, _) in work.heldAnswers?.inOrder ?? [] { job.timing?.record(outcome: .cancelled) }
        work.heldAnswers = nil
        work.timer?.invalidate()
        work.timer = nil
        let cutoff = Observe.current?.now()
        for stopped in work.stoppedJobs.values {
            stopped.timing?.record(outcome: stopped.outcome, cutoff: cutoff)
            stopped.claim.finish()
        }
        work.stoppedJobs.removeAll()
        let commands = work.schedule.teardown()
        for case .stop(_, job: let sequence?) in commands {
            guard let job = work.jobs.removeValue(forKey: sequence) else { continue }
            Observe.current?.writer.gauges.workers(-1)
            job.timing?.record(outcome: .cancelled, cutoff: cutoff)
            job.finishingClaim?.finish()
        }
        for job in work.jobs.values { job.timing?.record(outcome: .cancelled, cutoff: cutoff) }
        work.jobs.removeAll()
        work.requested.removeAll()
        if !commands.isEmpty { context.trace("workers: \(commands.count) stopped at teardown") }
        perform(commands)
        TempFile.removeAll()
    }
}
