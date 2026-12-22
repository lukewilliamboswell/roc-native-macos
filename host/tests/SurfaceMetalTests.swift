import AppKit
import Metal
import QuartzCore
import Synchronization
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport

/// A layer that keeps every drawable it hands out, as one does while the
/// display takes no frames. As `nextDrawable` documents, it waits a second
/// when all of them are in use, and then has none.
private final class HeldLayer: CAMetalLayer {
    private(set) var held: [HeldDrawable] = []
    private(set) var asked = 0
    private(set) var waited = 0

    /// A drawable that arrived is free again.
    func forget() { held.removeLast() }

    override func nextDrawable() -> (any CAMetalDrawable)? {
        asked += 1
        guard held.count < maximumDrawableCount else {
            waited += 1
            Thread.sleep(forTimeInterval: 1)
            return nil
        }
        guard let real = super.nextDrawable() else { return nil }
        let drawable = HeldDrawable(real)
        held.append(drawable)
        return drawable
    }
}

/// A layer's own drawable, except that only the test says when it arrives.
private final class HeldDrawable: NSObject, CAMetalDrawable, @unchecked Sendable {
    private let real: any CAMetalDrawable
    var texture: MTLTexture { real.texture }
    var layer: CAMetalLayer { real.layer }
    var drawableID: Int { real.drawableID }
    let presentedTime: CFTimeInterval = 0
    private let handlers = Mutex<[@Sendable (any MTLDrawable) -> Void]>([])

    init(_ real: any CAMetalDrawable) { self.real = real }

    /// Metal asks a drawable for more than its protocol has.
    override func forwardingTarget(for selector: Selector!) -> Any? { real }

    func present() { real.present() }
    func present(at time: CFTimeInterval) { real.present(at: time) }
    func present(afterMinimumDuration duration: CFTimeInterval) { real.present(afterMinimumDuration: duration) }
    func addPresentedHandler(_ block: @escaping MTLDrawablePresentedHandler) {
        handlers.withLock { $0.append(block) }
    }

    /// The display lets go of the frame.
    func release() {
        let waiting = handlers.withLock { handlers in
            defer { handlers = [] }
            return handlers
        }
        for handler in waiting { handler(self) }
    }
}

@MainActor
enum SurfaceMetalTests {
    static let cases: [Case] = [
        Case("SurfaceMetalTests.steppedFramesNeverUseTheDisplay") { try steppedFramesNeverUseTheDisplay() },
        Case("SurfaceMetalTests.drawsAgainAfterNothingWasShown") { try drawsAgainAfterNothingWasShown() },
    ]

    /// A surface on a held layer, or nil on a Mac without a Metal device.
    private static func withSurface(manual: Bool, _ body: (MetalSurface, HeldLayer) throws -> Void) throws {
        let clock = FrameClock.shared
        let before = clock.manual
        clock.use(manual: manual)
        defer { clock.use(manual: before) }
        let layer = HeldLayer()
        guard let surface = MetalSurface.make(over: CALayer(), layer: layer) else { return }
        defer { surface.remove(mayWait: false) }
        surface.layout(width: 40, height: 30, scale: 2)
        try body(surface, layer)
    }

    private static func draw(_ surface: MetalSurface) -> Bool {
        surface.frame(Tessellation([], base: Affine()), background: [1, 0, 0, 1], trail: nil, fade: 1)
    }

    /// More steps than the layer has drawables: each draws, and the display
    /// can't hold one up.
    private static func steppedFramesNeverUseTheDisplay() throws {
        try withSurface(manual: true) { surface, layer in
            var drawn = 0
            var longest = 0.0
            for _ in 0..<8 {
                let start = HostClock.now()
                if draw(surface) { drawn += 1 }
                longest = max(longest, HostClock.seconds(HostClock.elapsed(from: start, to: HostClock.now())))
                try MainLoop.wait { surface.inFlight == 0 && (surface.awaiting == 0 || layer.asked > 0) }
            }
            try check(layer.waited == 0, "A step waited \(longest) s for a drawable.")
            try check(layer.asked == 0, "A step asked the display for \(layer.asked) drawables.")
            try check(drawn == 8, "\(drawn) of 8 steps drew a frame.")
            try check(surface.target?.pixel(4, 4) == [255, 0, 0, 255], "The last step drew nothing.")
        }
    }

    /// While a frame has not arrived, later ones are skipped and nothing
    /// waits. The surface goes on when the display lets go of it.
    private static func drawsAgainAfterNothingWasShown() throws {
        try withSurface(manual: false) { surface, layer in
            for round in 1...5 {
                try check(draw(surface), "Round \(round) did not draw.")
                for _ in 0..<30 {
                    try check(!draw(surface), "A frame was drawn while the last one had not arrived.")
                }
                try MainLoop.wait { surface.inFlight == 0 }
                try check(!draw(surface), "A frame that the GPU finished counted as shown.")
                try check(layer.asked == round && layer.waited == 0, "The surface asked for \(layer.asked) drawables in round \(round).")
                let late = try require(layer.held.last, "The frame used no drawable.")
                late.release()
                try MainLoop.wait { surface.awaiting == 0 }
                layer.forget()
            }
        }
    }
}
