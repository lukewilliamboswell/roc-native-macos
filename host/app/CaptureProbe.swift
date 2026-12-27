import HostCore
import HostObserve

/// Relates the shared engine-return timestamp to the capture's own origin.
/// The host consumes it before applying the batch, where layout callbacks
/// can start another turn and publish a new timestamp.
@MainActor
final class CaptureProbe: Probe {
    let session: Observe
    private(set) var engineDone: Int64 = 0
    // A resize can run an entire nested turn before layout returns.
    private var applications: [Int64?] = []
    var appliedAt: Int64? { applications.last ?? nil }

    func turnBegan(_ kind: TurnKind, at: UInt64) { applications.append(nil) }

    func batchApplied(commands: Int, nodesChanged: Int, at: UInt64) {
        guard !applications.isEmpty else { return }
        applications[applications.count - 1] = Int64(HostClock.elapsed(from: session.origin, to: at))
    }

    func turnEnded(at: UInt64) { _ = applications.popLast() }

    init(_ session: Observe) { self.session = session }

    func engineReturned(batchBytes: Int, at: UInt64) {
        engineDone = Int64(HostClock.elapsed(from: session.origin, to: at))
    }
}

extension Host {
    func observeTick(_ window: WindowHost?, activity: ObserveTick.Activity? = nil) -> ObserveTick? {
        guard let session = Observe.current else { return nil }
        let previous = observation
        if activity == nil, let previous, previous.paint, previous.isInCurrentRunLoop { return previous }
        observation = ObserveTick(session, window: window?.observationID ?? 0, activity: activity)
        return previous
    }

    func endTick(_ previous: ObserveTick?) {
        guard let observation, observation !== previous else { return }
        self.observation = previous
        observation.finish()
    }
}
