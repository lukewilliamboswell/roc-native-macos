import AppKit

/// Ends a press for which a case sent no release. AppKit follows a press in a
/// run loop mode of its own until the mouse is up, so without a release the
/// case would hang.
@MainActor
final class PressLimit {
    private let seconds: Double
    private var timer: Timer?
    private var observer: CFRunLoopObserver?
    /// When the run loop last entered that mode. It stays inside while nothing
    /// arrives, and enters it again for each event and each press. So presses
    /// that follow one another don't add up, however slow the case is.
    private var entered = ContinuousClock.now
    private(set) var problem: String?

    /// The timer costs a case that follows no press nothing, because it only runs
    /// in the mode in which AppKit follows one.
    init(seconds: Double = 1) {
        self.seconds = seconds
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.entry.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.entered = .now }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
        self.observer = observer
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observer.map(CFRunLoopObserverInvalidate)
        observer = nil
    }

    private func follow() {
        guard ContinuousClock.now - entered > .seconds(seconds) else { return }
        problem = "sent a press without its release, so AppKit waited for one. Post the .leftMouseUp before mouseDown."
        entered = .now
        guard let release = NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: NSApplication.shared.currentEvent?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return }
        NSApplication.shared.postEvent(release, atStart: false)
    }
}
