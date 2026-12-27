import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost
import Synchronization

/// A view that moves shows the picture it has, and then its own.
@MainActor
enum SurfacePictureTests {
    /// Each drawing away from the main thread waits until the test lets it go.
    private final class Pen: Sendable {
        /// The left edges of the views that were drawn, in order.
        let drawn = Mutex<[Double]>([])
        let gate = DispatchSemaphore(value: 0)

        func make(_ drawing: SceneDrawing, _ job: PictureJob) -> CGImage? {
            gate.wait()
            drawn.withLock { $0.append(-drawing.mapping.dx / drawing.mapping.scale) }
            return drawing.make { job.goes }
        }

        var views: [Double] { drawn.withLock { $0 } }
    }

    /// Red in the middle of the first view, and blue to its left.
    private static let scene = "fill adaptive:ff0000:ff0000 rect 40 0 20 100\nfill adaptive:0000ff:0000ff rect -100 0 100 100"
    private static let red = [100, 0, 0, 100], blue = [0, 0, 100, 100], none = [0, 0, 0, 0]

    private static func shown(_ pen: Pen) -> (DrawingSurface, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let surface = DrawingSurface(picture: SurfacePicture(make: pen.make))
        surface.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        window.contentView?.addSubview(surface)
        surface.apply("scene", scene)
        look(surface, at: 0)
        return (surface, window)
    }

    /// Show the part of the scene from `x` on, as the next display would.
    private static func look(_ surface: DrawingSurface, at x: Double, width: Double = 100) {
        surface.apply("space", "fit \(x) 0 \(width) \(width)")
        surface.updateLayer()
    }

    private static func shows(_ surface: DrawingSurface, _ x: Double, _ colour: [Int], _ why: String) throws {
        let found = surface.probe(x, 50)
        try check(found == colour, "\(why): \(found) at \(x).")
    }

    /// Every drawing has ended, and what it posted has run.
    private static func allEnded() throws {
        PictureJobs.queue.sync(flags: .barrier) {}
        var done = false
        MainActorHop.post { done = true }
        try MainLoop.wait { done }
    }

