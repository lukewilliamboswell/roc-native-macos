import Foundation
import Synchronization

/// Follows whether the main thread works or waits while input waits for it,
/// and while one piece of its work stays open. The main thread publishes what it is doing, and the
/// sampler reads its state from outside, so a hang is recorded too.
final class MainThreadWatch: Sendable {
    /// One input wait, one tick or one turn, and zero for the others. A turn
    /// also names its tick.
    struct Work: Equatable, Sendable {
        var wait: Int64 = 0
        var tick: Int64 = 0
        var turn: Int64 = 0
        var kind: Int64 = 0

        var isOpen: Bool { wait != 0 || tick != 0 || turn != 0 }
    }

    enum State: Sendable { case working, waiting, unknown }

    /// Processor time so far, of the main thread and of the app's other
    /// threads together. The recorder's is in neither.
    struct Times: Equatable, Sendable {
        var main: Int64 = 0
        var others: Int64 = 0
    }

    /// How long one piece of work was seen in each state. A thread that is
    /// queued for a processor counts as working. `unseen` is time in which
    /// the sampler itself ran too late to look.
    struct Span: Equatable, Sendable {
        let work: Work
        let start: Int64
        var end: Int64
        var working: Int64 = 0
        /// The part of `working` in which the thread was queued and the app's
        /// own threads had the processors.
        var own: Int64 = 0
        /// The part of `own` in which the engine and Roc ran.
        var engineOwn: Int64 = 0
        var waiting: Int64 = 0
        /// The part of `waiting` in which the engine and Roc ran.
        var engineWaiting: Int64 = 0
        var recorder: Int64 = 0
        /// A run loop inside this work ran, whose own work is followed apart.
        var suspended: Int64 = 0
        var unseen: Int64 = 0
    }

    /// With nothing open the sampler looks no sooner than this, unless a row
    /// of `samples` is due.
    static let idle: Int64 = 100_000_000
    /// Work that ends sooner has nothing to judge, so it costs no samples.
    static let patience: Int64 = 20_000_000
    static let interval: Int64 = 5_000_000
    /// A process that is killed keeps what was committed before.
    static let longest: Int64 = 500_000_000
    /// macOS adds a running thread's time when its turn on a core ends, which
    /// can take 10 ms. Times are compared over several of those.
    private static let settles: Int64 = 50_000_000

    private enum Seen { case working, engineWorking, waiting, engineWaiting, recorder, suspended, unknown }

    /// Where the comparison of processor times began, and what was charged before.
    private struct Mark {
        var at: Int64
        var times: Times
        var working: Int64 = 0
        var engineWorking: Int64 = 0
        var own: Int64 = 0
        var engineOwn: Int64 = 0
    }

    private struct Progress {
        var work = Work()
        var opened: Int64 = 0
        var span: Span?
        var engineWorking: Int64 = 0
        var mark = Mark(at: 0, times: Times())

        mutating func look(at now: Int64, on next: Work, times: Times, cores: Int64, read: () -> Seen) -> (ended: Span?, sleep: Int64) {
            var ended: Span?
            if next != work {
                ended = span
                self = Progress(work: next, opened: now, mark: Mark(at: now, times: times))
            }
            guard work.isOpen else { return (ended, idle) }
            guard now - opened >= patience else { return (ended, patience) }
            var open = span ?? Span(work: work, start: opened, end: opened)
            let elapsed = now - open.end
            let seen = min(elapsed, 2 * (span == nil ? patience : interval))
            switch read() {
            case .working: open.working += seen
            case .engineWorking:
                open.working += seen
                engineWorking += seen
            case .waiting: open.waiting += seen
            case .engineWaiting:
                open.waiting += seen
                open.engineWaiting += seen
            case .recorder: open.recorder += seen
            case .suspended: open.suspended += seen
            case .unknown: open.unseen += seen
            }
            open.unseen += elapsed - seen
            open.end = now
            if open.suspended == (span?.suspended ?? 0), open.unseen == (span?.unseen ?? 0) {
                charge(&open, at: now, times: times, cores: cores)
            } else {
                // What the thread used here belongs to the work inside, or to
                // time in which nobody saw whether it waited.
                settle(open, at: now, times: times)
            }
            if ended == nil, now - open.start >= longest {
                ended = open
                span = Span(work: work, start: now, end: now)
                engineWorking = 0
                mark = Mark(at: now, times: times)
            } else {
                span = open
            }
            return (ended, interval)
        }

