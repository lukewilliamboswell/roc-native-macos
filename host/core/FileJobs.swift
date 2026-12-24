import Foundation
import Synchronization

/// A piece of work that blocks, such as on a file, and whether it still moves.
package final class FileJob: Sendable {
    private static let made = Atomic<UInt64>(0)

    /// Jobs are told apart by this. An address can be used again.
    fileprivate let serial = FileJob.made.add(1, ordering: .relaxed).newValue
    private let cancelled = Atomic(false)
    private let steps = Atomic<UInt64>(0)
    private let computing = Atomic(false)
    /// Where the job counts what it does, or nil when nobody asks.
    package let work: RequestWork?
    /// The list that this job is one of. To cancel that cancels this.
    private let list: FileJob?
    /// Runs once the job has stopped moving, or can't begin because every place
    /// and every spare has such a job. It can run twice, on any thread, and also
    /// when the job ends meanwhile.
    fileprivate let onStall: (@Sendable () -> Void)?

    package init(counting work: RequestWork? = nil, onStall: (@Sendable () -> Void)? = nil) {
        self.work = work
        self.onStall = onStall
        list = nil
    }

    fileprivate init(in list: FileJob) {
        self.list = list
        work = list.work
        onStall = nil
    }

    package func cancel() { cancelled.store(true, ordering: .relaxed) }

    package var isCancelled: Bool { cancelled.load(ordering: .relaxed) || list?.isCancelled == true }

    /// The work calls this before each step that can block. False when it
    /// must stop.
    package func next() -> Bool {
        steps.add(1, ordering: .relaxed)
        return !isCancelled
    }

    /// Do work that needs only the processor and memory. It can take long and still ends, so the
    /// job doesn't count as stalled, and no later one passes it. Never wait here for a volume or another process.
    package func compute<Answer>(_ work: () -> Answer) -> Answer {
        _ = next()
        computing.store(true, ordering: .relaxed)
        defer {
            computing.store(false, ordering: .relaxed)
            _ = next()
        }
        return work()
    }

    fileprivate var isComputing: Bool { computing.load(ordering: .relaxed) }

    /// Grows with each step.
    package var progress: UInt64 { steps.load(ordering: .relaxed) }
}

