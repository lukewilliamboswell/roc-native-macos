import AppKit
import Metal
import QuartzCore
import Synchronization
@testable import HostCore
@testable import HostDrawing
@testable import HostObserve
@testable import HostTestSupport

/// A layer that keeps every drawable it hands out, as one does while the
/// display takes no frames. `nextDrawable` waits when all of them are in use,
/// for a second at most. Here the test ends each wait: on the main thread at
/// once, with none, and on another thread when a drawable is free or the test
/// is over.
/// The surface may ask from a thread of its own.
final class HeldLayer: CAMetalLayer, @unchecked Sendable {
    private struct Count {
        var held: [HeldDrawable] = []
        var asked = 0
        var waited = 0
        var waitedOnMain = 0
        var allowed = 3
        weak var lent: HeldDrawable?
        var lentOnce = false
        var isOver = false
        var whileMainWaits: @MainActor () -> Void = {}
        var isFree: Bool { held.count < allowed }
    }

    private var count = Count()
    private let changed = NSCondition()
    private let lending = DispatchSemaphore(value: 0)
    var held: [HeldDrawable] { locked { $0.held } }
    var asked: Int { locked { $0.asked } }
    var waited: Int { locked { $0.waited } }
    var waitedOnMain: Int { locked { $0.waitedOnMain } }

    /// What happens elsewhere while a wait holds the main thread.
    func whileMainWaits(_ body: @escaping @MainActor () -> Void) { locked { $0.whileMainWaits = body } }

    /// A drawable went to another thread, and nobody holds it now.
    var gotBack: Bool { locked { $0.lentOnce && $0.lent == nil } }

    /// How many drawables it may give away.
    func allow(_ most: Int) { locked { $0.allowed = most } }

    /// A drawable that arrived is free again.
    func forget() { locked { _ = $0.held.removeLast() } }

    /// No thread waits after this.
    func end() { locked { $0.isOver = true } }

    /// Hold this thread until another has a drawable of this layer.
    func waitUntilLent() -> Bool { lending.wait(timeout: .now() + 5) == .success }

    private func locked<T>(_ body: (inout Count) -> T) -> T {
        changed.withLock {
            defer { changed.broadcast() }
            return body(&count)
        }
    }

    override func nextDrawable() -> (any CAMetalDrawable)? {
        let onMain = Thread.isMainThread
        let isFree = locked { count in
            count.asked += 1
            if count.isFree { return true }
            count.waited += 1
            if onMain { count.waitedOnMain += 1 }
            return false
        }
        if !isFree {
            guard !onMain else {
                let body = locked { $0.whileMainWaits }
                MainActor.assumeIsolated { body() }
                return nil
            }
            let arrived = changed.withLock {
                while !count.isFree, !count.isOver { changed.wait() }
                return !count.isOver
            }
            guard arrived else { return nil }
        }
        guard let real = super.nextDrawable() else { return nil }
        let drawable = HeldDrawable(real)
        locked {
            // Only the main thread draws. Another gives its drawable back.
            if onMain {
                $0.held.append(drawable)
            } else {
                $0.lent = drawable
                $0.lentOnce = true
            }
        }
        if !onMain { lending.signal() }
        return drawable
    }
}

/// A layer's own drawable, except that only the test says when it arrives.
final class HeldDrawable: NSObject, CAMetalDrawable, @unchecked Sendable {
    private let stored: any CAMetalDrawable
    /// Metal presents on its own thread. The lock tells ThreadSanitizer that
    /// the drawable was handed over after it was stored.
    private let handOver = Mutex(())
    private var real: any CAMetalDrawable {
        handOver.withLock { _ in }
        return stored
    }
    var texture: MTLTexture { real.texture }
    var layer: CAMetalLayer { real.layer }
    var drawableID: Int { real.drawableID }
    private let shownAt = Mutex(0.0)
    var presentedTime: CFTimeInterval { shownAt.withLock { $0 } }
    private let handlers = Mutex<[@Sendable (any MTLDrawable) -> Void]>([])

    init(_ real: any CAMetalDrawable) {
        stored = real
        super.init()
        handOver.withLock { _ in }
    }

    /// Metal asks a drawable for more than its protocol has.
    override func forwardingTarget(for selector: Selector!) -> Any? { real }

