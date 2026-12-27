import AppKit
@testable import HostCore
@testable import HostDrawing
import HostObserve
@testable import HostTestSupport
@testable import RocHost

/// What the app hears of the pointer, a scroll and a pinch on a surface.
@MainActor
enum SurfaceGesturesTests {
    /// A page that notes what the surface says. The test makes the refreshes.
    private final class Page: SurfacePage {
        var observation: ObserveTick?
        var isRetired: Bool { false }
        var isDriven: Bool { true }
        var heard: [String] = []
        var refreshes: [@MainActor @Sendable () -> Void] = []
        var isBusy = false
        /// What the app does in its turn.
        var answer: (String) -> Void = { _ in }
        lazy var movement = SurfaceMovement(mustWait: { [weak self] _ in self?.isBusy == true }, post: { [weak self] in self?.refreshes.append($0) })
        let surface = DrawingSurface()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)

        init() {
            window.isReleasedWhenClosed = false
            surface.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
            window.contentView?.addSubview(surface)
            surface.apply("space", "fit 10 20 100 50")
            surface.host = self
            surface.hearsInput = { _ in true }
            surface.onInput = { [weak self] _, words, report in
                self?.heard.append(report == .earlier ? "\(words) earlier" : words)
                self?.answer(words)
            }
        }

        /// The work that the page does after the layout.
        var posted: [@MainActor @Sendable () -> Void] = []
        func post(_ body: @escaping @MainActor @Sendable () -> Void) { posted.append(body) }

        func work() {
            let now = posted
            posted = []
            for body in now { body() }
        }
        func markSurfaceAccessibility(_ surface: DrawingSurface) {}
        func countMarks(_ count: Int, drawnIn surface: DrawingSurface) {}
        func observationID(of window: NSWindow?) -> Int64 { 0 }
        func isMinimized(_ window: NSWindow) -> Bool { false }

        func refresh() {
            let now = refreshes
            refreshes = []
            for body in now { body() }
        }

