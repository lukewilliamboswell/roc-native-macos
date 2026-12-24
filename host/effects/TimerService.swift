import Foundation
import HostCore

@MainActor
final class TimerService: ServiceHandler {
    static let once: UInt16 = 3
    private static let numbers = [once, 4]
    let kinds = numbers.map { ServiceKind.byItself($0) }
    private let context: ServiceContext
    private let clock: any Clock<Duration>

    init(_ context: ServiceContext, clock: any Clock<Duration> = ContinuousClock()) {
        self.context = context
        self.clock = clock
    }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("a timer expects no handles or progress") }
        let ms = r.u32()
        let repeats = kind == 4
        guard !repeats || ms > 0 else { fatal("an interval needs a nonzero period") }
        guard let request = context.requests[id]?.request, !context.hold(id, repeats ? .interval(ms) : .timer(ms)) else { return }
        clock.startTimer(request, context: context, period: .milliseconds(ms), repeats: repeats)
        let count = context.requests.taskCount(for: Self.numbers)
        context.probes.report { $0.timerCountChanged(count) }
    }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 4 }
    func holds(_ kind: UInt16) -> Bool { Self.numbers.contains(kind) }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k > 0, let held = host.held else { return nil }
        let ms = UInt32(line.fields.first ?? "") ?? 0
        let problem: String?
        switch line.verb {
        case "tick-interval":
            // Intervals that are due together share turns, as they do in the app.
            var refusal: String?
            host.answeringTogether(limit: .max) { refusal = held.tickInterval(ms: ms, deliver: host.deliverHeld) }
            problem = refusal
        case "fire-timer": problem = held.fireTimer(ms: ms, deliver: host.deliverHeld)
        default: return nil
        }
        if let problem { return .failed(problem, nil) }
        return .next
    }
}

private extension Clock where Duration == Swift.Duration {
    @MainActor
    func startTimer(_ request: ServiceRequest, context: ServiceContext, period: Duration, repeats: Bool) {
        wait(request, context: context, until: now.advanced(by: period), period: period, repeats: repeats)
    }

    /// Sleep off the main thread, and wake it once with all other posted work,
    /// so that input gets in before many timers. An interval sets its next
    /// deadline after its turn, so at most one tick waits.
    @MainActor
    private func wait(_ request: ServiceRequest, context: ServiceContext, until deadline: Instant,
                      period: Duration, repeats: Bool) {
        context.requests.start(offMain: request) {
            do { try await sleep(until: deadline, tolerance: .zero) } catch { return }
            MainActorFIFO.shared.post {
                guard context.requests.contains(request) else { return }
                context.woke(request)
                let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
                var body: [UInt8] = []
                Wire.putI64(&body, timestamp)
                context.answer(request, tag: 5, body, repeats ? .update : .last(.ok), timer: true)
                guard repeats, context.requests.contains(request) else { return }
                context.requests.stopTask(request)
                // A stalled main actor cannot emit catch-up ticks.
                wait(request, context: context, until: max(deadline, now).advanced(by: period), period: period, repeats: true)
            }
        }
    }
}