    func present() { real.present() }
    func present(at time: CFTimeInterval) { real.present(at: time) }
    func present(afterMinimumDuration duration: CFTimeInterval) { real.present(afterMinimumDuration: duration) }
    func addPresentedHandler(_ block: @escaping MTLDrawablePresentedHandler) {
        handlers.withLock { $0.append(block) }
    }

    /// The display lets go of the frame, which it showed or dropped.
    func release(shown: Bool = true) {
        shownAt.withLock { $0 = shown ? 1 : 0 }
        let waiting = handlers.withLock { handlers in
            defer { handlers = [] }
            return handlers
        }
        for handler in waiting { handler(self) }
    }
}

/// The layers one surface used, oldest first. A `crowded` one has given all
/// its drawables away before the surface asks.
@MainActor
final class HeldLayers {
    private(set) var all: [HeldLayer] = []
    var crowded = false
    /// For the layers it makes from now on.
    var whileMainWaits: @MainActor () -> Void = {}
    var last: HeldLayer { all[all.count - 1] }
    var asked: Int { all.reduce(0) { $0 + $1.asked } }
    var waited: Int { all.reduce(0) { $0 + $1.waited } }
    var waitedOnMain: Int { all.reduce(0) { $0 + $1.waitedOnMain } }

    func make() -> CAMetalLayer {
        let layer = HeldLayer()
        layer.allow(crowded ? 0 : layer.maximumDrawableCount)
        layer.whileMainWaits(whileMainWaits)
        all.append(layer)
        return layer
    }
}

@MainActor
enum SurfaceMetalTests {
    static let cases: [Case] = [
        Case("SurfaceMetalTests.coloursComeBeforeNumbers") {
            let shape = ShaderParams(colors: ["sky", "sea"], numbers: ["flow"])
            try check(shape.fields == "    float4 sky;\n    float4 sea;\n    float flow;\n", "The params are \(shape.fields)")
            try check(shape.values(["sea": [1, 2, 3, 4]], ["flow": 5]) == [0, 0, 0, 0, 1, 2, 3, 4, 5, 0, 0, 0], "The params have another layout than the struct.")
            try check(ShaderParams.linear(0) == 0 && abs(ShaderParams.linear(1) - 1) < 1e-9 && abs(ShaderParams.linear(0.5) - 0.2140) < 1e-4, "The light of a colour is wrong.")
        },
        Case("SurfaceMetalTests.steppedFramesNeverUseTheDisplay") { try steppedFramesNeverUseTheDisplay() },
        Case("SurfaceMetalTests.skipsUntilTheFrameArrives") { try skipsUntilTheFrameArrives() },
        Case("SurfaceMetalTests.aLostFrameEndsWithTheDisplay") { try aLostFrameEndsWithTheDisplay() },
        Case("SurfaceMetalTests.aHealthySurfaceKeepsItsLayer") { try aHealthySurfaceKeepsItsLayer() },
        Case("SurfaceMetalTests.aWaitingLayerKeepsItsSize") { try aWaitingLayerKeepsItsSize() },
        Case("SurfaceMetalTests.aFailedFrameIsReportedOnce") { try aFailedFrameIsReportedOnce() },
        Case("SurfaceMetalTests.aDragKeepsItsLayer") { try aDragKeepsItsLayer() },
        Case("SurfaceMetalTests.aLostFrameEndsWithTheClock") { try aLostFrameEndsWithTheClock() },
        Case("SurfaceMetalTests.aFailedFrameArrivesOnce") { try aFailedFrameArrivesOnce() },
        Case("SurfaceMetalTests.waitsOnceForACrowdedLayer") { try waitsOnceForACrowdedLayer() },
        Case("SurfaceMetalTests.aLateDrawableGoesBack") { try aLateDrawableGoesBack() },
        Case("SurfaceMetalTests.keepsThePictureUntilAFreshLayerShows") { try keepsThePictureUntilAFreshLayerShows() },
    ]

    /// The process's renderer when its setup has ended, or nil on a Mac
    /// without a Metal device.
    static func readyRenderer() throws -> MetalRenderer? {
        MetalSetup.shared.start()
        try MainLoop.wait { !MetalSetup.shared.isMaking }
        try check(MetalSetup.shared.failure == nil, "The setup of Metal failed: \(MetalSetup.shared.failure ?? "").")
        return MetalSetup.shared.renderer
    }