        /// Of the time in which the thread was ready and did not run, the app
        /// answers for the share of the processors that its own threads used.
        private mutating func charge(_ open: inout Span, at now: Int64, times: Times, cores: Int64) {
            let elapsed = now - mark.at
            guard elapsed > 0 else { return }
            let working = open.working - mark.working
            let share = min(1, max(0, Double(times.others - mark.times.others) / Double(elapsed * cores)))
            // Below zero, time that was still missing before arrived in the mean time.
            let own = Double(working - (times.main - mark.times.main)) * share
            let engine = working > 0 ? own * Double(engineWorking - mark.engineWorking) / Double(working) : 0
            open.own = min(open.working, max(0, mark.own + Int64(own)))
            open.engineOwn = min(open.own, max(0, mark.engineOwn + Int64(engine)))
            if elapsed >= settles { settle(open, at: now, times: times) }
        }

        private mutating func settle(_ open: Span, at now: Int64, times: Times) {
            mark = Mark(at: now, times: times, working: open.working, engineWorking: engineWorking, own: open.own, engineOwn: open.engineOwn)
        }

        mutating func close() -> Span? {
            defer { self = Progress() }
            guard let span, span.end > span.start else { return nil }
            return span
        }
    }

    /// What the main thread has open. A callback of AppKit can begin a tick
    /// inside a turn, and a run loop inside either.
    private struct Open {
        struct Entry {
            let work: Work
            /// The turn is in its engine and Roc.
            var engine = false
        }

        var wait: Int64 = 0
        var entries: [Entry] = []
        /// How many entries each inner run loop suspends, the innermost last.
        var suspended: [Int] = []

        init() {
            entries.reserveCapacity(16)
            suspended.reserveCapacity(8)
        }

        /// Shares no storage, so the main thread never has to copy its own.
        /// The lock is held here, so it only says when `copy` has too little room.
        func fill(_ copy: inout Open) -> Bool {
            guard entries.count <= copy.entries.capacity, suspended.count <= copy.suspended.capacity else { return false }
            copy.wait = wait
            copy.entries.removeAll(keepingCapacity: true)
            copy.entries.append(contentsOf: entries)
            copy.suspended.removeAll(keepingCapacity: true)
            copy.suspended.append(contentsOf: suspended)
            return true
        }

        mutating func grow() {
            entries.reserveCapacity(2 * entries.capacity)
            suspended.reserveCapacity(2 * suspended.capacity)
        }

        var isEmpty: Bool { wait == 0 && entries.isEmpty }

        mutating func end(_ work: (Work) -> Bool) {
            if let index = entries.lastIndex(where: { work($0.work) }) { entries.removeSubrange(index...) }
        }
    }

    private let open = Mutex(Open())
    private let recorder = Atomic<Bool>(false)
    /// The sampler sleeps until something opens.
    private let parked = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    /// Each is followed as a whole, so many short turns add up in their tick,
    /// and many short ticks in their input wait. What another suspends or
    /// holds up goes on being followed.
    private let progress = Mutex((wait: Progress(), stack: [Progress](), open: Open()))
    private let cores: Int64

    init(cores: Int = ProcessInfo.processInfo.activeProcessorCount) { self.cores = Int64(max(1, cores)) }

    func waitOpened(at: Int64) {
        open.withLock { $0.wait = max(1, at) }
        opened()
    }

    func waitClosed() { open.withLock { $0.wait = 0 } }

    func beginTick(_ id: Int64) {
        open.withLock { $0.entries.append(.init(work: Work(tick: id))) }
        opened()
    }

    func endTick(_ id: Int64) { open.withLock { $0.end { $0.tick == id && $0.turn == 0 } } }

