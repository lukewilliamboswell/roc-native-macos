import AppKit

/// Ends a press for which a case sent no release. AppKit follows a press in a
/// run loop mode of its own until the mouse is up, so without a release the
/// case would hang.
@MainActor
final class PressLimit {
    static let seconds = 1.0

    private var timer: Timer?
    private var began: ContinuousClock.Instant?
    private var last: ContinuousClock.Instant?
    private(set) var problem: String?

    /// The timer costs a case that follows no press nothing, because it only runs
    /// in the mode in which AppKit follows one.
    init() {
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func follow() {
        let now = ContinuousClock.now
        // A gap means that an earlier press ended and this is another.
        if let last, now - last > .seconds(0.5) { began = nil }
        last = now
        guard let began else { return began = now }
        guard now - began > .seconds(Self.seconds) else { return }
        problem = "sent a press without its release, so AppKit waited for one. Post the .leftMouseUp before mouseDown."
        self.began = nil
        guard let release = NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: NSApp.currentEvent?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return }
        NSApp.postEvent(release, atStart: false)
    }
}
