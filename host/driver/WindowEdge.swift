import AppKit
import HostCore
import HostObserve

/// A spec's hand on the corner of a window.
///
/// A sidebar hides for lack of room only while a person resizes the
/// window, so the spec sends the mouse there. AppKit's own loop then takes one
/// event after another, and lays the window out between them.
@MainActor
private final class CornerDrag {
    private static let steps = 12
    private static let pace = 0.008
    /// How long nothing moves before the window has stopped. AppKit takes a quarter
    /// of a second to hide a pane.
    private static let rest = 0.5
    private let window: NSWindow
    private let from: NSPoint
    private let to: NSPoint
    private let width: CGFloat
    /// Where the edges of the window and its panes are.
    private let edges: () -> [NSRect]
    /// The width of content that the page allows at the end of the drag, and the one that AppKit has asked for last.
    private let wanted: () -> CGFloat
    private let asked: () -> CGFloat?
    /// When and at which event AppKit last asked for another width.
    private var lastAsked: (width: CGFloat, step: Int)?
    private var last: [NSRect] = []
    private var looked = 0.0
    private var still = 0.0
    private var step = 0
    private var isDone = false
    /// Whether AppKit took the press for the start of a resize.
    private var hasResized = false
    /// The last event that AppKit's loop took from the queue.
    private var taken = "none"

    init(_ window: NSWindow, by change: NSSize, to wanted: @escaping () -> CGFloat, asked: @escaping () -> CGFloat?, edges: @escaping () -> [NSRect]) {
        self.window = window
        self.wanted = wanted
        self.asked = asked
        self.edges = edges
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

    /// What AppKit asked for last. Before the resize begins, that is from another drag.
    private var askedNow: CGFloat? { hasResized ? asked() : nil }
    private var hasAsked: Bool { askedNow.map { abs($0 - wanted()) < 1 } ?? false }

    /// Whether the window has stopped. While the Mac is too busy to move it, no time passes here.
    private func hasStopped() -> Bool {
        let now = HostClock.seconds(HostClock.now()), places = edges()
        still = places == last ? still + min(now - looked, 2 * Self.pace) : 0
        (last, looked) = (places, now)
        return still >= Self.rest
    }

    private func next() {
        step += 1
        hasResized = hasResized || window.inLiveResize
        if let width = askedNow, width != lastAsked?.width { lastAsked = (width, step) }
        if let event = NSApp.currentEvent {
            let isMouse = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved].contains(event.type)
            taken = "type \(Int(event.type.rawValue)) for window \(event.windowNumber)"
                + (isMouse ? " at \(Int(event.locationInWindow.x)), \(Int(event.locationInWindow.y))" : "")
        }
        let part = CGFloat(min(step, Self.steps)) / CGFloat(Self.steps)
        let place = NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
        // A pane that still moves can keep the window from its width for a while, and a
        // least size for good.
        let isThere = step > Self.steps && (abs(window.frame.width - width) < 1 || hasStopped())
        guard !isDone, let next = event(isThere ? .leftMouseUp : .leftMouseDragged, place) else { return }
        isDone = isThere
        NSApp.postEvent(next, atStart: false)
    }

    /// The panes with their widths, and the limits that AppKit keeps to.
    private var panes: String {
        let items = (window.contentViewController?.children.first as? NSSplitViewController)?.splitViewItems ?? []
        func limit(_ value: CGFloat) -> String { value < 0 ? "any" : "\(Int(value))" }
        return items.map { item in
            let width = item.isCollapsed ? "hidden" : "\(Int(item.viewController.view.frame.width))"
            return "\(width) (\(limit(item.minimumThickness)) to \(limit(item.maximumThickness)))"
        }.joined(separator: ", ")
    }

    func run() {
        guard let down = event(.leftMouseDown, from) else { return }
        let before = window.frame, least = window.contentMinSize, most = window.contentMaxSize, panes = self.panes
        let state = [window.isKeyWindow ? "key" : "not key", NSApp.isActive ? "in the active app" : "in an app that is not active",
                     window.isVisible ? "shown" : "not shown", window.occlusionState.contains(.visible) ? "in sight" : "covered"].joined(separator: ", ")
        // macOS holds the edge that these events drag at the edge of another window near it.
        // It leaves a window below the normal level alone.
        let level = window.level, front = NSApp.orderedWindows.prefix { $0 !== window }.last { $0.isVisible && $0.level == level }
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        // The window server has to know it at the press.
        CATransaction.flush()
        defer {
            window.level = level
            if let front { window.order(.below, relativeTo: front.windowNumber) }
        }
        let timer = Timer(timeInterval: Self.pace, repeats: true) { _ in
            MainActor.assumeIsolated { self.next() }
        }
        RunLoop.main.add(timer, forMode: .common)
        // AppKit follows the mouse in here until it is up.
        window.sendEvent(down)
        timer.invalidate()
        guard to != from, window.frame.size == before.size || !hasAsked && abs(window.frame.width - width) >= 1 else { return }
        let screen = window.screen?.visibleFrame ?? .zero
        let ended = isDone && !window.inLiveResize
        func words(_ rect: NSRect) -> String { "\(Int(rect.minX)), \(Int(rect.minY)) to \(Int(rect.maxX)), \(Int(rect.maxY))" }
        Observe.current?.log("notice", [
            "Stopped drag: the corner of window \(window.windowNumber) went from \(Int(from.x)), \(Int(from.y)) to \(Int(to.x)), \(Int(to.y)), and the window \(window.frame.size == before.size ? "kept its size" : "stopped at a width of \(Int(window.frame.width)) points").",
            "At the press it was at \(words(before)), and \(state).",
            "AppKit \(hasResized ? "began" : "did not begin") a resize, asked for \(lastAsked.map { "a width of \(Int($0.width)) points last, at event \($0.step)," } ?? "no size") and followed the mouse \(ended ? "until it was up" : "for a part of the way only"). Of \(step) mouse events, the last that it took was \(taken).",
            "Its panes were \(panes) points wide.",
            "The window allowed from \(Int(least.width)) by \(Int(least.height)) to \(Int(min(most.width, 99_999))) by \(Int(min(most.height, 99_999))) points, and its screen has \(words(screen)) for windows.",
        ].joined(separator: " "))
    }
}

extension WindowHost {
    /// Give the window this content size as a person does. Says so when it stops at
    /// another width than the page allows.
    @discardableResult
    func dragCorner(to usable: NSSize) -> String? {
        let now = usableContentSize
        let drag = CornerDrag(window, by: NSSize(width: usable.width - now.width, height: usable.height - now.height),
                              to: { [weak self] in self?.allowedWidth(usable) ?? usable.width },
                              asked: { [weak self] in self?.dragged?.asked.width }) { [window, panes] in
            [window.frame] + (panes?.splitView.arrangedSubviews.map(\.frame) ?? [])
        }
        drag.run()
        window.contentView?.layoutSubtreeIfNeeded()
        let reached = usableContentSize.width, allowed = allowedWidth(usable)
        return abs(reached - allowed) < 1 ? nil : "the window stopped at a width of \(Int(reached)) points, not \(Int(allowed))"
    }
}
