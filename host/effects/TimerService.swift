import Foundation
import HostCore

@MainActor
final class TimerService: ServiceHandler {
    let kinds: [UInt16] = [3, 4]
    private let context: ServiceContext
    private let clock: any Clock<Duration>

    init(_ context: ServiceContext, clock: any Clock<Duration> = ContinuousClock()) {
        self.context = context
        self.clock = clock
    }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("a timer expects no handles or progress") }
        let ms = r.u32()
        let repeats = kind == 4
        guard !repeats || ms > 0 else { fatal("an interval needs a nonzero period") }
        guard let request = context.requests[id]?.request, !context.hold(id, repeats ? .interval(ms) : .timer(ms)) else { return }
        clock.startTimer(request, context: context, period: .milliseconds(ms), repeats: repeats)
        let count = context.requests.taskCount(for: kinds)
        context.probes.report { $0.timerCountChanged(count) }
    }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 4 }
    func holds(_ kind: UInt16) -> Bool { kinds.contains(kind) }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k > 0, let held = host.held else { return nil }
        let ms = UInt32(line.fields.first ?? "") ?? 0
        let problem: String?
        switch line.verb {
        case "tick-interval": problem = held.tickInterval(ms: ms, deliver: host.deliverHeld)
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
        let first = now.advanced(by: period)
        context.requests.start(request) { [context] in
            var deadline = first
            repeat {
                do { try await sleep(until: deadline, tolerance: .zero) } catch { return }
                guard !Task.isCancelled, context.requests.contains(request) else { return }
                context.woke(request)
                let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
                var body: [UInt8] = []
                Wire.putI64(&body, timestamp)
                context.answer(request, tag: 5, body, last: !repeats, timer: true)
                // A stalled main actor cannot emit catch-up ticks.
                let resumed = now
                deadline = max(deadline, resumed).advanced(by: period)
            } while repeats && !Task.isCancelled
        }
    }
}