    static let cases: [Case] = [
        Case("SurfacePictureTests.aPictureStaysUntilItHasAllOfTheNewView") {
            let pen = Pen(), (surface, window) = shown(pen)
            try shows(surface, 50, red, "The first picture was not drawn at once")
            try check(surface.picturesHeld == 1 && pen.views.isEmpty, "The first picture was not drawn on the main thread.")
            look(surface, at: -30)
            // The blue part is not in the old picture, so its place must not be uncovered.
            try shows(surface, 50, red, "The picture moved away from a part that is not drawn")
            try check(surface.picturesHeld == 2 && !FrameClock.shared.isSettled, "No picture is being drawn.")
            pen.gate.signal()
            try MainLoop.wait { FrameClock.shared.isSettled }
            try shows(surface, 10, blue, "The exact picture is not shown")
            try shows(surface, 80, red, "The exact picture is in the wrong place")
            try check(surface.picturesHeld == 1, "\(surface.picturesHeld) pictures are held at rest.")
            // A picture of a moved view reaches an eighth of the surface further on each side.
            look(surface, at: -40)
            try shows(surface, 90, red, "The picture did not move within its margin")
            try shows(surface, 1, blue, "The margin has no marks")
            pen.gate.signal()
            try MainLoop.wait { FrameClock.shared.isSettled }
            try shows(surface, 90, red, "The exact picture is in the wrong place")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.theNewestViewIsDrawnNext") {
            let pen = Pen(), (surface, window) = shown(pen)
            for x in 1...20 { look(surface, at: Double(-x)) }
            try check(surface.picturesHeld == 2, "\(surface.picturesHeld) pictures are held.")
            pen.gate.signal()
            // A long movement shows each picture that is ready, also one of an older view.
            try MainLoop.wait { surface.probe(41.5, 50) == red && surface.probe(40.5, 50) == none }
            try check(!FrameClock.shared.isSettled, "The newest view is not being drawn.")
            pen.gate.signal()
            try MainLoop.wait { FrameClock.shared.isSettled }
            try shows(surface, 70, red, "A picture of an older view took the place of the newest")
            try shows(surface, 10, blue, "The newest view was not drawn")
            try check(pen.views == [-1, -20], "The views drawn were \(pen.views).")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.surfacesOnEachOtherMoveInOneFrame") {
            // The even and the odd bands of one picture, and a surface beside them.
            let pens = [Pen(), Pen(), Pen()], window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let surfaces = pens.map { DrawingSurface(picture: SurfacePicture(make: $0.make)) }
            for (n, surface) in surfaces.enumerated() {
                surface.frame = NSRect(x: n == 2 ? 100 : 0, y: 0, width: 100, height: 100)
                window.contentView?.addSubview(surface)
                surface.apply("scene", (0..<5).map { "fill adaptive:ff0000:ff0000 rect 0 \($0 * 20 + (n == 1 ? 10 : 0)) 100 10" }.joined(separator: "\n"))
            }
            @MainActor func look(_ x: Double) {
                for surface in surfaces { surface.apply("space", "fit \(x) 0 100 100") }
                for surface in surfaces { surface.updateLayer() }
            }
            /// The colours at the left edge of an even band, an odd one and one of the surface beside them.
            @MainActor func edges() -> [[Int]] { [surfaces[0].probe(2, 45), surfaces[1].probe(2, 55), surfaces[2].probe(2, 45)] }
            look(0)
            look(50)
            for pen in pens { pen.gate.signal() }
            try MainLoop.wait { FrameClock.shared.isSettled }
            try check(edges() == [red, red, red], "The dragged pictures show \(edges()).")
            look(-20)
            look(0)
            // The first layer and the surface beside it are ready, and the second layer is late.
            pens[0].gate.signal()
            pens[2].gate.signal()
            try MainLoop.wait { surfaces[2].probe(2, 45) == none }
            try MainLoop.wait { PictureJobs.shared.count == 2 }
            try check(edges() == [red, red, none], "One layer is ahead of the other: \(edges()).")
            for pen in pens { for _ in 1...2 { pen.gate.signal() } }
            try MainLoop.wait { FrameClock.shared.isSettled }
            try check(edges() == [red, red, red], "The newest view is not shown: \(edges()).")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aLayerThatGoesIsNotWaitedFor") {
            let pens = [Pen(), Pen()], window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let surfaces = pens.map { DrawingSurface(picture: SurfacePicture(make: $0.make)) }
            for surface in surfaces {
                surface.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
                window.contentView?.addSubview(surface)
                surface.apply("scene", scene)
            }
            for surface in surfaces { surface.updateLayer() }
            for surface in surfaces { surface.apply("space", "fit -30 0 100 100") }
            surfaces[0].updateLayer()
            pens[0].gate.signal()
            try MainLoop.wait { surfaces[0].picturesHeld == 2 && PictureJobs.shared.count == 1 }
            surfaces[1].removeFromSuperview()
            try shows(surfaces[0], 10, blue, "A layer waits for one that has gone")
            pens[1].gate.signal()
            try allEnded()
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aViewThatComesBackIsNotDrawnAgain") {
            let pen = Pen(), (surface, window) = shown(pen)
            for x in [-30.0, 0, -30] { look(surface, at: x) }
            pen.gate.signal()
            try MainLoop.wait { FrameClock.shared.isSettled }
            try shows(surface, 10, blue, "The exact picture is not shown")
            try check(pen.views == [-30], "The views drawn were \(pen.views).")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aNewSceneEndsTheDrawingOfTheOldOne") {
            let pen = Pen(), (surface, window) = shown(pen)
            look(surface, at: -30)
            surface.apply("scene", "fill adaptive:0000ff:0000ff rect 0 0 100 100")
            surface.updateLayer()
            try check(surface.picturesHeld == 1 && FrameClock.shared.isSettled, "The old drawing is still waited for.")
            pen.gate.signal()
            try allEnded()
            try shows(surface, 80, blue, "The picture of the old scene took the place of the new one")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aSurfaceThatGoesIsNotWaitedFor") {
            let pen = Pen()
            weak var gone: DrawingSurface?
            try autoreleasepool {
                let (surface, window) = shown(pen)
                look(surface, at: -30)
                gone = surface
                surface.removeFromSuperview()
                try check(FrameClock.shared.isSettled && surface.picturesHeld == 0, "A drawing for a surface that has gone is waited for.")
                withExtendedLifetime(window) {}
            }
            try check(gone == nil, "The drawing kept the surface.")
            pen.gate.signal()
            try allEnded()
            try check(FrameClock.shared.isSettled, "The drawing that ended late is waited for.")
        },
        Case("SurfacePictureTests.aStoppedDrawingEndsAtTheNextMark") {
            let marks = (0..<100).map { "fill red rect \($0) 0 1 1" }.joined(separator: "\n")
            let steps = DrawingSurface.resolve(Scene.parse(marks), at: 0)
            let drawing = SceneDrawing(steps: steps, colours: DrawingSurface.colours(of: steps), mapping: Mapping(scale: 1, dx: 0, dy: 0), width: 100, height: 100, scale: 1)
            var asked = 0, made = false
            if case .some = drawing.make(while: { asked += 1; return asked <= 3 }) { made = true }
            try check(!made && asked == 4, "The drawing went on for \(asked) marks.")
        },
        Case("SurfacePictureTests.aPictureMovesDownAndGrows") {
            let pen = Pen(), (surface, window) = shown(pen)
            // Red at the top left and blue at the bottom right.
            surface.apply("scene", "fill adaptive:ff0000:ff0000 rect 0 0 50 50\nfill adaptive:0000ff:0000ff rect 50 50 50 50")
            surface.updateLayer()
            let content = try require(window.contentView, "The window has no content.")
            content.wantsLayer = true
            /// What AppKit composes for the window, so a layer that is upside down would show.
            @MainActor func shows(_ x: Double, _ y: Double, _ colour: [Int], _ why: String) throws {
                let bitmap = try require(content.bitmapImageRepForCachingDisplay(in: content.bounds), "There is no bitmap.")
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let scale = Double(bitmap.pixelsWide) / Double(content.bounds.width)
                let found = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
                // The bitmap has the colours of the screen, so only the strongest one counts.
                let seen = found.map { $0.alphaComponent < 0.5 ? none : $0.redComponent > $0.blueComponent ? red : blue }
                try check(seen == colour, "\(why): \(seen ?? []) at \(x),\(y).")
            }
            @MainActor func look(_ space: String, movesAtOnce: Bool, _ places: [(Double, Double, [Int])]) throws {
                surface.apply("space", space)
                surface.updateLayer()
                if movesAtOnce { for (x, y, colour) in places { try shows(x, y, colour, "The moved picture for \(space) is in the wrong place") } }
                pen.gate.signal()
                try MainLoop.wait { FrameClock.shared.isSettled }
                for (x, y, colour) in places { try shows(x, y, colour, "The exact picture for \(space) is in the wrong place") }
            }
            try shows(10, 10, red, "The first picture is in the wrong place")
            try shows(90, 90, blue, "The first picture is in the wrong place")
            // Both marks go down by 30 points.
            try look("fit 0 -30 100 100", movesAtOnce: false, [(10, 10, none), (10, 70, red), (90, 70, none), (90, 90, blue)])
            // Twice as large, about a place near the top left.
            try look("fit 10 5 50 50", movesAtOnce: true, [(10, 10, red), (70, 80, red), (90, 80, none), (90, 95, blue), (10, 95, none)])
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aNewLabelDrawsNothing") {
            let pen = Pen(), (surface, window) = shown(pen)
            let frames = surface.frames
            surface.apply("label", "Another name")
            surface.produceIfDue()
            try check(surface.frames == frames && surface.label == "Another name", "A label had the surface drawn again.")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aLongSurfaceIsDrawnByAppKit") {
            let pen = Pen(), (surface, window) = shown(pen)
            surface.setFrameSize(NSSize(width: 20_000, height: 100))
            try check(!surface.wantsUpdateLayer, "A picture can't hold every pixel of this surface.")
            surface.setFrameSize(NSSize(width: 100, height: 100))
            try check(surface.wantsUpdateLayer, "A surface that fits has no picture.")
            withExtendedLifetime(window) {}
        },
        Case("SurfacePictureTests.aPictureOfAnotherPlaceIsNotShown") {
            let pen = Pen(), (surface, window) = shown(pen)
            look(surface, at: -30, width: 0.001)
            try shows(surface, 50, red, "The picture left before another was there")
            try shows(surface, 10, none, "A picture is enlarged a hundred thousand times")
            look(surface, at: 0)
            pen.gate.signal()
            try MainLoop.wait { FrameClock.shared.isSettled }
            try shows(surface, 50, red, "The view that came back is not shown")
            try shows(surface, 10, none, "A picture of another place is shown")
            try check(surface.picturesHeld == 1, "\(surface.picturesHeld) pictures are held at rest.")
            withExtendedLifetime(window) {}
        },
    ]
}
