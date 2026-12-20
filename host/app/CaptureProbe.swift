/// Relates the shared engine-return timestamp to the capture's own origin.
/// The host consumes it before applying the batch, where layout callbacks
/// can start another turn and publish a new timestamp.
@MainActor
final class CaptureProbe: Probe {
    let session: Observe
    private(set) var engineDone: Int64 = 0

    init(_ session: Observe) { self.session = session }

    func engineReturned(batchBytes: Int, at: UInt64) {
        engineDone = Int64(HostClock.elapsed(from: session.origin, to: at))
    }
}