/// Runs work that blocks on a concurrent queue, a few jobs at a time and in the
/// order given. The system can't interrupt a call that waits for a volume
/// that is gone, so a job that has stopped moving gives its place to the next
/// one and keeps a spare until its call returns.
package final class FileJobs: Sendable {
    package typealias Work = @Sendable (FileJob) -> Void

    /// One job, or a list of them that starts in order.
    private struct Waiting {
        let job: FileJob
        let count: Int
        /// The next of them to start.
        var next = 0
        /// The job at a place, and its work.
        let make: @Sendable (Int) -> (job: FileJob, work: Work)
    }

    private struct Running {
        let job: FileJob
        var progress: UInt64?
        var stalled = false
    }

    private struct State {
        var running: [UInt64: Running] = [:]
        var stalled = 0
        var waiting: [UInt64: Waiting] = [:]
        /// The order of `waiting`. What was withdrawn leaves its place here.
        var order: [UInt64] = []
        var first = 0
        var watching = false

        /// Whether a job that must hear when it stalls still moves.
        var hasListener: Bool { running.values.contains { !$0.stalled && $0.job.onStall != nil } }
    }

    private let queue: DispatchQueue
    private let places: Int, spares: Int
    /// Calls back when it is time to look for stalled jobs.
    private let later: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let state = Mutex(State())

    package init(on queue: DispatchQueue, places: Int, spares: Int = 8, later: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil) {
        self.queue = queue
        self.places = places
        self.spares = spares
        self.later = later ?? { queue.asyncAfter(deadline: .now() + 1.0, execute: $0) }
    }

    package func add(_ job: FileJob = FileJob(), _ work: @escaping Work) {
        add(Waiting(job: job, count: 1) { _ in (job, work) })
    }

    /// Add `count` jobs that are cancelled together, with `list`. `work` is given
    /// the place of its own. A list waits as one, so a long one costs no more to
    /// add than a short one, and a job added after it starts after its last.
    package func add(_ list: FileJob = FileJob(), count: Int, _ work: @escaping @Sendable (Int, FileJob) -> Void) {
        guard count > 0 else { return }
        add(Waiting(job: list, count: count) { place in (FileJob(in: list), { work(place, $0) }) })
    }

    private func add(_ waiting: Waiting) {
        state.withLock {
            $0.waiting[waiting.job.serial] = waiting
            $0.order.append(waiting.job.serial)
        }
        advance()
        let job = waiting.job
        if let onStall = job.onStall, state.withLock({ isStuck($0) && $0.waiting[job.serial] != nil }) { onStall() }
    }

    /// Whether no job can begin until one of those that have stalled returns.
    private func isStuck(_ state: borrowing State) -> Bool {
        state.stalled == state.running.count && state.stalled >= places + spares
    }

    /// Cancel `job`. True when it had not started, and now never will.
    package func cancel(_ job: FileJob) -> Bool { withdraw(job) > 0 }

    /// Cancel `job`, or every job of a list. How many had not started, and now
    /// never will.
    package func withdraw(_ job: FileJob) -> Int {
        job.cancel()
        return state.withLock { state in
            state.waiting.removeValue(forKey: job.serial).map { $0.count - $0.next } ?? 0
        }
    }

    /// Whether `job` runs and has not given its place to another. Inside `FileJob.compute` it then
    /// keeps the place, so of the jobs that ask there, only as many go on as there are places.
    package func holdsPlace(_ job: FileJob) -> Bool { state.withLock { $0.running[job.serial]?.stalled == false } }

    package var load: (running: Int, stalled: Int, waiting: Int) {
        state.withLock { ($0.running.count, $0.stalled, $0.waiting.values.reduce(0) { $0 + $1.count - $1.next }) }
    }

    /// How many entries wait, where a list is one, for a test of what an add costs.
    package var entries: Int { state.withLock { $0.waiting.count } }

    /// Look for stalled jobs now, for a test that doesn't wait for the time.
    package func lookNow() { look() }

    private func advance() {
        let (started, watch) = state.withLock { state in
            var started: [(job: FileJob, work: Work)] = []
            while state.running.count - state.stalled < places, state.running.count < places + spares, let next = Self.pop(&state) {
                state.running[next.job.serial] = Running(job: next.job)
                started.append(next)
            }
            let watch = !state.watching && state.running.count > state.stalled && (!state.waiting.isEmpty || state.hasListener)
            if watch { state.watching = true }
            return (started, watch)
        }
        for (job, work) in started {
            queue.async { [self] in
                work(job)
                finish(job)
            }
        }
        if watch { later { [weak self] in self?.look() } }
    }

    private static func pop(_ state: inout State) -> (job: FileJob, work: Work)? {
        while state.first < state.order.count {
            let id = state.order[state.first]
            if let list = state.waiting[id] {
                state.waiting[id]!.next += 1
                let next = list.make(list.next)
                if list.next + 1 < list.count { return next }
                state.waiting.removeValue(forKey: id)
                leave(&state)
                return next
            }
            leave(&state)
        }
        state.order.removeAll()
        state.first = 0
        return nil
    }

    /// Go past the first of `order`.
    private static func leave(_ state: inout State) {
        state.first += 1
        if state.first > 1024, state.first > state.order.count / 2 {
            state.order.removeFirst(state.first)
            state.first = 0
        }
    }

    private func finish(_ job: FileJob) {
        state.withLock {
            if $0.running.removeValue(forKey: job.serial)?.stalled == true { $0.stalled -= 1 }
        }
        advance()
    }

    /// A job that took no step since the last look has stalled.
    private func look() {
        let stalled = state.withLock { state in
            state.watching = false
            var stalled: [FileJob] = []
            for (id, running) in state.running {
                let progress = running.job.progress
                if running.progress != progress || running.job.isComputing {
                    state.running[id]?.progress = progress
                    continue
                }
                if !running.stalled {
                    state.running[id]?.stalled = true
                    state.stalled += 1
                    stalled.append(running.job)
                }
            }
            if !stalled.isEmpty, isStuck(state) { stalled += state.waiting.values.map(\.job) }
            return stalled
        }
        for job in stalled { job.onStall?() }
        advance()
    }
}
