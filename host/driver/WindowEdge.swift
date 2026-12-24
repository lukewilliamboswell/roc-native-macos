import AppKit
import HostCore

/// A spec's hand on the corner of a window.
///
/// AppKit hides a sidebar for lack of room only while a person resizes the
/// window, so the spec sends the mouse there. AppKit's own loop then takes one
/// event after another, and lays the window out between them.
@MainActor
private final class CornerDrag {
    private static let steps = 12
    private static let pace = 0.008
    /// How often the mouse stays where it is while AppKit still makes room.
    private static let holds = 40
    private let window: NSWindow
    private let from: NSPoint
    private let to: NSPoint
    private let width: CGFloat
    private var step = 0
    private var isDone = false

    init(_ window: NSWindow, by change: NSSize) {
        self.window = window
        width = window.frame.width + change.width
        from = NSPoint(x: window.frame.maxX - 2, y: window.frame.minY + 2)
        to = NSPoint(x: from.x + change.width, y: from.y - change.height)
    }

    /// A mouse says where it is in the window as the window is now.
    private func event(_ type: NSEvent.EventType, _ screen: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                           timestamp: HostClock.seconds(HostClock.now()), windowNumber: window.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
    }

    private func next() {
        step += 1
        let part = CGFloat(min(step, Self.steps)) / CGFloat(Self.steps)
        let place = NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
        // At the end AppKit first hides a side, and then makes the window as small as asked.
        let isThere = step > Self.steps && (abs(window.frame.width - width) < 1 || step > Self.steps + Self.holds)
        guard !isDone, let next = event(isThere ? .leftMouseUp : .leftMouseDragged, place) else { return }
        isDone = isThere
        NSApp.postEvent(next, atStart: false)
    }

    func run() {
        guard let down = event(.leftMouseDown, from) else { return }
        let timer = Timer(timeInterval: Self.pace, repeats: true) { _ in
            MainActor.assumeIsolated { self.next() }
        }
        RunLoop.main.add(timer, forMode: .common)
        // AppKit follows the mouse in here until it is up.
        window.sendEvent(down)
        timer.invalidate()
    }
}

extension WindowHost {
    /// Give the window this content size as a person does.
    func dragCorner(to usable: NSSize) {
        let now = usableContentSize
        let drag = CornerDrag(window, by: NSSize(width: usable.width - now.width, height: usable.height - now.height))
        drag.run()
        window.contentView?.layoutSubtreeIfNeeded()
    }
}
