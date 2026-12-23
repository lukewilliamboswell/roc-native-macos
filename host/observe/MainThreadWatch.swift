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

    /// How long one piece of work was seen in each state. A thread that is
    /// queued for a processor counts as working. `unseen` is time in which
    /// the sampler itself ran too late to look.
    struct Span: Equatable, Sendable {
        let work: Work
        let start: Int64
        var end: Int64
        var working: Int64 = 0
        var waiting: Int64 = 0
        /// The part of `waiting` in which the engine and Roc ran.
        var engineWaiting: Int64 = 0
        var recorder: Int64 = 0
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

    private enum Seen { case working, waiting, engineWaiting, recorder, unknown }

    private struct Progress {
        var work = Work()
        var opened: Int64 = 0
        var looked: Int64 = 0
        var span: Span?

        mutating func look(at now: Int64, on next: Work, read: () -> Seen) -> (ended: Span?, sleep: Int64) {
            var ended: Span?
            if next != work {
                ended = span
                self = Progress(work: next, opened: now, looked: now)
            }
            guard work.isOpen else { return (ended, idle) }
            guard now - opened >= patience else {
                looked = now
                return (ended, patience)
            }
            var open = span ?? Span(work: work, start: looked, end: looked)
            let elapsed = now - open.end
            let seen = min(elapsed, 2 * (span == nil ? patience : interval))
            switch read() {
            case .working: open.working += seen
            case .waiting: open.waiting += seen
            case .engineWaiting:
                open.waiting += seen
                open.engineWaiting += seen
            case .recorder: open.recorder += seen
            case .unknown: open.unseen += seen
            }
            open.unseen += elapsed - seen
            open.end = now
            if ended == nil, now - open.start >= longest {
                ended = open
                span = Span(work: work, start: now, end: now)
            } else {
                span = open
            }
            return (ended, interval)
        }

        mutating func close() -> Span? {
            defer { self = Progress() }
            guard let span, span.end > span.start else { return nil }
            return span
        }
    }

    private let wait = Atomic<Int64>(0)
    private let tick = Atomic<Int64>(0)
    private let turn = Atomic<Int64>(0)
    private let kind = Atomic<Int64>(0)
    private let engine = Atomic<Bool>(false)
    private let recorder = Atomic<Bool>(false)
    /// The sampler sleeps until something opens.
    private let parked = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    /// Each is followed as a whole, so many short turns add up in their tick,
    /// and many short ticks in their input wait.
    private let progress = Mutex((wait: Progress(), tick: Progress(), turn: Progress()))

    func waitOpened(at: Int64) {
        wait.store(max(1, at), ordering: .sequentiallyConsistent)
        opened()
    }

    func waitClosed() { wait.store(0, ordering: .relaxed) }

    func exchangeTick(_ id: Int64) -> Int64 {
        let outer = tick.exchange(id, ordering: .sequentiallyConsistent)
        if id != 0 { opened() }
        return outer
    }

    struct Turn: Sendable {
        var id: Int64 = 0
        var kind: Int64 = 0
        var engine = false
    }

    /// A turn starts in its engine. A turn that it interrupted comes back as
    /// it was.
    func exchangeTurn(_ next: Turn) -> Turn {
        let outer = Turn(id: turn.exchange(next.id, ordering: .sequentiallyConsistent),
                         kind: kind.exchange(next.kind, ordering: .relaxed),
                         engine: engine.exchange(next.engine, ordering: .relaxed))
        if next.id != 0 { opened() }
        return outer
    }

    func engineReturned() { engine.store(false, ordering: .relaxed) }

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
            if current.isOpen, parked.exchange(false, ordering: .relaxed) { return }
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

    private var current: Work {
        Work(wait: wait.load(ordering: .sequentiallyConsistent), tick: tick.load(ordering: .sequentiallyConsistent),
             turn: turn.load(ordering: .sequentiallyConsistent), kind: kind.load(ordering: .relaxed))
    }

    /// Look once. Gives the spans that ended, and how long to sleep until the
    /// next look.
    func look(at now: Int64, read: () -> State) -> (ended: [Span], sleep: Int64) {
        let work = current
        let turn = work.turn == 0 ? Work() : Work(tick: work.tick, turn: work.turn, kind: work.kind)
        var state: Seen?
        func once() -> Seen {
            if let state { return state }
            let seen: Seen = switch read() {
            case .working: .working
            case .waiting: recorder.load(ordering: .relaxed) ? .recorder : engine.load(ordering: .relaxed) ? .engineWaiting : .waiting
            case .unknown: .unknown
            }
            state = seen
            return seen
        }
        return progress.withLock { progress in
            let looks = [progress.wait.look(at: now, on: Work(wait: work.wait), read: once),
                         progress.tick.look(at: now, on: Work(tick: work.tick), read: once),
                         progress.turn.look(at: now, on: turn, read: once)]
            return (looks.compactMap(\.ended), looks.map(\.sleep).min() ?? Self.idle)
        }
    }

    /// The spans that are still open, when the recording stops.
    func close() -> [Span] {
        progress.withLock { [$0.wait.close(), $0.tick.close(), $0.turn.close()].compactMap { $0 } }
    }
}