    /// Runs nothing on a Mac without a Metal device.
    /// The GPU fails the first `failing` frames.
    private static func withSurface(manual: Bool, crowded: Bool = false, failing: Int = 0, _ body: (MetalSurface, HeldLayers) throws -> Void) throws {
        let clock = FrameClock.shared
        let before = clock.manual
        clock.use(manual: manual)
        defer { clock.use(manual: before) }
        let layers = HeldLayers()
        layers.crowded = crowded
        defer { for layer in layers.all { layer.end() } }
        guard let renderer = try readyRenderer() else { return }
        let left = Mutex(failing)
        let surface = MetalSurface(renderer, over: CALayer(), makeLayer: layers.make) { done in
            let fails = left.withLock { left in
                defer { left = max(0, left - 1) }
                return left > 0
            }
            return fails ? "the test's fault" : MetalSurface.fault(done)
        }
        defer { surface.remove(mayWait: false) }
        surface.layout(width: 40, height: 30, scale: 2)
        try body(surface, layers)
    }

    private static func draw(_ surface: MetalSurface, observed: FrameRecords.Draw? = nil) -> Bool {
        surface.frame(Tessellation([], base: Affine()), background: [1, 0, 0, 1], trail: nil, fade: 1, observed: observed)
    }

    /// The display returns, and the frame on its way stays away until the
    /// next tick gives it up.
    private static func stick(_ surface: MetalSurface, _ layers: HeldLayers) throws {
        let before = layers.all.count
        surface.displayReturned()
        for tick in 1..<MetalSurface.patience {
            try check(!draw(surface) && layers.all.count == before, "The frame was given up on tick \(tick).")
        }
    }

    /// Draw a frame that the display never reports, so the next is skipped.
    private static func lose(_ surface: MetalSurface) throws {
        try check(draw(surface), "The frame to lose was not drawn.")
        try MainLoop.wait { surface.inFlight == 0 }
        try check(!draw(surface), "A frame that the GPU finished counted as shown.")
    }

    /// More steps than the layer has drawables: each draws, and the display
    /// can't hold one up.
    private static func steppedFramesNeverUseTheDisplay() throws {
        try withSurface(manual: true) { surface, layers in
            var drawn = 0
            var longest = 0.0
            for _ in 0..<8 {
                let start = HostClock.now()
                if draw(surface) { drawn += 1 }
                longest = max(longest, HostClock.seconds(HostClock.elapsed(from: start, to: HostClock.now())))
                try MainLoop.wait { surface.inFlight == 0 && (surface.awaiting == 0 || layers.asked > 0) }
            }
            try check(layers.waited == 0, "A step waited \(longest) s for a drawable.")
            try check(layers.asked == 0, "A step asked the display for \(layers.asked) drawables.")
            try check(drawn == 8, "\(drawn) of 8 steps drew a frame.")
            try check(surface.target?.pixel(4, 4) == [255, 0, 0, 255], "The last step drew nothing.")
        }
    }

    private static func skipsUntilTheFrameArrives() throws {
        try withSurface(manual: false) { surface, layers in
            for round in 1...5 {
                try lose(surface)
                for _ in 0..<30 { try check(!draw(surface), "A frame was drawn while the last one had not arrived.") }
                try check(layers.asked == round && layers.waited == 0 && layers.all.count == 1, "A skipped frame asked for a drawable in round \(round).")
                let late = try require(layers.last.held.last, "The frame used no drawable.")
                late.release()
                try MainLoop.wait { surface.awaiting == 0 }
                layers.last.forget()
            }
        }
    }

    private static func aLostFrameEndsWithTheDisplay() throws {
        try withSurface(manual: false) { surface, layers in
            surface.displayReturned()
            try check(layers.all.count == 1, "A surface with no frame on its way changed its layer.")
            // More losses than one layer has drawables.
            try lose(surface)
            for round in 1...5 {
                try stick(surface, layers)
                try lose(surface)
                try check(layers.all.count == round + 1 && layers.waited == 0, "Round \(round) did not use one fresh layer.")
            }
        }
    }

    /// A frame is on its way when the app comes to the front, and arrives.
    private static func aHealthySurfaceKeepsItsLayer() throws {
        try withSurface(manual: false) { surface, layers in
            for round in 1...5 {
                try lose(surface)
                surface.displayReturned()
                for _ in 0..<3 { try check(!draw(surface), "A frame was drawn while the last one was on its way.") }
                try require(layers.last.held.last, "The frame used no drawable.").release()
                try MainLoop.wait { surface.awaiting == 0 }
                layers.last.forget()
                // The next frame is not the one in doubt.
                try lose(surface)
                for _ in 0..<(2 * MetalSurface.patience) { _ = draw(surface) }
                try check(layers.all.count == 1, "A healthy surface took a fresh layer in round \(round).")
                try require(layers.last.held.last, "The frame used no drawable.").release()
                try MainLoop.wait { surface.awaiting == 0 }
                layers.last.forget()
            }
        }
    }