    /// A turn starts in its engine.
    func beginTurn(_ id: Int64, kind: Int64) {
        open.withLock {
            let tick = $0.entries.last?.work.tick ?? 0
            $0.entries.append(.init(work: Work(tick: tick, turn: id, kind: kind), engine: true))
        }
        opened()
    }

    func endTurn(_ id: Int64) { open.withLock { $0.end { $0.turn == id } } }

    func engineReturned() {
        open.withLock {
            if let index = $0.entries.lastIndex(where: { $0.work.turn != 0 }) { $0.entries[index].engine = false }
        }
    }

    /// A run loop starts inside the open work, whose time then stands still.
    func suspend() { open.withLock { $0.suspended.append($0.entries.count) } }

    func resume() { open.withLock { _ = $0.suspended.popLast() } }

    private func opened() {
        if parked.load(ordering: .sequentiallyConsistent), parked.exchange(false, ordering: .relaxed) { wake.signal() }
    }

    /// Sleep until the next look. More than `patience` means that the last look
    /// found nothing open. Then this ends as soon as something opens, or at once
    /// when something opened since that look. It never lasts longer than `most`,
    /// when the next row of `samples` is due.
    func sleep(_ nanoseconds: Int64, atMost most: Int64) {
        if nanoseconds > Self.patience {
            parked.store(true, ordering: .sequentiallyConsistent)
            // If the exchange fails, whoever opened it has sent the signal.
            if open.withLock({ !$0.isEmpty }), parked.exchange(false, ordering: .relaxed) { return }
        }
        _ = wake.wait(timeout: .now() + Double(max(0, min(nanoseconds, most))) / 1_000_000_000)
        parked.store(false, ordering: .relaxed)
    }

    /// A wait for the recorder is no fault of the app.
    func waitForRecorder(_ wait: () -> Void) {
        let main = pthread_main_np() != 0
        if main { recorder.store(true, ordering: .relaxed) }
        wait()
        if main { recorder.store(false, ordering: .relaxed) }
    }

    /// Look once. Gives the spans that ended, and how long to sleep until the
    /// next look. `times` is asked for whenever something is open, since the
    /// time from its start is compared.
    func look(at now: Int64, read: () -> State, times: () -> Times = { Times() }) -> (ended: [Span], sleep: Int64) {
        progress.withLock { progress in
            while !self.open.withLock({ $0.fill(&progress.open) }) { progress.open.grow() }
            let open = progress.open
            let used = open.isEmpty ? Times() : times()
            let suspended = open.suspended.last ?? 0
            var state: State?
            func seen(engine: Bool) -> Seen {
                let main = state ?? read()
                state = main
                return switch main {
                case .working: engine ? .engineWorking : .working
                case .waiting: recorder.load(ordering: .relaxed) ? .recorder : engine ? .engineWaiting : .waiting
                case .unknown: .unknown
                }
            }
            // A tick and an input wait are in the engine when their last turn is.
            let inEngine = open.entries.last { $0.work.turn != 0 }?.engine ?? false
            var looks = [progress.wait.look(at: now, on: Work(wait: open.wait), times: used, cores: cores) { seen(engine: inEngine) }]
            for index in 0..<max(open.entries.count, progress.stack.count) {
                if index == progress.stack.count { progress.stack.append(Progress()) }
                let entry = index < open.entries.count ? open.entries[index] : nil
                looks.append(progress.stack[index].look(at: now, on: entry?.work ?? Work(), times: used, cores: cores) {
                    guard let entry, index >= suspended else { return .suspended }
                    return seen(engine: entry.work.turn == 0 ? inEngine : entry.engine)
                })
            }
            progress.stack.removeSubrange(open.entries.count...)
            return (looks.compactMap(\.ended), looks.map(\.sleep).min() ?? Self.idle)
        }
    }

    /// The spans that are still open, when the recording stops.
    func close() -> [Span] {
        progress.withLock { progress in
            defer { progress.stack = [] }
            return ([progress.wait.close()] + progress.stack.indices.map { progress.stack[$0].close() }).compactMap { $0 }
        }
    }
}
