import Foundation
import HostCore
import RocHost

/// When the page takes the updates of its streams: at once if it took none for a
/// frame, and otherwise a frame after the end of the pass that took the last. So
/// however fast jobs send, a stream has one turn a frame. One timer serves all
/// streams, and it runs only while one of them has an update to take.
@MainActor
final class StreamPace {
    /// It hears whether its frame's timer brought it, as the first of its pass.
    typealias Take = @MainActor @Sendable (Bool) -> Void
    /// A frame at 60 Hz, in nanoseconds.
    static let frame: UInt64 = 16_000_000

    private let queue: MainActorFIFO
    private let now: () -> UInt64
    private let later: (UInt64, @escaping MainActorFIFO.Job) -> Void
    private var due: [Take] = []
    private var next: UInt64 = 0
    /// The pass that took updates has yet to end.
    private var isEnding = false
    private var hasTimer = false

    init(queue: MainActorFIFO = .shared, now: @escaping () -> UInt64 = HostClock.now,
         later: @escaping (UInt64, @escaping MainActorFIFO.Job) -> Void = StreamPace.onTimer) {
        self.queue = queue
        self.now = now
        self.later = later
    }

    #if HOST_TEST
    var isDue: Bool { !due.isEmpty }
    #endif

    /// Take a stream's updates now or in the next frame, after the streams that
    /// asked before.
    func take(_ body: @escaping Take) {
        if due.isEmpty, !isEnding, now() >= next { return body(false) }
        due.append(body)
        startTimer()
    }

    /// The end of a pass that took updates starts it for those that wait by then.
    private func startTimer() {
        guard !due.isEmpty, !isEnding, !hasTimer else { return }
        hasTimer = true
        let now = now()
        later(next > now ? next - now : 0) { [weak self] in self?.timerFired() }
    }

    private func timerFired() {
        hasTimer = false
        // Another pass has taken updates since the timer started.
        guard !isEnding, now() >= next else { return startTimer() }
        let bodies = due
        due = []
        // Each is a job of its own, so that input gets in before many.
        for body in bodies { queue.post { [weak self] in body(self?.isEnding == false) } }
    }

    /// The page took updates. The next frame begins when this pass has ended.
    func took() {
        guard !isEnding else { return }
        isEnding = queue.atEndOfPass { [weak self] in self?.endFrame() }
        if !isEnding { endFrame() }
    }

    private func endFrame() {
        isEnding = false
        next = now() + Self.frame
        startTimer()
    }

    nonisolated static func onTimer(_ wait: UInt64, _ body: @escaping MainActorFIFO.Job) {
        MainActor.assumeIsolated {
            let timer = Timer(timeInterval: HostClock.seconds(wait), repeats: false) { _ in MainActor.assumeIsolated { body() } }
            RunLoop.main.add(timer, forMode: .common)
        }
    }
}