        /// A place in the surface, from its top left corner.
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) throws {
            let place = surface.convert(NSPoint(x: x, y: y), to: nil)
            let event = try require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "AppKit made no event.")
            switch type {
            case .leftMouseDown: surface.mouseDown(with: event)
            case .leftMouseUp: surface.mouseUp(with: event)
            default: surface.mouseDragged(with: event)
            }
        }

        func says(_ words: [String], _ why: String) throws {
            try check(heard == words, "\(why): \(heard).")
            heard = []
        }
    }

    /// The view around a surface.
    private final class Around: NSView {
        var scrolls = 0
        override func scrollWheel(with event: NSEvent) { scrolls += 1 }
    }

    /// An event as a trackpad or a wheel makes it. It is never posted to the system.
    private static func wheel(_ y: Int32, x: Int32 = 0, notches: Bool = false, _ phase: CGScrollPhase? = nil, flick: CGMomentumScrollPhase = .none) throws -> NSEvent {
        let event = try require(CGEvent(scrollWheelEvent2Source: nil, units: notches ? .line : .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0),
                                "Core Graphics made no event.")
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: notches ? 0 : 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(flick.rawValue))
        return try require(NSEvent(cgEvent: event), "AppKit made no event.")
    }

    private static func with(_ body: (Page) throws -> Void) throws {
        let clock = FrameClock.shared, manual = clock.manual
        clock.use(manual: true)
        defer { clock.use(manual: manual) }
        let page = Page()
        try body(page)
        withExtendedLifetime(page) {}
    }

    private static let middle = NSPoint(x: 100, y: 50)

    static let cases: [Case] = [
        Case("SurfaceGesturesTests.theLastSizeOfALayoutIsTold") {
            try with { page in
                var hears = true
                page.surface.hearsSize = { hears }
                page.surface.onSize = { page.heard.append("\($0) by \($1)") }
                page.surface.setFrameSize(NSSize(width: 50, height: 40))
                page.surface.setFrameSize(NSSize(width: 60.4, height: 40))
                try page.says([], "The app heard a size inside the layout")
                try check(page.posted.count == 1, "\(page.posted.count) reports wait.")
                page.work()
                try page.says(["60 by 40"], "The last size is the one to tell")
                page.surface.setFrameSize(NSSize(width: 90, height: 40))
                page.surface.setFrameSize(NSSize(width: 60, height: 40))
                page.work()
                try page.says([], "The app knows this size")
                page.surface.onSize = { width, _ in
                    page.heard.append("\(width)")
                    if width == 70 { page.surface.setFrameSize(NSSize(width: 80, height: 40)) }
                }
                page.surface.setFrameSize(NSSize(width: 70, height: 40))
                page.work()
                try page.says(["70"], "An answer that changes the size has its turn first")
                page.work()
                try page.says(["80"], "The new size comes after the answer")
                hears = false
                page.surface.setFrameSize(NSSize(width: 100, height: 40))
                try check(page.posted.isEmpty, "A report waits for nobody.")
            }
        },
        // The size is no input, so none of the sizes of a resize waits for a row.
        Case("SurfaceGesturesTests.aSizeDoesNotWaitForAGesture") {
            try AlertTests.withHost { host in
                var page: [UInt8] = [0] + AlertTests.elem("ui-surface", 40, in: 0) + [11]
                Wire.putU32(&page, 40)
                Wire.putU32(&page, 140)
                Wire.putStr(&page, "size")
                page.append(7)
                Wire.putU32(&page, 8)
                host.apply(page)
                let surface = try require(host.node(40).view as? DrawingSurface, "There is no surface.")
                try MainLoop.wait { host.pending.posted == 0 }
                let step = try require(host.keepPlace(of: surface) {}, "The gesture has no place.")
                AlertTests.events = []
                for width in [70.0, 80] {
                    surface.setFrameSize(NSSize(width: width, height: 300))
                    try MainLoop.wait { host.pending.posted == 0 }
                }
                let wanted: [[UInt8]] = [[70, 0, 0, 0, 44, 1, 0, 0], [80, 0, 0, 0, 44, 1, 0, 0]]
                try check(AlertTests.events.map(\.payload) == wanted, "The app heard \(AlertTests.events.map(\.payload)).")
                host.release(step)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(AlertTests.events.count == 2, "A size came late.")
            }
        },
        Case("SurfaceGesturesTests.aDragTellsAllOfItsWay") {
            try with { page in
                try page.mouse(.leftMouseDown, 20, 10)
                try page.says(["press 20.0 25.0"], "The place is not in units of the scene")
                try page.mouse(.leftMouseDragged, 22, 10)
                try page.says([], "A hand that shakes drags")
                for x in 1...10 { try page.mouse(.leftMouseDragged, 20 + Double(x) * 10, 30) }
                try page.says(["drag 20.0 25.0 5.0 10.0 25.0 35.0"], "The first movement has to be heard at once and the others wait")
                page.refresh()
                try page.says(["drag 20.0 25.0 45.0 0.0 70.0 35.0"], "A refresh tells of all that came since")
                page.refresh()
                try page.says([], "Nothing moved")
                try page.mouse(.leftMouseDragged, 130, 30)
                try page.mouse(.leftMouseDragged, 260, 30)
                try page.mouse(.leftMouseUp, 280, 30)
                try page.says(["drag 20.0 25.0 5.0 0.0 75.0 35.0", "drag 20.0 25.0 75.0 0.0 150.0 35.0", "release drag 150.0 35.0"], "The last place comes before the release")
                page.refresh()
                try page.says([], "A movement came after the release")
            }
        },
        Case("SurfaceGesturesTests.eachPressHasOneRelease") {
            try with { page in
                try page.mouse(.leftMouseDown, 20, 10)
                try page.mouse(.leftMouseUp, 21, 10)
                try page.says(["press 20.0 25.0", "release click 20.5 25.0"], "A click has a press and a release")
                page.movement.pointerIsFree()
                try page.says([], "A release came twice")
                // The end of a press is lost.
                try page.mouse(.leftMouseDown, 20, 10)
                try page.mouse(.leftMouseDown, 40, 10)
                page.movement.pointerIsFree()
                try page.mouse(.leftMouseDown, 20, 10)
                page.surface.isHidden = true
                try page.mouse(.leftMouseUp, 20, 10)
                page.surface.isHidden = false
                let lost = "release interruption 20.0 25.0 earlier"
                try page.says(["press 20.0 25.0", lost, "press 30.0 25.0", "release interruption 30.0 25.0 earlier", "press 20.0 25.0", lost], "A press that lost its end")
                try page.mouse(.leftMouseDown, 20, 10, .control)
                try page.says([], "A click for the context menu is a press")
            }
        },
        Case("SurfaceGesturesTests.anAppThatHidesTheSurfaceHearsOneRelease") {
            try with { page in
                try page.mouse(.leftMouseDown, 20, 10)
                try page.mouse(.leftMouseDragged, 40, 10)
                try page.mouse(.leftMouseDragged, 60, 10)
                page.heard = []
                page.answer = { if $0.hasPrefix("drag") { page.surface.isHidden = true } }
                try page.mouse(.leftMouseUp, 60, 10)
                try page.says(["drag 20.0 25.0 10.0 0.0 40.0 25.0", "release interruption 40.0 25.0 earlier"], "The press has to end once")
                try page.mouse(.leftMouseUp, 60, 10)
                try page.says([], "A release came twice")
            }
        },
        Case("SurfaceGesturesTests.anInterruptionWaitsWithItsLastMovement") {
            try with { page in
                try page.mouse(.leftMouseDown, 20, 10)
                try page.mouse(.leftMouseDragged, 40, 10)
                try page.mouse(.leftMouseDragged, 60, 10)
                page.heard = []
                page.surface.isHidden = true
                try page.says(["drag 20.0 25.0 10.0 0.0 40.0 25.0 earlier", "release interruption 40.0 25.0 earlier"], "AppKit is in a callback, so no turn can run")
            }
        },
        Case("SurfaceGesturesTests.aScrollComesAsAppKitTellsIt") {
            try with { page in
                let around = Around()
                page.surface.nextResponder = around
                // The place depends on the screen, so only the kind and the way are compared.
                @MainActor func hears(_ words: [String], _ why: String) throws {
                    page.refresh()
                    page.heard = page.heard.map { $0.split(separator: " ").prefix(3).joined(separator: " ") }
                    try page.says(words, why)
                }
                @MainActor func scroll(_ event: NSEvent) { page.surface.scrollWheel(with: event) }
                try scroll(wheel(-7, flick: .continuous))
                try check(around.scrolls == 1, "A flick of another view did not go on to what is around the surface.")
                try hears([], "A flick of another view was heard")
                try scroll(wheel(0, .began))
                try scroll(wheel(-8, x: 4, .changed))
                try hears(["points 2.0 -4.0"], "Two fingers move the picture by points")
                try scroll(wheel(0, .ended))
                try scroll(wheel(-6, flick: .begin))
                try hears(["points 0.0 -3.0"], "The flick goes on")
                try scroll(wheel(-4, flick: .continuous))
                try scroll(wheel(0, flick: .end))
                try hears(["points 0.0 -2.0"], "The flick ends")
                try scroll(wheel(-7, flick: .continuous))
                try check(around.scrolls == 2, "A flick went on after its end.")
                try scroll(wheel(1, notches: true))
                try hears(["lines 0.0 1.0"], "A wheel with notches tells lines")
                page.surface.hearsInput = { _ in false }
                try scroll(wheel(-8, .changed))
                try check(around.scrolls == 3, "A surface that hears no scroll kept one.")
            }
        },
        Case("SurfaceGesturesTests.otherInputComesAfterTheMovement") {
            try with { page in
                @MainActor func turn(_ y: Double) { _ = page.surface.scroll(SurfaceScroll(y: y, isPrecise: false), at: middle) }
                turn(1)
                turn(2)
                turn(3)
                _ = page.surface.pinch(by: 1, phase: .changed, at: middle)
                _ = page.surface.pinch(by: 0.5, phase: .changed, at: middle)
                try page.says(["lines 0.0 1.0 60.0 45.0"], "The first movement was not heard at once")
                page.movement.otherInput()
                try page.says(["lines 0.0 5.0 60.0 45.0 earlier", "3.0 60.0 45.0 earlier"], "A key overtook a movement")
                try check(page.movement.count == 0, "A movement still waits.")
            }
        },
        Case("SurfaceGesturesTests.aBusyAppHearsTheSum") {
            try with { page in
                page.isBusy = true
                for _ in 0..<5 { _ = page.surface.scroll(SurfaceScroll(x: 2, y: 4, phase: .changed), at: middle) }
                try page.says([], "A movement did not wait for the app")
                page.isBusy = false
                _ = page.surface.scroll(SurfaceScroll(phase: .ended), at: middle)
                try page.says(["points 5.0 10.0 60.0 45.0"], "The end of a gesture sends what waits")
            }
        },
        Case("SurfaceGesturesTests.aKeyStopsAFlick") {
            try with { page in
                @MainActor func scroll(_ phase: NSEvent.Phase, flick: NSEvent.Phase = []) -> Bool {
                    page.surface.scroll(SurfaceScroll(y: 2, phase: phase, flick: flick), at: middle)
                }
                try check(!scroll([], flick: .changed), "A flick of another view was taken.")
                _ = scroll(.began)
                _ = scroll(.ended)
                try check(scroll([], flick: .began), "The surface did not take its flick.")
                page.refresh()
                page.heard = []
                page.movement.otherInput()
                try check(scroll([], flick: .changed) && scroll([], flick: .ended), "The rest of the flick went to another view.")
                page.refresh()
                try page.says([], "The flick went on after a key")
                _ = scroll(.began)
                try page.says(["points 0.0 1.0 60.0 45.0"], "The next scroll was not heard")
            }
        },
        Case("SurfaceGesturesTests.theLastPlaceOfThePointerIsTold") {
            try with { page in
                @MainActor func over(_ x: Double, _ y: Double) { page.surface.pointerIs(at: NSPoint(x: x, y: y)) }
                over(20, 10)
                try page.says(["over 20.0 25.0"], "The first place has to be heard at once")
                over(40, 10)
                over(60, 10)
                try page.says([], "A second place came before the refresh")
                page.refresh()
                try page.says(["over 40.0 25.0"], "A refresh tells of the last place alone")
                over(60, 10)
                page.refresh()
                try page.says([], "The pointer stands still")
                page.isBusy = true
                over(80, 10)
                over(100, 10)
                page.movement.otherInput()
                try page.says(["over 60.0 25.0 earlier"], "A key overtook the pointer")
                page.isBusy = false
                over(20, 10)
                page.heard = []
                over(40, 10)
                page.surface.pointerLeaves(as: .movement)
                page.surface.pointerLeaves(as: .movement)
                page.refresh()
                try page.says(["outside"], "The pointer leaves once, and its last place says nothing more")
            }
        },
        Case("SurfaceGesturesTests.thePointerIsQuietDuringAPress") {
            try with { page in
                page.surface.pointerIs(at: NSPoint(x: 20, y: 10))
                try page.mouse(.leftMouseDown, 20, 10)
                page.surface.pointerIs(at: NSPoint(x: 30, y: 10))
                try page.mouse(.leftMouseDragged, 260, 10)
                try page.mouse(.leftMouseUp, 260, 10)
                try page.says(["over 20.0 25.0", "press 20.0 25.0", "drag 20.0 25.0 120.0 0.0 140.0 25.0", "release drag 140.0 25.0", "outside"], "A drag that ends outside takes the pointer along")
                page.refresh()
                page.surface.pointerIs(at: NSPoint(x: 20, y: 10))
                page.heard = []
                page.surface.isHidden = true
                try page.says(["outside earlier"], "The surface went away under the pointer")
                // The turn of a `Ui.hover` around the surface can hide it before its own place is told.
                page.surface.pointerIs(at: NSPoint(x: 30, y: 10))
                page.refresh()
                try page.says([], "A surface that nobody sees heard the pointer")
                page.surface.isHidden = false
                page.answer = { if $0.hasPrefix("over") { page.surface.isHidden = true } }
                page.surface.pointerIs(at: NSPoint(x: 30, y: 10))
                page.refresh()
                try page.says(["over 25.0 25.0", "outside earlier"], "A surface that its own turn hides hears that the pointer has gone")
                page.answer = { _ in }
                page.surface.isHidden = false
                page.surface.hearsInput = { $0 != .hover }
                page.surface.pointerIs(at: NSPoint(x: 40, y: 10))
                page.refresh()
                try check(page.movement.count == 0 && page.heard.isEmpty, "A place waits for nobody.")
            }
        },
        // A flick is for the surface that the fingers moved. The pointer takes nothing from it.
        Case("SurfaceGesturesTests.thePointerStopsNoFlick") {
            try with { page in
                @MainActor func scroll(_ phase: NSEvent.Phase, flick: NSEvent.Phase = []) { _ = page.surface.scroll(SurfaceScroll(y: 2, phase: phase, flick: flick), at: middle) }
                scroll(.began)
                scroll(.ended)
                page.refresh()
                page.surface.pointerIs(at: middle)
                page.refresh()
                page.heard = []
                scroll([], flick: .began)
                page.refresh()
                try page.says(["points 0.0 1.0 60.0 45.0"], "The pointer stopped the flick")
            }
        },
        Case("SurfaceGesturesTests.aSurfaceThatGoesHearsNothing") {
            try with { page in
                try page.mouse(.leftMouseDown, 20, 10)
                try page.mouse(.leftMouseDragged, 40, 10)
                try page.mouse(.leftMouseDragged, 60, 10)
                page.heard = []
                page.movement.forget(page.surface)
                page.surface.host = nil
                page.surface.removeFromSuperview()
                page.movement.otherInput()
                page.refresh()
                try page.says([], "A surface that has gone was told of the hand")
            }
        },
    ]
}