    private static func aWaitingLayerKeepsItsSize() throws {
        try withSurface(manual: false, crowded: true) { surface, layers in
            _ = draw(surface)
            try check(surface.outlet.isAsking, "No other thread waits for a drawable.")
            surface.layout(width: 50, height: 30, scale: 2)
            try check(layers.last.drawableSize == CGSize(width: 80, height: 60), "The layer changed while another thread waited on it.")
            layers.last.allow(3)
            try MainLoop.wait { !surface.outlet.isAsking }
            try check(layers.last.drawableSize == CGSize(width: 100, height: 60), "The layer did not get its new size after the wait.")
            try MainLoop.wait { surface.inFlight == 0 }
            try check(draw(surface) && surface.awaiting == 1, "The surface did not draw at its new size.")
        }
    }

    /// The GPU fails a frame, and the display reports it later all the same.
    /// The capture has only the display's report.
    private static func aFailedFrameIsReportedOnce() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".db").path
        let session = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
        defer {
            session.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        var ran = false
        try withSurface(manual: false, failing: 1) { surface, layers in
            ran = true
            let tick = ObserveTick(session, window: 0)
            tick.paint = true
            let observed = FrameRecords.Draw(tick, timing: .init(label: "fixture", time: 0.125, link: nil))
            try check(draw(surface, observed: observed), "The frame was not drawn.")
            tick.finish()
            try MainLoop.wait { surface.inFlight == 0 }
            try check(surface.awaiting == 0, "A frame that the GPU failed is still on its way.")
            try require(layers.last.held.first, "The frame used no drawable.").release(shown: false)
            var delivered = false
            MainActorFIFO.shared.post { delivered = true }
            try MainLoop.wait { delivered }
        }
        guard ran else { return }
        session.stop()
        let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
        let rows = try db.prepare("SELECT action FROM transitions WHERE model = 'frame_records' AND action <> '' ORDER BY seq")
        var actions: [String] = []
        while try rows.step() { try actions.append(require(rows.text(0), "A transition has no action.")) }
        try check(actions == ["frame", "gpuPosted", "gpu", "presentedPosted", "presented"], "The capture has \(actions).")
    }

    /// Frames that take longer than a change of size still arrive.
    private static func aDragKeepsItsLayer() throws {
        try withSurface(manual: false) { surface, layers in
            try lose(surface)
            for width in 41...45 { surface.layout(width: Double(width), height: 30, scale: 2) }
            try check(layers.all.count == 1 && surface.awaiting == 1, "A change of size gave up the frame on its way.")
            try require(layers.last.held.last, "The frame used no drawable.").release()
            try MainLoop.wait { surface.awaiting == 0 }
            try check(draw(surface) && layers.last.drawableSize == CGSize(width: 90, height: 60), "The surface did not draw at its new size.")
        }
    }

    private static func aLostFrameEndsWithTheClock() throws {
        try withSurface(manual: false) { surface, layers in
            try lose(surface)
            FrameClock.shared.use(manual: true)
            surface.renew()
            try check(surface.awaiting == 0, "A stepped clock waits for a frame of the display.")
            try check(draw(surface), "The first step was skipped.")
            try MainLoop.wait { surface.inFlight == 0 && surface.awaiting == 0 }
            try check(layers.asked == 1, "The step asked the display for a drawable.")
        }
    }

    private static func aFailedFrameArrivesOnce() throws {
        for manual in [false, true] {
            try withSurface(manual: manual, failing: 1) { surface, layers in
                try check(draw(surface), "The first frame was not drawn.")
                try MainLoop.wait { surface.inFlight == 0 }
                try check(surface.awaiting == 0, "A frame that the GPU failed is still on its way.")
                try check(draw(surface), "The surface did not draw after a frame that failed.")
                guard !manual else { return }
                // The display reports the failed frame after all.
                try require(layers.last.held.first, "The frame used no drawable.").release(shown: false)
                try MainLoop.wait { surface.inFlight == 0 }
                try check(surface.awaiting == 1, "A second report of one frame counted for the next.")
            }
        }
    }

    private static func waitsOnceForACrowdedLayer() throws {
        // The layer had room before, and lost it to frames never reported.
        try withSurface(manual: false) { surface, layers in
            try check(draw(surface), "The first frame was not drawn.")
            try require(layers.last.held.last, "The frame used no drawable.").release()
            try MainLoop.wait { surface.awaiting == 0 && surface.inFlight == 0 }
            layers.last.allow(0)
            _ = draw(surface)
            try MainLoop.wait {
                if surface.awaiting == 0, surface.inFlight == 0 { _ = draw(surface) }
                return surface.awaiting == 1
            }
            try check(layers.waitedOnMain == 1 && layers.all.count == 2,
                      "The surface waited \(layers.waitedOnMain) times on \(layers.all.count) layers.")
        }
        // A new layer has no room, and later has.
        try withSurface(manual: false, crowded: true) { surface, layers in
            _ = draw(surface)
            try MainLoop.wait {
                if surface.inFlight == 0 { _ = draw(surface) }
                return layers.waited == 2
            }
            layers.last.allow(3)
            try MainLoop.wait {
                if surface.awaiting == 0, surface.inFlight == 0 { _ = draw(surface) }
                return surface.awaiting == 1
            }
            try check(layers.waitedOnMain == 1 && layers.all.count == 1,
                      "The surface waited \(layers.waitedOnMain) times on \(layers.all.count) layers.")
        }
    }

    /// The surface is gone, or has a fresh layer, before the wait ends.
    private static func aLateDrawableGoesBack() throws {
        for removed in [true, false] {
            try withSurface(manual: false, crowded: true) { surface, layers in
                _ = draw(surface)
                let old = layers.last
                try MainLoop.wait { old.waited == 2 }
                try MainLoop.wait { surface.inFlight == 0 }
                if removed {
                    surface.remove(mayWait: false)
                    old.allow(3)
                } else {
                    // The fresh layer has no room either, so only its own
                    // drawable may free it.
                    try stick(surface, layers)
                    // The old wait ends while this one holds the main thread.
                    var ended = false
                    layers.whileMainWaits = {
                        old.allow(3)
                        ended = old.waitUntilLent()
                    }
                    _ = draw(surface)
                    try check(ended, "The old layer gave no drawable while the main thread waited.")
                    try check(layers.all.count == 2 && surface.outlet.isEmpty, "The surface has no crowded fresh layer.")
                }
                try MainLoop.wait { old.gotBack && surface.inFlight == 0 && (removed || old.superlayer == nil) }
                try check(old.held.isEmpty && surface.awaiting == 0, "A late drawable was used.")
                guard !removed else { return }
                try check(surface.outlet.isEmpty, "A drawable of the old layer freed the fresh one.")
                layers.last.allow(3)
                try MainLoop.wait {
                    if surface.awaiting == 0, surface.inFlight == 0 { _ = draw(surface) }
                    return surface.awaiting == 1
                }
                try check(layers.all.count == 2 && layers.last.held.count == 1 && old.held.isEmpty,
                          "The surface did not draw on its fresh layer.")
            }
        }
    }

    private static func keepsThePictureUntilAFreshLayerShows() throws {
        try withSurface(manual: false) { surface, layers in
            try check(draw(surface), "The first frame was not drawn.")
            let shown = layers.last
            try require(shown.held.last, "The frame used no drawable.").release()
            try MainLoop.wait { surface.awaiting == 0 }
            try lose(surface)
            for _ in 0..<3 {
                try stick(surface, layers)
                try lose(surface)
                try check(shown.superlayer === surface.stage && surface.stage.sublayers?.count == 2, "The last picture was removed before a new one.")
            }
            try stick(surface, layers)
            try check(draw(surface), "The surface did not draw on the fresh layer.")
            try require(layers.last.held.last, "The frame used no drawable.").release(shown: false)
            try MainLoop.wait { surface.awaiting == 0 && surface.inFlight == 0 }
            try check(shown.superlayer === surface.stage, "A frame that was dropped removed the last picture.")
            try check(draw(surface), "The surface did not draw after a dropped frame.")
            try require(layers.last.held.last, "The frame used no drawable.").release()
            try MainLoop.wait { surface.awaiting == 0 }
            try check(surface.stage.sublayers?.count == 1 && layers.last.superlayer === surface.stage, "The old layer stayed under the new one.")
        }
    }
}
