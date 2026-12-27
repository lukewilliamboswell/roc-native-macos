// The pointer, scrolling and pinching on a drawing surface
// (docs/architecture-media.adoc, "Input on a surface").

import AppKit
import HostCore
import QuartzCore

/// What a surface tells the app of the person's hand. The raw value is the event's name.
package enum SurfaceInput: String {
    case pointer = "surface-pointer"
    case scroll = "surface-scroll"
    case zoom = "surface-zoom"
    case hover = "surface-hover"
}

/// How a report takes its place among the input of its window.
package enum SurfaceReport {
    /// One thing that the person did.
    case action
    /// The hand moves.
    case movement
    /// It happened before the input that is here now, or AppKit is in a callback.
    case earlier
}

/// The movements that wait for the next refresh of the display, on every surface of a page.
///
/// The app hears the first movement at once and then one of each kind at a refresh, with
/// all that came since. Of a pointer with no button down it hears the last place. Any other
/// input sends them first, so nothing overtakes and nothing is lost.
@MainActor
package final class SurfaceMovement: NSObject {
    enum Kind { case drag, points, lines, zoom, place }

    private struct Waiting {
        let surface: DrawingSurface
        let kind: Kind
        /// The way that the hand made, in points of the surface or lines of the wheel.
        var x: Double
        var y: Double
        var factor: Double
        /// Where the pointer is now, in the surface.
        var at: NSPoint
    }

    private var waiting: [Waiting] = []
    /// The surface that a flick may keep moving.
    private(set) weak var coasting: DrawingSurface?
    /// The surface whose flick the person has stopped.
    private(set) weak var stopped: DrawingSurface?
    private weak var pressed: DrawingSurface?
    /// The surface whose display sets the pace, while something moved since its last refresh.
    private weak var pacing: DrawingSurface?
    private var link: CADisplayLink?
    /// Whether earlier input still waits for its turn in the surface's window.
    private let mustWait: (DrawingSurface) -> Bool
    private let post: (@escaping @MainActor @Sendable () -> Void) -> Void

    package init(mustWait: @escaping (DrawingSurface) -> Bool, post: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void) {
        (self.mustWait, self.post) = (mustWait, post)
        super.init()
    }

    /// How many movements wait, for tests.
    var count: Int { waiting.count }

    func move(_ surface: DrawingSurface, _ kind: Kind, x: Double = 0, y: Double = 0, factor: Double = 1, at: NSPoint) {
        if let i = waiting.firstIndex(where: { $0.surface === surface && $0.kind == kind }) {
            waiting[i].x += x
            waiting[i].y += y
            waiting[i].factor *= factor
            waiting[i].at = at
        } else {
            waiting.append(Waiting(surface: surface, kind: kind, x: x, y: y, factor: factor, at: at))
        }
        guard pacing !== surface else { return }
        stopPacing()
        pacing = surface
        if FrameClock.shared.manual {
            step()
        } else {
            let link = surface.displayLink(target: self, selector: #selector(refreshed(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        sendReady()
    }

    /// While the app is busy, the movements go on adding up.
    private func sendReady() { send(as: .movement) { !mustWait($0) } }

    @objc private func refreshed(_ link: CADisplayLink) {
        if waiting.isEmpty { stopPacing() } else { sendReady() }
    }

    /// With the clock of a spec, a refresh comes as soon as the main thread is free.
    private func step() {
        post { [weak self] in
            guard let self, link == nil else { return }
            pacing = nil
            send(as: .movement) { _ in true }
        }
    }

    private func stopPacing() {
        pacing = nil
        link?.invalidate()
        link = nil
    }

    private func send(as report: SurfaceReport, where goes: (DrawingSurface) -> Bool) {
        var ready: [Waiting] = [], rest: [Waiting] = []
        for one in waiting { if goes(one.surface) { ready.append(one) } else { rest.append(one) } }
        waiting = rest
        for one in ready { one.surface.report(one.kind, x: one.x, y: one.y, factor: one.factor, at: one.at, as: report) }
    }

    /// The gesture on this surface is over, so its last value goes now.
    func finish(_ surface: DrawingSurface, as report: SurfaceReport = .movement) { send(as: report) { $0 === surface } }

    /// The person does something else, which comes after what the hand did. It also stops
    /// a flick, because that was for what the app showed before.
    package func otherInput() {
        if let coasting { (stopped, self.coasting) = (coasting, nil) }
        send(as: .earlier) { _ in true }
    }

    /// The person scrolls this surface with the fingers, so a flick that follows is for it.
    func scrolls(_ surface: DrawingSurface) { (coasting, stopped) = (surface, nil) }

    /// The pointer has left, so its last place in this surface says nothing more.
    func dropPlace(in surface: DrawingSurface) { waiting.removeAll { $0.surface === surface && $0.kind == .place } }

    func flickEnded() { (coasting, stopped) = (nil, nil) }

    func presses(_ surface: DrawingSurface?) { pressed = surface }

    /// The pointer moves with no button down, so a press that is still open has lost its end.
    package func pointerIsFree() { pressed?.interruptPress() }

    /// The surface goes away and hears nothing more.
    package func forget(_ surface: DrawingSurface) {
        waiting.removeAll { $0.surface === surface }
        if pacing === surface { stopPacing() }
        if pressed === surface { pressed = nil }
    }
}

/// A press that has not ended.
struct SurfacePress {
    /// Where it began, in units of the scene as it was then.
    let from: NSPoint
    /// Where the last movement ended, in the surface.
    var last: NSPoint
    /// Whether it has become a drag.
    var drags = false

    /// A hand that clicks moves a little.
    static let slack = 3.0
}

extension DrawingSurface {
    private func hears(_ input: SurfaceInput) -> Bool { host != nil && hearsInput?(input) == true }

    /// The newest view of the scene. The picture can still show an older one.
    private var inputMapping: Mapping {
        let m = mapping()
        return m.isFinite ? m : Mapping(scale: 1, dx: 0, dy: 0)
    }

    /// A place in the surface, in units of the scene.
    private func scenePoint(_ p: NSPoint) -> NSPoint {
        let m = inputMapping
        return NSPoint(x: (Double(p.x) - m.dx) / m.scale, y: (Double(p.y) - m.dy) / m.scale)
    }

    private static func words(_ p: NSPoint) -> String { "\(Double(p.x)) \(Double(p.y))" }

    fileprivate func report(_ kind: SurfaceMovement.Kind, x: Double, y: Double, factor: Double, at place: NSPoint, as report: SurfaceReport) {
        let scale = inputMapping.scale, at = Self.words(scenePoint(place))
        switch kind {
        case .drag:
            guard let press else { return }
            onInput?(.pointer, "drag \(Self.words(press.from)) \(x / scale) \(y / scale) \(at)", report)
        case .points: onInput?(.scroll, "points \(x / scale) \(y / scale) \(at)", report)
        case .lines: onInput?(.scroll, "lines \(x) \(y) \(at)", report)
        case .zoom: onInput?(.zoom, "\(factor) \(at)", report)
        case .place: onInput?(.hover, "over \(at)", report)
        }
    }

    // MARK: The pointer

    /// A drag that the app hears doesn't move the window.
    package override var mouseDownCanMoveWindow: Bool { hears(.pointer) ? false : super.mouseDownCanMoveWindow }

    package override func mouseDown(with event: NSEvent) {
        // AppKit shows the context menu for a click with Control.
        guard hears(.pointer), !event.modifierFlags.contains(.control), let host else { return super.mouseDown(with: event) }
        interruptPress()
        let place = convert(event.locationInWindow, from: nil), from = scenePoint(place)
        press = SurfacePress(from: from, last: place)
        host.movement.presses(self)
        onInput?(.pointer, "press \(Self.words(from))", .action)
    }

    package override func mouseDragged(with event: NSEvent) {
        guard press != nil else { return super.mouseDragged(with: event) }
        dragOn(to: convert(event.locationInWindow, from: nil))
    }

    private func dragOn(to place: NSPoint) {
        guard var press, let host else { return }
        let x = Double(place.x - press.last.x), y = Double(place.y - press.last.y)
        guard press.drags ? x != 0 || y != 0 : x * x + y * y >= SurfacePress.slack * SurfacePress.slack else { return }
        press.drags = true
        press.last = place
        self.press = press
        host.movement.move(self, .drag, x: x, y: y, at: place)
    }

    package override func mouseUp(with event: NSEvent) {
        guard press != nil else { return super.mouseUp(with: event) }
        let place = convert(event.locationInWindow, from: nil)
        // The hand can have moved on since the last movement that AppKit told of.
        dragOn(to: place)
        guard let press else { return }
        endPress(at: place, after: press.drags ? "drag" : "click", as: .action)
    }

    /// The press can't end as the person meant.
    func interruptPress() {
        if let press { endPress(at: press.last, after: "interruption", as: .earlier) }
    }

    private func endPress(at place: NSPoint, after what: String, as report: SurfaceReport) {
        guard let host else { return }
        host.movement.finish(self, as: report == .earlier ? .earlier : .movement)
        // The app can have hidden the surface in its turn for the last movement, which ended the press.
        guard press != nil else { return }
        press = nil
        host.movement.presses(nil)
        onInput?(.pointer, "release \(what) \(Self.words(scenePoint(place)))", report)
        if !visibleRect.contains(place) { pointerLeaves(as: report == .earlier ? .earlier : .movement) }
    }

    /// The pointer is here with no button down. A view that changes under it is no movement.
    package func pointerIs(at place: NSPoint) {
        guard hears(.hover), press == nil, let host, pointerPlace != place, !isHiddenOrHasHiddenAncestor else { return }
        pointerPlace = place
        host.movement.move(self, .place, at: place)
    }

    /// The pointer is no longer over the surface. True once for each time that it came.
    package func pointerLeft() -> Bool {
        guard pointerPlace != nil else { return false }
        pointerPlace = nil
        host?.movement.dropPlace(in: self)
        return hears(.hover)
    }

    func pointerLeaves(as report: SurfaceReport) {
        if pointerLeft() { onInput?(.hover, Self.outside, report) }
    }

    package static let outside = "outside"

    // MARK: Scrolling and pinching

    package override func scrollWheel(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        if !scroll(SurfaceScroll(event), at: place) { super.scrollWheel(with: event) }
    }

    package override func magnify(with event: NSEvent) {
        let place = convert(event.locationInWindow, from: nil)
        if !pinch(by: Double(event.magnification), phase: event.phase, at: place) { super.magnify(with: event) }
    }

    /// False when the movement is for what is around the surface.
    package func scroll(_ event: SurfaceScroll, at place: NSPoint) -> Bool {
        guard hears(.scroll), let movement = host?.movement else { return false }
        let isStopped = movement.stopped === self
        if event.flick.isEmpty {
            if !event.phase.isEmpty { movement.scrolls(self) }
        } else if !isStopped, movement.coasting !== self {
            // The flick began over another view.
            return false
        }
        if event.flick.isEmpty || !isStopped, event.x != 0 || event.y != 0 {
            movement.move(self, event.isPrecise ? .points : .lines, x: event.x, y: event.y, at: place)
        }
        let ends = event.flick.union(event.phase)
        if ends.contains(.ended) || ends.contains(.cancelled) {
            movement.finish(self)
            if !event.flick.isEmpty { movement.flickEnded() }
        }
        return true
    }

    /// `change` is how much larger the picture gets, as a part of its size.
    package func pinch(by change: Double, phase: NSEvent.Phase, at place: NSPoint) -> Bool {
        guard hears(.zoom), let movement = host?.movement else { return false }
        // Fingers that close all the way still leave something to see.
        if change != 0 { movement.move(self, .zoom, factor: max(0.01, 1 + change), at: place) }
        if phase.contains(.ended) || phase.contains(.cancelled) { movement.finish(self) }
        return true
    }
}

/// What an event says about the scroll wheel or the fingers on a trackpad.
package struct SurfaceScroll {
    package var x = 0.0
    package var y = 0.0
    /// In points, as a trackpad tells. A wheel with notches tells lines.
    package var isPrecise = true
    package var phase: NSEvent.Phase = []
    /// The phase of the movement that goes on after the fingers have left.
    package var flick: NSEvent.Phase = []

    package init(x: Double = 0, y: Double = 0, isPrecise: Bool = true, phase: NSEvent.Phase = [], flick: NSEvent.Phase = []) {
        (self.x, self.y, self.isPrecise, self.phase, self.flick) = (x, y, isPrecise, phase, flick)
    }

    @MainActor init(_ event: NSEvent) {
        self.init(x: Double(event.scrollingDeltaX), y: Double(event.scrollingDeltaY), isPrecise: event.hasPreciseScrollingDeltas,
                  phase: event.phase, flick: event.momentumPhase)
    }
}
