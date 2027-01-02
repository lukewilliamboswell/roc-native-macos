// The Metal renderer of a drawing surface (Drawing.swift).
//
// A surface that is display-paced or has shaders draws with Metal when the Mac
// has a Metal device (`MTLCreateSystemDefaultDevice`) and the renderer is not
// forced to Core Graphics (`SurfaceRenderer`). Another on-demand surface, a Mac
// without a device and, by default, a spec draw with Core Graphics, the reference.
//
// Each frame renders into one of two textures at the full backing
// resolution, in the order the Core Graphics renderer draws: clear to the
// background, the previous frame (the other texture) as a quad through the
// trail's transform at `0.5^(dt / half-life)` of its opacity, then the
// scene. The texture is then copied into the `CAMetalLayer`'s drawable and
// presented; a repaint shows the presented drawable again, so it never fades
// the trail.
//
// The scene's figures are drawn on the GPU by stencil, then cover: a fill's
// path is flattened (curves to segments) and fanned into triangles that add
// their winding to the stencil, and a stroke is tessellated into a quad per
// segment and a disk per point (round joins and caps) that mark it; one quad
// over the figure's bounds then paints where the stencil is not zero (the
// nonzero rule, and a stroke's overlaps painted once) and zeroes it for the
// next figure. Rendering is 4x multisampled and resolved into the texture.
//
// The shaders are source in this file, compiled once with
// `makeLibrary(source:options:)`, so the host build has no Metal step. The
// device and its pipelines are made once for the process, on a queue of
// their own (`MetalSetup`). Until they are there, surfaces draw with Core
// Graphics. Frames are drawn on the main thread and never call the engine.

import AppKit
import HostCore
import HostObserve
import Metal
import QuartzCore

/// Which renderer a surface that asks for Metal uses.
package enum SurfaceRenderer {
    /// Metal when there is a device, else Core Graphics.
    case auto
    case metal
    case cg

    /// `ROC_SURFACE_RENDERER` (`auto`, `metal` or `cg`), or a spec's
    /// `(renderer …)` step; a spec draws with Core Graphics unless told.
    @MainActor package static var choice: SurfaceRenderer = {
        if let word = Settings.current.surfaceRenderer {
            guard let chosen = named(word) else { fatal("ROC_SURFACE_RENDERER=\(word) is not auto, metal or cg") }
            return chosen
        }
        return Settings.current.frames == .manual ? .cg : .auto
    }()

    package static func named(_ word: String) -> SurfaceRenderer? {
        if word == "auto" { return .auto }
        if word == "metal" { return .metal }
        if word == "cg" { return .cg }
        return nil
    }

    /// Whether a surface that asks for Metal draws with it, now or when its
    /// setup is done. `metal` without a device falls back to Core Graphics.
    @MainActor static var mayUseMetal: Bool { choice != .cg && MetalSetup.shared.mayBeReady }
}

// MARK: - The setup

/// Makes the process's one renderer, away from the main thread: finding the
/// device and compiling the shaders can take half a second. It starts with
/// the first surface in a window that may draw with Metal, and nobody waits
/// for it but a spec's step that asks for Metal.
@MainActor
package final class MetalSetup {
    private enum State: Sendable {
        case idle
        case making
        case ready(MetalRenderer)
        /// This Mac has no Metal device.
        case absent
        case failed(String)
    }

    package private(set) static var shared = MetalSetup { try MetalRenderer.make() }
    /// Surfaces use `setup` from now on.
    static func use(_ setup: MetalSetup) { shared = setup }

    /// The setup, and then each shader of the app.
    nonisolated static let queue = DispatchQueue(label: "roc-native-macos.metal", qos: .userInitiated, attributes: .concurrent)

    private let make: @Sendable () throws -> MetalRenderer?
    private var state = State.idle
    private var finished: [() -> Void] = []
    /// The app's shaders that are compiling.
    private var compiles = 0
    private var settling: [CheckedContinuation<Void, Never>] = []

    /// Makes each layer that a surface shows its frames on.
    let makeLayer: () -> CAMetalLayer

    init(makeLayer: @escaping () -> CAMetalLayer = { CAMetalLayer() }, _ make: @escaping @Sendable () throws -> MetalRenderer?) {
        self.makeLayer = makeLayer
        self.make = make
    }

    package var renderer: MetalRenderer? {
        if case .ready(let renderer) = state { return renderer }
        return nil
    }

    var isMaking: Bool {
        if case .making = state { return true }
        return false
    }

    var mayBeReady: Bool {
        switch state {
        case .idle, .making, .ready: return true
        case .absent, .failed: return false
        }
    }

    /// Why there is no renderer although the Mac has a device.
    package var failure: String? {
        if case .failed(let why) = state { return why }
        return nil
    }

    package func start() {
        guard case .idle = state else { return }
        state = .making
        let make = make, session = Observe.current
        MetalSetup.queue.async {
            let work: () -> State = {
                do {
                    guard let renderer = try make() else { return .absent }
                    return .ready(renderer)
                } catch {
                    return .failed(String(describing: error))
                }
            }
            let made: State
            if let session { made = session.measure(.metalSetup, work) } else { made = work() }
            MainActorHop.post { [self] in finish(made) }
        }
    }

    private func finish(_ made: State) {
        state = made
        if let failure { fputs("roc-native-macos: drawing surfaces use Core Graphics, because \(failure)\n", __stderrp) }
        let calls = finished
        finished = []
        for call in calls { call() }
        resumeSettled()
    }

    /// Call when the setup that is running has ended.
    func whenFinished(_ call: @escaping () -> Void) { finished.append(call) }

    /// Run a shader's compile off the main thread, and `done` on it.
    func compile<Made: Sendable>(_ work: @escaping @Sendable () -> Made, done: @escaping @MainActor @Sendable (Made) -> Void) {
        compiles += 1
        let session = Observe.current
        MetalSetup.queue.async {
            let made: Made
            if let session { made = session.measure(.shaderCompile, work) } else { made = work() }
            MainActorHop.post { [self] in
                done(made)
                compiles -= 1
                resumeSettled()
            }
        }
    }

    /// Nothing that a frame needs is still being made. A setup that no
    /// surface will draw with does not count.
    var isSettled: Bool { compiles == 0 && !(isMaking && SurfaceRenderer.choice != .cg) }

    func settled() async {
        while !isSettled {
            await withCheckedContinuation { settling.append($0) }
        }
    }

    /// The setup has ended. This starts it when no surface has.
    package func done() async {
        start()
        while isMaking {
            await withCheckedContinuation { settling.append($0) }
        }
    }

    private func resumeSettled() {
        let waiting = settling
        settling = []
        for continuation in waiting { continuation.resume() }
    }
}

// MARK: - The device and its pipelines

/// The device, its queue and the pipeline states. Nothing in it changes, and
/// Metal lets every thread use each of them.
package final class MetalRenderer: @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static let samples = 4
    static let colorFormat = MTLPixelFormat.bgra8Unorm

    package let device: MTLDevice
    let queue: MTLCommandQueue
    /// The previous frame as a textured quad.
    let image: MTLRenderPipelineState
    /// Triangles into the stencil alone.
    let mark: MTLRenderPipelineState
    /// A figure's bounds, painted where the stencil is set.
    let cover: MTLRenderPipelineState
    let always: MTLDepthStencilState
    let winding: MTLDepthStencilState
    let evenOdd: MTLDepthStencilState
    let union: MTLDepthStencilState
    let paint: MTLDepthStencilState
    /// The full-surface quad a shader stage draws (SurfaceShaders.swift).
    let fullVertex: MTLFunction

    /// The renderer of the system's default device, or nil on a Mac or a
    /// virtual machine without one.
    static func make() throws -> MetalRenderer? {
        try MTLCreateSystemDefaultDevice().map { try MetalRenderer(device: $0) }
    }

    private init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw Failure("the Metal device made no command queue") }
        self.queue = queue
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: MetalRenderer.shaders, options: nil) }
        catch { throw Failure("their Metal shaders did not compile: \(error.localizedDescription)") }
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw Failure("the Metal shaders have no \(name)") }
            return f
        }
        func pipeline(_ vertex: String, _ fragment: String, writes: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = try function(vertex)
            d.fragmentFunction = try function(fragment)
            d.rasterSampleCount = MetalRenderer.samples
            d.stencilAttachmentPixelFormat = .stencil8
            let c = d.colorAttachments[0]!
            c.pixelFormat = MetalRenderer.colorFormat
            if writes {
                // Premultiplied source over.
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            } else {
                c.writeMask = []
            }
            do { return try device.makeRenderPipelineState(descriptor: d) }
            catch { throw Failure("the Metal pipeline of \(vertex) and \(fragment) failed: \(error.localizedDescription)") }
        }
        fullVertex = try function("roc_full_vertex")
        image = try pipeline("image_vertex", "image_fragment", writes: true)
        mark = try pipeline("shape_vertex", "solid_fragment", writes: false)
        cover = try pipeline("shape_vertex", "solid_fragment", writes: true)
        func state(_ compare: MTLCompareFunction, front: MTLStencilOperation, back: MTLStencilOperation, writeMask: UInt32 = 0xFFFF_FFFF) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            let f = MTLStencilDescriptor()
            f.stencilCompareFunction = compare
            f.depthStencilPassOperation = front
            f.writeMask = writeMask
            let b = MTLStencilDescriptor()
            b.stencilCompareFunction = compare
            b.depthStencilPassOperation = back
            b.writeMask = writeMask
            d.frontFaceStencil = f
            d.backFaceStencil = b
            guard let s = device.makeDepthStencilState(descriptor: d) else { throw Failure("the Metal device made no stencil state") }
            return s
        }
        always = try state(.always, front: .keep, back: .keep)
        winding = try state(.always, front: .incrementWrap, back: .decrementWrap)
        evenOdd = try state(.always, front: .invert, back: .invert, writeMask: 0x01)
        union = try state(.always, front: .replace, back: .replace)
        paint = try state(.notEqual, front: .zero, back: .zero)
    }

    /// Points to clip space: `view` is (2 / width, -2 / height) in points.
    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    vertex float4 shape_vertex(uint id [[vertex_id]], const device float2 *points [[buffer(0)]], constant float2 &view [[buffer(1)]]) {
        float2 p = points[id];
        return float4(p.x * view.x - 1.0, 1.0 + p.y * view.y, 0.0, 1.0);
    }

    fragment float4 solid_fragment(constant float4 &color [[buffer(0)]]) {
        return color;
    }

    struct Textured {
        float4 position [[position]];
        float2 uv;
    };

    vertex Textured image_vertex(uint id [[vertex_id]], constant float4 *quad [[buffer(0)]]) {
        Textured out;
        out.position = float4(quad[id].xy, 0.0, 1.0);
        out.uv = quad[id].zw;
        return out;
    }

    fragment float4 image_fragment(Textured in [[stage_in]], texture2d<float> image [[texture(0)]], constant float &alpha [[buffer(0)]]) {
        constexpr sampler linear(filter::linear, address::clamp_to_zero);
        return image.sample(linear, in.uv) * alpha;
    }

    struct RocTextured {
        float4 position [[position]];
        float2 uv;
    };

    """ + ShaderSource.vertexSource
}

// MARK: - Tessellation

/// A 2D affine transform: `x' = a x + c y + tx`, `y' = b x + d y + ty`.
struct Affine: Equatable, Sendable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0

    /// This transform after `m` (as a canvas's concatenation).
    func concat(_ m: Affine) -> Affine {
        Affine(a: a * m.a + c * m.b, b: b * m.a + d * m.b, c: a * m.c + c * m.d, d: b * m.c + d * m.d,
               tx: a * m.tx + c * m.ty + tx, ty: b * m.tx + d * m.ty + ty)
    }

    var determinant: Double { a * d - b * c }

    /// How much it scales lengths, on average.
    var scale: Double { abs(determinant).squareRoot() }

    /// The inverse transform, or nil if singular or non-finite.
    var inverted: Affine? {
        let det = determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let inv = Affine(
            a: d / det,
            b: -b / det,
            c: -c / det,
            d: a / det,
            tx: (c * ty - d * tx) / det,
            ty: (b * tx - a * ty) / det
        )
        guard inv.a.isFinite, inv.b.isFinite, inv.c.isFinite, inv.d.isFinite, inv.tx.isFinite, inv.ty.isFinite else { return nil }
        return inv
    }

    func transform(_ x: Double, _ y: Double) -> (Double, Double) {
        (a * x + c * y + tx, b * x + d * y + ty)
    }

    func transform(_ r: ClipRect) -> ClipRect {
        let p0 = transform(r.minX, r.minY)
        let p1 = transform(r.maxX, r.minY)
        let p2 = transform(r.minX, r.maxY)
        let p3 = transform(r.maxX, r.maxY)
        return ClipRect(
            minX: min(p0.0, min(p1.0, min(p2.0, p3.0))),
            minY: min(p0.1, min(p1.1, min(p2.1, p3.1))),
            maxX: max(p0.0, max(p1.0, max(p2.0, p3.0))),
            maxY: max(p0.1, max(p1.1, max(p2.1, p3.1)))
        )
    }
}

/// One figure of a frame: its triangles' place in the vertex list, the
/// quad over its bounds, its rule, its clip rect and its colour (premultiplied sRGB).
struct Figure {
    let fill: Bool
    let evenOdd: Bool
    let start: Int
    let count: Int
    let cover: Int
    let clip: ClipRect?
    let red: Float, green: Float, blue: Float, alpha: Float
}

/// A frame's steps as triangles in view points.
struct Tessellation {
    var vertices: [Float] = []
    var figures: [Figure] = []

    /// `steps` mapped by `base` (the scene's space in points). Colours
    /// resolve in the current drawing appearance.
    init(_ steps: [DrawStep], base: Affine, viewClip: ClipRect? = nil) {
        var ctm = base
        var alpha = 1.0
        var activeClip: ClipRect? = nil
        var emptyClip = viewClip?.isEmpty == true
        var saved: [(ctm: Affine, alpha: Double, clip: ClipRect?, empty: Bool)] = []

        func emitFigure(fill: Bool, evenOdd: Bool, color: NSColor, alpha effectiveAlpha: Double, build: (inout Bounds) -> Void) {
            guard !emptyClip, effectiveAlpha > 0 else { return }
            let start = vertices.count / 2
            var box = Bounds()
            build(&box)
            let count = vertices.count / 2 - start
            guard count > 0, box.valid else { return }
            let cover = vertices.count / 2
            for (x, y) in [(box.minX, box.minY), (box.maxX, box.minY), (box.minX, box.maxY), (box.maxX, box.minY), (box.maxX, box.maxY), (box.minX, box.maxY)] {
                vertices.append(Float(x))
                vertices.append(Float(y))
            }
            let rgb = color.usingColorSpace(.sRGB)
            let a = Double(rgb?.alphaComponent ?? 0) * effectiveAlpha
            figures.append(Figure(
                fill: fill, evenOdd: evenOdd, start: start, count: count, cover: cover, clip: activeClip,
                red: Float(Double(rgb?.redComponent ?? 0) * a), green: Float(Double(rgb?.greenComponent ?? 0) * a),
                blue: Float(Double(rgb?.blueComponent ?? 0) * a), alpha: Float(a)))
        }

        func emitStroke(path: [PathStep], color: NSColor, width: Double, pen: PenStyle, cache: StrokeCache?, m: Affine, alpha baseAlpha: Double) {
            guard width > 0 else { return }
            let isConstant = pen.scaling == .constant
            if isConstant, m.inverted == nil { return }
            let unitScale = isConstant ? 1.0 : max(m.scale, 1e-6)
            let tolerance = 0.25 / max(m.scale, 1e-6)
            let effectiveCache = cache ?? StrokeCache(path: path)
            let boundClip = activeClip.flatMap { c in viewClip.map { c.intersection($0) } ?? c } ?? viewClip

            if pen.dash != nil {
                let dashResult: DashResult
                if isConstant {
                    let key = StrokeCache.DashKey(scale: 1.0, clip: boundClip, pen: pen, constantTransform: m)
                    dashResult = effectiveCache.dashRuns(key: key, tolerance: tolerance, transform: m)
                } else {
                    let localClip = boundClip.flatMap { c in m.inverted.map { $0.transform(c) } }
                    let key = StrokeCache.DashKey(scale: unitScale, clip: localClip, pen: pen)
                    dashResult = effectiveCache.dashRuns(key: key, tolerance: tolerance)
                }
                switch dashResult {
                case .skip:
                    return
                case let .solid(alphaScale):
                    let subpaths = effectiveCache.flattened(tolerance: tolerance)
                    emitFigure(fill: false, evenOdd: false, color: color, alpha: baseAlpha * alphaScale) { box in
                        if isConstant {
                            let transformed = Tessellation.transform(subpaths, by: m)
                            strokeSubpaths(transformed, width / 2, pen: pen, Affine(), &box)
                        } else {
                            strokeSubpaths(subpaths, width / 2, pen: pen, m, &box)
                        }
                    }
                case let .runs(runs, _):
                    let runSubpaths = runs.map { (points: $0, closed: false) }
                    emitFigure(fill: false, evenOdd: false, color: color, alpha: baseAlpha) { box in
                        strokeSubpaths(runSubpaths, width / 2, pen: pen, isConstant ? Affine() : m, &box)
                    }
                }
            } else {
                let subpaths = effectiveCache.flattened(tolerance: tolerance)
                emitFigure(fill: false, evenOdd: false, color: color, alpha: baseAlpha) { box in
                    if isConstant {
                        let transformed = Tessellation.transform(subpaths, by: m)
                        strokeSubpaths(transformed, width / 2, pen: pen, Affine(), &box)
                    } else {
                        strokeSubpaths(subpaths, width / 2, pen: pen, m, &box)
                    }
                }
            }
        }

        for step in steps {
            switch step {
            case let .figure(fill, evenOdd, color, _, width, pen, path, cache):
                guard !emptyClip else { continue }
                if fill {
                    let subpaths = (cache ?? StrokeCache(path: path)).flattened(tolerance: 0.25 / max(ctm.scale, 1e-6))
                    emitFigure(fill: true, evenOdd: evenOdd, color: color, alpha: alpha) { box in
                        for sub in subpaths where sub.points.count >= 6 {
                            let p = sub.points
                            for i in stride(from: 2, to: p.count - 2, by: 2) {
                                add(ctm, p[0], p[1], &box)
                                add(ctm, p[i], p[i + 1], &box)
                                add(ctm, p[i + 2], p[i + 3], &box)
                            }
                        }
                    }
                } else {
                    emitStroke(path: path, color: color, width: width, pen: pen, cache: cache, m: ctm, alpha: alpha)
                }
            case let .symbol(kind, x, y, size, fill, stroke, scaling):
                guard !emptyClip, size > 0 else { continue }
                if scaling == .constant {
                    guard ctm.inverted != nil else { continue }
                    let pt = ctm.transform(x, y)
                    let symPath = SymbolPath.steps(kind: kind, x: pt.0, y: pt.1, size: size)
                    let subpaths = Tessellation.flattenSubpaths(symPath, tolerance: 0.25)
                    if let fill {
                        if kind.isOpenStroke {
                            var openPen = PenStyle()
                            openPen.cap = .butt
                            emitFigure(fill: false, evenOdd: false, color: fill.color, alpha: alpha) { box in
                                strokeSubpaths(subpaths, max(0.5, size * 0.1), pen: openPen, Affine(), &box)
                            }
                        } else {
                            emitFigure(fill: true, evenOdd: false, color: fill.color, alpha: alpha) { box in
                                for sub in subpaths where sub.points.count >= 6 {
                                    let p = sub.points
                                    for i in stride(from: 2, to: p.count - 2, by: 2) {
                                        add(Affine(), p[0], p[1], &box)
                                        add(Affine(), p[i], p[i + 1], &box)
                                        add(Affine(), p[i + 2], p[i + 3], &box)
                                    }
                                }
                            }
                        }
                    }
                    if let stroke {
                        var strokePen = stroke.pen
                        strokePen.scaling = .constant
                        emitStroke(path: symPath, color: stroke.color, width: stroke.width, pen: strokePen, cache: nil, m: Affine(), alpha: alpha)
                    }
                } else {
                    let symPath = SymbolPath.steps(kind: kind, x: x, y: y, size: size)
                    let subpaths = Tessellation.flattenSubpaths(symPath, tolerance: 0.25 / max(ctm.scale, 1e-6))
                    if let fill {
                        if kind.isOpenStroke {
                            var openPen = PenStyle()
                            openPen.cap = .butt
                            emitFigure(fill: false, evenOdd: false, color: fill.color, alpha: alpha) { box in
                                strokeSubpaths(subpaths, max(0.5, size * 0.1), pen: openPen, ctm, &box)
                            }
                        } else {
                            emitFigure(fill: true, evenOdd: false, color: fill.color, alpha: alpha) { box in
                                for sub in subpaths where sub.points.count >= 6 {
                                    let p = sub.points
                                    for i in stride(from: 2, to: p.count - 2, by: 2) {
                                        add(ctm, p[0], p[1], &box)
                                        add(ctm, p[i], p[i + 1], &box)
                                        add(ctm, p[i + 2], p[i + 3], &box)
                                    }
                                }
                            }
                        }
                    }
                    if let stroke {
                        emitStroke(path: symPath, color: stroke.color, width: stroke.width, pen: stroke.pen, cache: nil, m: ctm, alpha: alpha)
                    }
                }
            case let .clip(x, y, width, height):
                let mapped = ctm.transform(ClipRect(minX: x, minY: y, maxX: x + width, maxY: y + height))
                activeClip = activeClip.map { $0.intersection(mapped) } ?? mapped
                if width == 0 || height == 0 || mapped.isEmpty || activeClip?.isEmpty == true {
                    emptyClip = true
                }
            // A surface that holds text draws with Core Graphics.
            case .text: break
            case .save:
                saved.append((ctm: ctm, alpha: alpha, clip: activeClip, empty: emptyClip))
            case .restore:
                if let prev = saved.popLast() {
                    ctm = prev.ctm
                    alpha = prev.alpha
                    activeClip = prev.clip
                    emptyClip = prev.empty
                } else {
                    ctm = base
                    alpha = 1
                    activeClip = nil
                    emptyClip = viewClip?.isEmpty == true
                }
            case let .transform(a, b, c, d, tx, ty):
                ctm = ctm.concat(Affine(a: a, b: b, c: c, d: d, tx: tx, ty: ty))
            case let .opacity(amount):
                alpha *= amount
            }
        }
    }

    /// A figure's bounds in view points.
    struct Bounds {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        var valid: Bool { minX <= maxX && minY <= maxY }
    }

    private static func transform(_ subpaths: [(points: [Double], closed: Bool)], by m: Affine) -> [(points: [Double], closed: Bool)] {
        subpaths.map { sub in
            var out: [Double] = []
            out.reserveCapacity(sub.points.count)
            for i in stride(from: 0, to: sub.points.count, by: 2) {
                let pt = m.transform(sub.points[i], sub.points[i + 1])
                out.append(pt.0)
                out.append(pt.1)
            }
            return (points: out, closed: sub.closed)
        }
    }

    private mutating func add(_ m: Affine, _ x: Double, _ y: Double, _ box: inout Bounds) {
        let px = m.a * x + m.c * y + m.tx, py = m.b * x + m.d * y + m.ty
        vertices.append(Float(px))
        vertices.append(Float(py))
        box.minX = min(box.minX, px)
        box.minY = min(box.minY, py)
        box.maxX = max(box.maxX, px)
        box.maxY = max(box.maxY, py)
    }

    private mutating func addDisk(_ m: Affine, _ x: Double, _ y: Double, _ half: Double, _ sides: Int, _ box: inout Bounds) {
        for k in 0..<sides {
            let a0 = 2 * Double.pi * Double(k) / Double(sides), a1 = 2 * Double.pi * Double(k + 1) / Double(sides)
            add(m, x, y, &box)
            add(m, x + half * cos(a0), y + half * sin(a0), &box)
            add(m, x + half * cos(a1), y + half * sin(a1), &box)
        }
    }

    private mutating func addCap(_ m: Affine, _ x: Double, _ y: Double, _ dx: Double, _ dy: Double, _ half: Double, _ cap: StrokeCap, _ sides: Int, _ box: inout Bounds) {
        switch cap {
        case .butt:
            return
        case .round:
            addDisk(m, x, y, half, sides, &box)
        case .square:
            let nx = -dy * half, ny = dx * half
            let ex = dx * half, ey = dy * half
            add(m, x + nx, y + ny, &box); add(m, x + ex + nx, y + ey + ny, &box); add(m, x + ex - nx, y + ey - ny, &box)
            add(m, x + nx, y + ny, &box); add(m, x + ex - nx, y + ey - ny, &box); add(m, x - nx, y - ny, &box)
        }
    }

    private mutating func addJoin(_ m: Affine, _ x: Double, _ y: Double, _ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double, _ half: Double, _ join: StrokeJoin, _ sides: Int, _ box: inout Bounds) {
        let cross = ux * vy - uy * vx
        let dot = ux * vx + uy * vy
        if abs(cross) < 1e-9 {
            if dot <= 0, join == .round { addDisk(m, x, y, half, sides, &box) }
            return
        }
        switch join {
        case .round:
            addDisk(m, x, y, half, sides, &box)
        case .bevel, .miter:
            let sn = cross > 0 ? -1.0 : 1.0
            let nux = -uy * sn * half, nuy = ux * sn * half
            let nvx = -vy * sn * half, nvy = vx * sn * half
            let ax = x + nux, ay = y + nuy
            let bx = x + nvx, by = y + nvy
            if join == .miter {
                let dx = bx - ax, dy = by - ay
                let t = (dx * vy - dy * vx) / cross
                let mx = ax + t * ux, my = ay + t * uy
                let miterLength = ((mx - x) * (mx - x) + (my - y) * (my - y)).squareRoot()
                if miterLength.isFinite, miterLength / half <= PenStyle.miterLimit {
                    add(m, x, y, &box); add(m, ax, ay, &box); add(m, mx, my, &box)
                    add(m, x, y, &box); add(m, mx, my, &box); add(m, bx, by, &box)
                    return
                }
            }
            add(m, x, y, &box); add(m, ax, ay, &box); add(m, bx, by, &box)
        }
    }

    /// Stroke flattened subpaths with the requested join, cap, and miter limit.
    private mutating func strokeSubpaths(_ subpaths: [(points: [Double], closed: Bool)], _ half: Double, pen: PenStyle, _ m: Affine, _ box: inout Bounds) {
        let sides = min(48, max(8, Int((half * max(m.scale, 1e-6) * 2).rounded(.up))))
        for sub in subpaths where sub.points.count >= 2 {
            let p = sub.points
            var pts: [(Double, Double)] = []
            pts.reserveCapacity(p.count / 2)
            for i in stride(from: 0, to: p.count, by: 2) {
                let pt = (p[i], p[i + 1])
                if let last = pts.last, abs(last.0 - pt.0) <= 1e-12 && abs(last.1 - pt.1) <= 1e-12 {
                    continue
                }
                pts.append(pt)
            }
            let isClosed = sub.closed && pts.count >= 2
            if isClosed, pts.count >= 2,
               let first = pts.first, let last = pts.last,
               abs(first.0 - last.0) <= 1e-12 && abs(first.1 - last.1) <= 1e-12 {
                pts.removeLast()
            }
            guard !pts.isEmpty else { continue }
            if pts.count == 1 {
                addCap(m, pts[0].0, pts[0].1, 1, 0, half, pen.cap, sides, &box)
                continue
            }
            let segCount = isClosed ? pts.count : pts.count - 1
            var dirs: [(Double, Double)] = []
            dirs.reserveCapacity(segCount)
            for i in 0..<segCount {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                let dx = b.0 - a.0, dy = b.1 - a.1
                let len = (dx * dx + dy * dy).squareRoot()
                guard len > 0 else { dirs.append((0, 0)); continue }
                let ux = dx / len, uy = dy / len
                dirs.append((ux, uy))
                let nx = -uy * half, ny = ux * half
                add(m, a.0 + nx, a.1 + ny, &box); add(m, b.0 + nx, b.1 + ny, &box); add(m, b.0 - nx, b.1 - ny, &box)
                add(m, a.0 + nx, a.1 + ny, &box); add(m, b.0 - nx, b.1 - ny, &box); add(m, a.0 - nx, a.1 - ny, &box)
            }
            if isClosed {
                for i in 0..<pts.count {
                    let prev = dirs[(i + segCount - 1) % segCount]
                    let curr = dirs[i]
                    guard prev != (0, 0), curr != (0, 0) else { continue }
                    addJoin(m, pts[i].0, pts[i].1, prev.0, prev.1, curr.0, curr.1, half, pen.join, sides, &box)
                }
            } else {
                if let first = dirs.first, first != (0, 0) {
                    addCap(m, pts[0].0, pts[0].1, -first.0, -first.1, half, pen.cap, sides, &box)
                }
                if let last = dirs.last, last != (0, 0) {
                    addCap(m, pts[pts.count - 1].0, pts[pts.count - 1].1, last.0, last.1, half, pen.cap, sides, &box)
                }
                for i in 1..<(pts.count - 1) {
                    let prev = dirs[i - 1], curr = dirs[i]
                    guard prev != (0, 0), curr != (0, 0) else { continue }
                    addJoin(m, pts[i].0, pts[i].1, prev.0, prev.1, curr.0, curr.1, half, pen.join, sides, &box)
                }
            }
        }
    }

    /// A path's subpaths as points (x, y pairs), curves flattened to within
    /// `tolerance` units; a closed subpath ends where it began.
    static func flatten(_ path: [PathStep], tolerance: Double) -> [[Double]] {
        flattenSubpaths(path, tolerance: tolerance).map(\.points)
    }

    /// Like `flatten`, preserving whether each subpath was explicitly closed.
    static func flattenSubpaths(_ path: [PathStep], tolerance: Double) -> [(points: [Double], closed: Bool)] {
        var paths: [(points: [Double], closed: Bool)] = []
        var current: [Double] = []
        var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0
        func pieces(_ length: Double) -> Int { min(128, max(2, Int((length / max(tolerance, 1e-6)).squareRoot().rounded(.up)))) }
        for step in path {
            switch step {
            case let .move(px, py):
                if current.count >= 2 { paths.append((points: current, closed: false)) }
                current = [px, py]
                x = px; y = py; startX = px; startY = py
            case let .line(px, py):
                if current.isEmpty { current = [x, y] }
                current += [px, py]
                x = px; y = py
            case let .quad(cx, cy, px, py):
                if current.isEmpty { current = [x, y] }
                let n = pieces(hypot2(cx - x, cy - y) + hypot2(px - cx, py - cy))
                for i in 1...n {
                    let t = Double(i) / Double(n), u = 1 - t
                    current += [u * u * x + 2 * u * t * cx + t * t * px, u * u * y + 2 * u * t * cy + t * t * py]
                }
                x = px; y = py
            case let .curve(ax, ay, bx, by, px, py):
                if current.isEmpty { current = [x, y] }
                let n = pieces(hypot2(ax - x, ay - y) + hypot2(bx - ax, by - ay) + hypot2(px - bx, py - by))
                for i in 1...n {
                    let t = Double(i) / Double(n), u = 1 - t
                    let c0 = u * u * u, c1 = 3 * u * u * t, c2 = 3 * u * t * t, c3 = t * t * t
                    current += [c0 * x + c1 * ax + c2 * bx + c3 * px, c0 * y + c1 * ay + c2 * by + c3 * py]
                }
                x = px; y = py
            case .close:
                if current.count >= 2 {
                    current += [startX, startY]
                    paths.append((points: current, closed: true))
                }
                current = []
                x = startX; y = startY
            }
        }
        if current.count >= 2 { paths.append((points: current, closed: false)) }
        return paths
    }

    private static func hypot2(_ dx: Double, _ dy: Double) -> Double { (dx * dx + dy * dy).squareRoot() }
}

// MARK: - A surface's textures

/// The textures one surface renders into at one size: the two history
/// textures, and the multisampled colour and stencil they resolve from.
@MainActor
final class MetalTarget {
    let renderer: MetalRenderer
    let width: Int
    let height: Int
    /// Pixels per point.
    let scale: Double
    private let frames: [MTLTexture]
    private let multisample: MTLTexture
    private let stencil: MTLTexture
    /// The texture holding the latest frame, and whether it is history.
    private(set) var latest = 0
    private(set) var hasHistory = false
    /// The last frame that Core Graphics drew, for the first trail here.
    private struct Inherited {
        let texture: MTLTexture
        /// The points it covers.
        let width: Double
        let height: Double
    }
    private var inherited: Inherited?

    /// Forget the trail.
    func clear() {
        hasHistory = false
        inherited = nil
    }

    /// Go on from the frame in `bitmap`, premultiplied sRGB with its top row
    /// first and no space between rows, which covers `points`.
    func inherit(_ bitmap: CGContext, width: Int, height: Int, points: CGSize) {
        guard let data = bitmap.data else { return }
        let d = MTLTextureDescriptor()
        d.pixelFormat = .rgba8Unorm
        d.width = width
        d.height = height
        d.usage = .shaderRead
        guard let texture = renderer.device.makeTexture(descriptor: d) else { return }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        texture.replace(region: region, mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)
        inherited = Inherited(texture: texture, width: points.width, height: points.height)
    }

    init(renderer: MetalRenderer, width: Int, height: Int, scale: Double) {
        self.renderer = renderer
        self.width = width
        self.height = height
        self.scale = scale
        let device = renderer.device
        func texture(_ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage) -> MTLTexture {
            MetalTarget.texture(device, width, height, format, samples: samples, usage: usage)
        }
        frames = [texture(MetalRenderer.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead]),
                  texture(MetalRenderer.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead])]
        multisample = texture(MetalRenderer.colorFormat, samples: MetalRenderer.samples, usage: [.renderTarget])
        stencil = texture(.stencil8, samples: MetalRenderer.samples, usage: [.renderTarget])
    }

    /// A private texture of this size.
    static func texture(_ device: MTLDevice, _ width: Int, _ height: Int, _ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage) -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.pixelFormat = format
        d.width = width
        d.height = height
        d.textureType = samples > 1 ? .type2DMultisample : .type2D
        d.sampleCount = samples
        d.usage = usage
        d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { fatal("could not make a \(width)x\(height) Metal texture for a drawing surface") }
        return t
    }

    /// The texture a composite shader draws the screen into (made when one
    /// first runs), and whether the latest frame is shown from it.
    private var screen: MTLTexture?
    private var showsScreen = false

    /// What the latest frame shows: the composite's output, or the frame.
    var texture: MTLTexture { showsScreen ? (screen ?? frames[latest]) : frames[latest] }

    /// Render one frame into the texture the latest is not in: the
    /// background, then either the latest through the warp shader (if
    /// `shaders` has one) or the latest moved by `trail` (if it is history)
    /// at `fade`, then `scene`; then, with a composite shader, that frame
    /// through it into the screen texture. Returns the command buffer,
    /// uncommitted.
    func render(_ scene: Tessellation, background: [Float], trail: Affine?, fade: Double, shaders: ShaderFrame? = nil) -> MTLCommandBuffer? {
        guard let commands = renderer.queue.makeCommandBuffer() else { return nil }
        let target = 1 - latest
        let clear = MTLClearColor(red: Double(background[0]), green: Double(background[1]), blue: Double(background[2]), alpha: Double(background[3]))
        if shaders?.warp != nil, !hasHistory {
            // The warp's first frame reads the background.
            let first = MTLRenderPassDescriptor()
            first.colorAttachments[0].texture = frames[latest]
            first.colorAttachments[0].loadAction = .clear
            first.colorAttachments[0].storeAction = .store
            first.colorAttachments[0].clearColor = clear
            commands.makeRenderCommandEncoder(descriptor: first)?.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = multisample
        color.resolveTexture = frames[target]
        color.loadAction = .clear
        color.storeAction = .multisampleResolve
        color.clearColor = clear
        let s = pass.stencilAttachment!
        s.texture = stencil
        s.loadAction = .clear
        s.storeAction = .dontCare
        s.clearStencil = 0
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let pointsWide = Double(width) / scale, pointsHigh = Double(height) / scale
        if let shaders, let warp = shaders.warp {
            encoder.setRenderPipelineState(warp.pipeline)
            encoder.setDepthStencilState(renderer.always)
            MetalTarget.bind(encoder, shaders, params: shaders.warpParams, image: frames[latest])
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else if let trail, hasHistory || inherited != nil {
            let previous = inherited ?? Inherited(texture: frames[latest], width: pointsWide, height: pointsHigh)
            // The previous frame's corners in clip space, with their texture coordinates.
            var quad: [Float] = []
            for (u, v) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)] {
                let x = u * previous.width, y = v * previous.height
                let px = trail.a * x + trail.c * y + trail.tx, py = trail.b * x + trail.d * y + trail.ty
                quad += [Float(px / pointsWide * 2 - 1), Float(1 - py / pointsHigh * 2), Float(u), Float(v)]
            }
            var alpha = Float(fade)
            encoder.setRenderPipelineState(renderer.image)
            encoder.setDepthStencilState(renderer.always)
            quad.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setFragmentTexture(previous.texture, index: 0)
            encoder.setFragmentBytes(&alpha, length: 4, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if !scene.figures.isEmpty {
            let bytes = scene.vertices.count * 4
            let buffer: MTLBuffer? = scene.vertices.withUnsafeBytes { renderer.device.makeBuffer(bytes: $0.baseAddress!, length: bytes, options: .storageModeShared) }
            guard let buffer else { fatal("could not make a Metal buffer of \(bytes) bytes for a drawing surface") }
            var view: [Float] = [Float(2 / pointsWide), Float(-2 / pointsHigh)]
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            view.withUnsafeMutableBytes { encoder.setVertexBytes($0.baseAddress!, length: 8, index: 1) }
            let fullScissor = MTLScissorRect(x: 0, y: 0, width: width, height: height)
            var currentScissor = fullScissor
            for f in scene.figures {
                let scissor: MTLScissorRect
                if let clip = f.clip {
                    let minX = max(0, min(width, Int((clip.minX * scale).rounded(.down))))
                    let minY = max(0, min(height, Int((clip.minY * scale).rounded(.down))))
                    let maxX = max(0, min(width, Int((clip.maxX * scale).rounded(.up))))
                    let maxY = max(0, min(height, Int((clip.maxY * scale).rounded(.up))))
                    let w = maxX - minX, h = maxY - minY
                    if w <= 0 || h <= 0 { continue }
                    scissor = MTLScissorRect(x: minX, y: minY, width: w, height: h)
                } else {
                    scissor = fullScissor
                }
                if scissor.x != currentScissor.x || scissor.y != currentScissor.y || scissor.width != currentScissor.width || scissor.height != currentScissor.height {
                    encoder.setScissorRect(scissor)
                    currentScissor = scissor
                }
                encoder.setRenderPipelineState(renderer.mark)
                if f.fill {
                    encoder.setDepthStencilState(f.evenOdd ? renderer.evenOdd : renderer.winding)
                } else {
                    encoder.setDepthStencilState(renderer.union)
                }
                encoder.setStencilReferenceValue(1)
                encoder.drawPrimitives(type: .triangle, vertexStart: f.start, vertexCount: f.count)
                var rgba: [Float] = [f.red, f.green, f.blue, f.alpha]
                encoder.setRenderPipelineState(renderer.cover)
                encoder.setDepthStencilState(renderer.paint)
                encoder.setStencilReferenceValue(0)
                rgba.withUnsafeMutableBytes { encoder.setFragmentBytes($0.baseAddress!, length: 16, index: 0) }
                encoder.drawPrimitives(type: .triangle, vertexStart: f.cover, vertexCount: 6)
            }
            if currentScissor.x != fullScissor.x || currentScissor.y != fullScissor.y || currentScissor.width != fullScissor.width || currentScissor.height != fullScissor.height {
                encoder.setScissorRect(fullScissor)
            }
        }
        encoder.endEncoding()
        showsScreen = false
        if let shaders, let composite = shaders.composite {
            // The frame through the composite, into the screen texture; it
            // never feeds back.
            if screen == nil { screen = MetalTarget.texture(renderer.device, width, height, MetalRenderer.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead]) }
            let out = MTLRenderPassDescriptor()
            out.colorAttachments[0].texture = screen
            out.colorAttachments[0].loadAction = .dontCare
            out.colorAttachments[0].storeAction = .store
            if let e = commands.makeRenderCommandEncoder(descriptor: out) {
                e.setRenderPipelineState(composite.pipeline)
                MetalTarget.bind(e, shaders, params: shaders.compositeParams, image: frames[target])
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                e.endEncoding()
                showsScreen = true
            }
        }
        latest = target
        hasHistory = true
        inherited = nil
        return commands
    }

    /// A stage's uniforms, params, audio block and image.
    private static func bind(_ e: MTLRenderCommandEncoder, _ shaders: ShaderFrame, params: [Float], image: MTLTexture) {
        shaders.uniforms.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        let values = params.isEmpty ? [Float(0)] : params
        values.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        shaders.audio.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
        e.setFragmentTexture(image, index: 0)
    }

    /// Copy the latest frame into `image` (same size and format).
    func copy(into commands: MTLCommandBuffer, _ image: MTLTexture) {
        guard image.width == width, image.height == height, let blit = commands.makeBlitCommandEncoder() else { return }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: image, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
    }

    /// Copy a rectangle of the latest frame into a shared buffer in queue order and wait for completion.
    func readback(origin: MTLOrigin, size: MTLSize) -> (buffer: any MTLBuffer, bytesPerRow: Int)? {
        let bytesPerRow = size.width * 4
        let length = bytesPerRow * size.height
        guard origin.x >= 0, origin.y >= 0, origin.x + size.width <= width, origin.y + size.height <= height,
              let buffer = renderer.device.makeBuffer(length: length, options: .storageModeShared),
              let commands = renderer.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { return nil }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin, sourceSize: size,
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        return (buffer, bytesPerRow)
    }

    /// The latest frame's pixel at (`col`, `row`), read back from the GPU:
    /// red, green, blue and alpha, premultiplied, 0 to 255.
    func pixel(_ col: Int, _ row: Int) -> [Int] {
        guard let (buffer, _) = readback(origin: MTLOrigin(x: col, y: row, z: 0), size: MTLSize(width: 1, height: 1, depth: 1))
        else { return [0, 0, 0, 0] }
        let p = buffer.contents().assumingMemoryBound(to: UInt8.self)
        // BGRA in memory.
        return [Int(p[2]), Int(p[1]), Int(p[0]), Int(p[3])]
    }
}

// MARK: - Where frames go

/// Where a surface's finished frames appear. The frame clock supplies it
/// (`FrameClock.screen`), because whatever paces the frames also takes them.
@MainActor
protocol FrameScreen: AnyObject {
    /// The image to put the next frame in, if there is one.
    /// With `inTransaction` it shows together with the other changes to the window.
    func nextImage(width: Int, height: Int, inTransaction: Bool) -> (any FrameImage)?
    /// Wait for a free image without holding the main thread, and say
    /// whether there is one. Another thread uses the screen's layer until
    /// `found` runs, so nothing else may change that layer before.
    func awaitImage(_ found: @escaping @MainActor @Sendable (Bool) -> Void)
}

@MainActor
protocol FrameImage {
    var texture: MTLTexture { get }
    /// Commit `commands`, and show the image when they have drawn it. `arrived`
    /// runs once, on any thread.
    func show(after commands: MTLCommandBuffer, arrived: @escaping @Sendable (FrameArrival) -> Void)
}

/// How a frame's way to its screen ended.
enum FrameArrival: Sendable {
    case never
    /// It is on a screen that has no time of its own.
    case shown
    /// It reached the glass at this time.
    case presented(Double)

    var isShown: Bool {
        if case .never = self { return false }
        return true
    }

    /// 0 when it has none.
    var time: Double {
        if case .presented(let time) = self { return time }
        return 0
    }
}

/// The Mac's display, through the surface's layer. `nextDrawable` waits when
/// every drawable of the layer is in use, so a surface asks for one only
/// when its last frame has arrived.
final class DisplayScreen: FrameScreen {
    private struct Image: FrameImage {
        let drawable: CAMetalDrawable
        let inTransaction: Bool
        var texture: MTLTexture { drawable.texture }

        func show(after commands: MTLCommandBuffer, arrived: @escaping @Sendable (FrameArrival) -> Void) {
            // The time is 0 when the display never showed it.
            drawable.addPresentedHandler { @Sendable in arrived($0.presentedTime > 0 ? .presented($0.presentedTime) : .never) }
            guard inTransaction else {
                commands.present(drawable)
                commands.commit()
                return
            }
            // Core Animation takes the drawable with its next commit, so it is
            // given here. By then the GPU must know what to draw in it.
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        }
    }

    private let layer: CAMetalLayer
    init(_ layer: CAMetalLayer) { self.layer = layer }

    func nextImage(width: Int, height: Int, inTransaction: Bool) -> (any FrameImage)? {
        if layer.presentsWithTransaction != inTransaction { layer.presentsWithTransaction = inTransaction }
        return layer.nextDrawable().map { Image(drawable: $0, inTransaction: inTransaction) }
    }

    private static let waiting = DispatchQueue(label: "roc-native-macos.drawables", qos: .userInitiated, attributes: .concurrent)

    func awaitImage(_ found: @escaping @MainActor @Sendable (Bool) -> Void) {
        // Safe because of what `awaitImage` asks of its caller.
        nonisolated(unsafe) let layer = layer
        DisplayScreen.waiting.async {
            // The drawable is free again when it leaves the pool.
            let isFree = autoreleasepool {
                if case .some = layer.nextDrawable() { return true }
                return false
            }
            MainActorHop.post { found(isFree) }
        }
    }
}

/// The screen of a clock that moves in steps: an image of its own, which a
/// frame reaches when the GPU has drawn it.
final class SteppedScreen: FrameScreen {
    private struct Image: FrameImage {
        let texture: MTLTexture

        func show(after commands: MTLCommandBuffer, arrived: @escaping @Sendable (FrameArrival) -> Void) {
            commands.addCompletedHandler { @Sendable in arrived($0.status == .error ? .never : .shown) }
            commands.commit()
        }
    }

    private let device: MTLDevice
    private var image: MTLTexture?
    init(_ device: MTLDevice) { self.device = device }

    /// Its image is never in use.
    func awaitImage(_ found: @escaping @MainActor @Sendable (Bool) -> Void) { MainActorHop.post { found(true) } }

    func nextImage(width: Int, height: Int, inTransaction: Bool) -> (any FrameImage)? {
        if let image, image.width == width, image.height == height { return Image(texture: image) }
        let made = MetalTarget.texture(device, width, height, MetalRenderer.colorFormat, samples: 1, usage: [.shaderRead])
        image = made
        return Image(texture: made)
    }
}

// MARK: - A surface's layer

/// One screen and the frame on its way there. A surface leaves it behind for
/// a fresh one when the frame may never be reported.
@MainActor
final class FrameOutlet {
    let screen: any FrameScreen
    let layer: CAMetalLayer
    /// The frames that have not arrived. A tick adds none to another:
    /// queued, every later frame reached the glass a refresh or two late,
    /// and the picture lagged as much. Only a new size adds a second one, and
    /// the layer has a third drawable, so the main thread never waits.
    fileprivate(set) var pending: Set<Int> = []
    fileprivate var gaveImage = false
    fileprivate var hasShown = false
    /// A request found no image. The main thread does not ask again until
    /// one is free.
    fileprivate(set) var isEmpty = false
    /// Another thread waits on the layer, so it must not change.
    fileprivate(set) var isAsking = false
    fileprivate var isDiscarded = false
    /// The ticks since the display may have let go of what this outlet waits
    /// for. Nil once that has come after all.
    fileprivate var doubt: Int?

    init(_ screen: any FrameScreen, _ layer: CAMetalLayer) {
        self.screen = screen
        self.layer = layer
    }

    var isFree: Bool { pending.isEmpty && !isEmpty }
    var takesNewSize: Bool { pending.count < 2 && !isEmpty }

    /// Take the layer off its surface, once no other thread waits on it.
    fileprivate func discard() {
        isDiscarded = true
        if !isAsking { layer.removeFromSuperlayer() }
    }

    fileprivate func stoppedAsking() {
        isAsking = false
        if isDiscarded { layer.removeFromSuperlayer() }
    }
}

/// The Metal state of a surface: its layer over the view's own,
/// and its target at the current size.
@MainActor
final class MetalSurface {
    let renderer: MetalRenderer
    /// Holds the layer that shows the frames and, until the first frame of a
    /// fresh one is shown, the layer before it.
    let stage = CALayer()
    private var outgoing: FrameOutlet?
    private let makeLayer: () -> CAMetalLayer
    private(set) var outlet: FrameOutlet
    private(set) var target: MetalTarget?

    /// The app's shader programs, shared by the surfaces that draw now.
    let programs: ShaderPrograms

    /// A Metal layer over `host`. `fault` says why the GPU failed a frame, on
    /// any thread, or nil when it drew it.
    init(_ renderer: MetalRenderer, over host: CALayer, makeLayer: @escaping () -> CAMetalLayer,
         fault: @escaping @Sendable (MTLCommandBuffer) -> String? = MetalSurface.fault) {
        self.renderer = renderer
        self.fault = fault
        programs = ShaderPrograms.acquire(renderer)
        self.makeLayer = makeLayer
        let layer = makeLayer()
        outlet = FrameOutlet(FrameClock.shared.screen(on: layer, device: renderer.device), layer)
        DrawingSurface.withoutActions {
            configure(layer)
            stage.addSublayer(layer)
            host.addSublayer(stage)
        }
    }

    private let fault: @Sendable (MTLCommandBuffer) -> String?

    nonisolated static func fault(_ done: MTLCommandBuffer) -> String? {
        guard done.status == .error else { return nil }
        return done.error.map { $0.localizedDescription } ?? "the GPU failed the frame"
    }

    private func configure(_ layer: CAMetalLayer) {
        layer.device = renderer.device
        layer.pixelFormat = MetalRenderer.colorFormat
        layer.framebufferOnly = false
        layer.isOpaque = false
        layer.colorspace = DrawingSurface.sRGB
    }

    private var laidOut = [0.0, 0.0, 0.0]

    /// Follow the view's size (in points) and backing scale.
    func layout(width: Double, height: Double, scale: Double) {
        if laidOut == [width, height, scale], target != nil || width < 1 || height < 1 { return }
        laidOut = [width, height, scale]
        let (px, py) = pixels
        if target?.width != px || target?.height != py || target?.scale != scale {
            target = width >= 1 && height >= 1 ? MetalTarget(renderer: renderer, width: px, height: py, scale: scale) : nil
        }
        DrawingSurface.withoutActions(size)
    }

    private var pixels: (Int, Int) {
        (max(1, Int((laidOut[0] * laidOut[2]).rounded())), max(1, Int((laidOut[1] * laidOut[2]).rounded())))
    }

    /// A layer that another thread waits on gets its size when that is over.
    private func size() {
        guard !outlet.isAsking else { return }
        let layer = outlet.layer
        layer.frame = CGRect(x: 0, y: 0, width: laidOut[0], height: laidOut[1])
        layer.contentsScale = laidOut[2]
        let (px, py) = pixels
        layer.drawableSize = CGSize(width: Double(px), height: Double(py))
    }

    /// Start with a fresh layer and screen. What the old layer shows stays
    /// until a frame is shown on the new one.
    func renew() {
        let old = outlet, layer = makeLayer()
        outlet = FrameOutlet(FrameClock.shared.screen(on: layer, device: renderer.device), layer)
        DrawingSurface.withoutActions {
            configure(layer)
            if laidOut[2] > 0 { size() }
            stage.addSublayer(layer)
            if old.hasShown {
                outgoing?.discard()
                outgoing = old
            } else {
                old.discard()
            }
        }
        resumeSettled()
    }

    /// The display may have let go of a frame without a report. A healthy
    /// surface nearly always has one on its way, so this only starts to
    /// count: `frame` takes a fresh layer if the same one stays away.
    func displayReturned() {
        if !outlet.isFree, outlet.doubt == nil { outlet.doubt = 0 }
    }

    /// The ticks that a frame in doubt has to arrive, once the GPU has drawn
    /// it. A frame reaches the glass within two or three.
    static let patience = 8

    private func countDoubt() {
        guard let ticks = outlet.doubt, inFlight == 0 else { return }
        outlet.doubt = ticks + 1
        if ticks + 1 >= MetalSurface.patience { renew() }
    }

    /// Forget the trail.
    func clear() { target?.clear() }

    /// Frames committed and not yet finished on the GPU (main thread).
    private(set) var inFlight = 0
    /// The most frames in flight: a frame due while this many are still on
    /// the GPU is skipped, so a slow shader slows the picture, never the
    /// main thread.
    static let maxInFlight = 2
    /// Called on the main thread when the GPU fails a frame that ran a
    /// shader (the system's GPU watchdog stops one that runs too long).
    var onShaderFault: ((String) -> Void)?
    /// Whether a frame has been on its screen. Until then the view keeps
    /// what Core Graphics drew.
    private(set) var hasShown = false
    var onFirstShown: (() -> Void)?
    /// Called on the main thread when what may have kept a frame from being
    /// drawn is over.
    var onFree: (() -> Void)?
    /// Called on the main thread when a frame reached the screen (true) or
    /// never will.
    var onArrived: ((Bool) -> Void)?
    /// Frames on their way to the screen.
    var awaiting: Int { outlet.pending.count }
    private var frameNumber = 0
    /// The last frames' presented time less the refresh they targeted, in
    /// seconds, newest last: how long after its display-link target a frame
    /// reaches the glass.
    private var lags: [Double] = []
    static let lagWindow = 31
    /// The median of `lags`: what a frame's time adds to its target (0
    /// until a frame has been presented), within 0...0.1 s.
    private(set) var presentLag = 0.0

    /// GPU time of the frames since the last report (`ROC_SURFACE_TIMING`).
    private var gpuTimes: [Double] = []
    private var reportedAt: UInt64?

    private var observation: (session: Observe, surface: Int64)?

    var isSettled: Bool { inFlight == 0 && awaiting == 0 }
    private var settling: [CheckedContinuation<Void, Never>] = []

    /// Every frame so far is drawn and on its screen.
    func settled() async {
        while !isSettled {
            await withCheckedContinuation { settling.append($0) }
        }
    }

    private func resumeSettled() {
        guard isSettled else { return }
        let waiting = settling
        settling = []
        for continuation in waiting { continuation.resume() }
    }

    /// Render a frame and show it. False when it was skipped, because the
    /// GPU is behind or the last frame has not arrived. `forNewSize` shows it in
    /// the transaction that gives the view its size, over a last one on its way.
    @discardableResult
    func frame(_ scene: Tessellation, background: [Float], trail: Affine?, fade: Double, shaders: ShaderFrame? = nil,
               label: String = "", timing: Int = 0, aim: Double? = nil, waitsForImage: Bool = false, forNewSize: Bool = false, observed: FrameRecords.Draw? = nil) -> Bool {
        if !forNewSize { countDoubt() }
        guard inFlight < MetalSurface.maxInFlight, forNewSize ? outlet.takesNewSize : outlet.isFree else {
            if outlet.isEmpty { awaitImage() }
            if let observed { _ = record(observed, skipped: true) }
            return false
        }
        guard let target else { return false }
        // Without an image nobody would see the frame. The next tick shows a
        // later one, and without ticks this frame waits for its image.
        let early = waitsForImage ? nextImage(for: target, inTransaction: forNewSize) : nil
        if waitsForImage, early == nil { return false }
        guard let commands = target.render(scene, background: background, trail: trail, fade: fade, shaders: shaders) else { return false }
        let image = early ?? nextImage(for: target, inTransaction: forNewSize)
        if let image { target.copy(into: commands, image.texture) }
        let frame = observed.flatMap { record($0, skipped: false) }
        frameNumber += 1
        let number = frameNumber, outlet = outlet
        var show = { commands.commit() }
        if let image {
            // When the frame reached the glass: how far behind its target
            // frames appear, and AVTiming's record.
            let aimed = aim
            outlet.pending.insert(number)
            show = { [self] in
                image.show(after: commands) { @Sendable [weak self] arrival in
                    frame?.step(.presentedPosted)
                    MainActorFIFO.shared.post { [weak self] in
                        frame?.presented(at: arrival.time)
                        self?.arrived(number, on: outlet, arrival, aimed: aimed, timing: timing)
                    }
                }
            }
        } else {
            if let frame, let observed { observed.session.frames.noDrawable(frame) }
            if timing != 0 { AVTiming.shared.presented(timing, at: 0) }
        }
        let shaded = shaders.map { $0.warp != nil || $0.composite != nil } ?? false
        let timed = timing
        let printing = Settings.current.surfaceTiming
        let size = (target.width, target.height)
        inFlight += 1
        let fault = fault
        commands.addCompletedHandler { @Sendable [weak self] done in
            let failed = fault(done)
            let gpu = FrameRecords.gpuDuration(start: done.gpuStartTime, end: done.gpuEndTime)
            frame?.step(.gpuPosted)
            MainActorFIFO.shared.post { [weak self] in
                frame?.gpu(duration: gpu)
                guard let self else { return }
                self.inFlight -= 1
                if failed != nil {
                    // The frame isn't shown, and a report may not come. The
                    // capture has one only if it does.
                    self.arrived(number, on: outlet, .never, aimed: nil, timing: timed)
                }
                self.resumeSettled()
                if let failed, shaded { self.onShaderFault?(failed) }
                self.onFree?()
                if let gpu {
                    let milliseconds = Double(gpu) / 1_000_000
                    if printing { self.timed(milliseconds, label: label, size: size) }
                    if timed != 0 { AVTiming.shared.gpu(timed, ms: milliseconds) }
                }
            }
        }
        show()
        return true
    }

    private func record(_ draw: FrameRecords.Draw, skipped: Bool) -> ObservedMetalFrame? {
        let session = draw.session
        if observation?.session !== session {
            observation = (session, session.nextID())
        }
        guard let observation else { return nil }
        return session.frames.metal(draw, surface: observation.surface, skipped: skipped)
    }

    /// An image for the next frame. A layer that gave one before and has
    /// none now may have lost them all, so the next goes to a fresh layer.
    private func nextImage(for target: MetalTarget, inTransaction: Bool) -> (any FrameImage)? {
        if let image = outlet.screen.nextImage(width: target.width, height: target.height, inTransaction: inTransaction) {
            outlet.gaveImage = true
            return image
        }
        if outlet.gaveImage { renew() }
        outlet.isEmpty = true
        awaitImage()
        return nil
    }

    private func awaitImage() {
        let outlet = outlet
        guard !outlet.isAsking else { return }
        outlet.isAsking = true
        outlet.screen.awaitImage { [weak self] isFree in
            if isFree {
                outlet.isEmpty = false
                outlet.doubt = nil
            }
            DrawingSurface.withoutActions {
                outlet.stoppedAsking()
                if let self, self.outlet === outlet { self.size() }
            }
            if let self, self.outlet === outlet { self.onFree?() }
        }
    }

    /// A frame reached its screen, or never will. Only the first report of a
    /// frame counts.
    func arrived(_ number: Int, on outlet: FrameOutlet, _ arrival: FrameArrival, aimed: Double?, timing: Int) {
        guard outlet.pending.remove(number) != nil else { return }
        // Frames reach the screen in order, so an earlier one never will.
        if arrival.isShown { outlet.pending = outlet.pending.filter { $0 > number } }
        if outlet.pending.isEmpty || arrival.isShown { outlet.doubt = nil }
        let at = arrival.time
        if timing != 0 { AVTiming.shared.presented(timing, at: at) }
        guard outlet === self.outlet else { return }
        if arrival.isShown {
            outlet.hasShown = true
            if !hasShown {
                hasShown = true
                onFirstShown?()
            }
        }
        if arrival.isShown, let outgoing {
            DrawingSurface.withoutActions(outgoing.discard)
            self.outgoing = nil
        }
        resumeSettled()
        onArrived?(arrival.isShown)
        guard at > 0, let aimed else { return }
        lags.append(min(max(at - aimed, 0), 0.1))
        if lags.count > MetalSurface.lagWindow { lags.removeFirst() }
        presentLag = AVTiming.percentile(lags, 50) ?? 0
    }

    /// Note one frame's GPU time, and print the mean and the most every
    /// two seconds.
    private func timed(_ ms: Double, label: String, size: (Int, Int)) {
        gpuTimes.append(ms)
        let now = HostClock.now()
        guard let since = reportedAt else { reportedAt = now; return }
        guard HostClock.seconds(HostClock.elapsed(from: since, to: now)) >= SurfaceDiagnostics.every, !gpuTimes.isEmpty else { return }
        var sum = 0.0, most = 0.0
        for t in gpuTimes {
            sum += t
            most = max(most, t)
        }
        fputs("surface \"\(label)\" \(size.0)x\(size.1) px: gpu \(SpecSteps.decimal(sum / Double(gpuTimes.count), 2)) ms mean, \(SpecSteps.decimal(most, 2)) ms most, \(gpuTimes.count) frames\n", __stderrp)
        gpuTimes = []
        reportedAt = now
    }

    /// Off the view: the layer, the textures and (with the last surface) the app's shader programs go.
    func remove(mayWait: Bool) {
        if let observation {
            observation.session.frames.retire(observation.surface, mayWait: mayWait)
            self.observation = nil
        }
        target = nil
        DrawingSurface.withoutActions { stage.removeFromSuperlayer() }
    }
}

// MARK: - Measuring (a spec's `bench-surfaces` step)

extension DrawingSurface {
    /// One trail frame (the previous frame turned, zoomed and faded, a
    /// 512-point stroke and 24 bars) drawn `frames` times offscreen at three
    /// sizes, with Core Graphics (as `composite` draws, at full size) and,
    /// with a device, Metal; reports the time a frame of each, waiting for
    /// the GPU to finish.
    package static func bench(frames: Int, report: (String) -> Void) {
        var wave: [PathStep] = []
        for i in 0..<512 {
            let x = Double(i) / 511 * 1000, y = 250 + sin(Double(i) * 0.05) * 120
            wave.append(i == 0 ? .move(x, y) : .line(x, y))
        }
        var bars: [PathStep] = []
        for b in 0..<24 {
            let x = Double(b) * 1000 / 24 + 2, w = 1000 / 24 - 4.0, h = 500 * (0.2 + 0.03 * Double(b))
            bars += [.move(x, 500), .line(x + w, 500), .line(x + w, 500 - h), .line(x, 500 - h), .close]
        }
        let steps: [DrawStep] = [
            .figure(fill: false, evenOdd: false, color: .systemGreen, word: "green", width: 4, pen: .standard, path: wave, cache: nil),
            .figure(fill: true, evenOdd: false, color: NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.6), word: "orange", width: 0, pen: .standard, path: bars, cache: nil),
        ]
        for size in [[800, 500], [1600, 1000], [2880, 1800]] {
            let px = size[0], py = size[1]
            let scale = 2.0, w = Double(px) / scale, h = Double(py) / scale
            let base = Affine(a: w / 1000, d: h / 500)
            let z = 1.01, turn = 0.005
            let move = Affine(tx: w / 2, ty: h / 2).concat(Affine(a: z * cos(turn), b: z * sin(turn), c: -z * sin(turn), d: z * cos(turn))).concat(Affine(tx: -w / 2, ty: -h / 2))
            let contexts = (0..<2).compactMap { _ in
                DrawingSurface.makeBitmapContext(width: px, height: py, scale: scale)
            }
            var previous: CGImage?
            var began = HostClock.now()
            for f in 0..<frames {
                let c = contexts[f % 2]
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
                c.saveGState()
                c.clear(CGRect(x: 0, y: 0, width: w, height: h))
                c.setFillColor(NSColor.black.cgColor)
                c.fill(CGRect(x: 0, y: 0, width: w, height: h))
                if let previous {
                    c.saveGState()
                    c.concatenate(CGAffineTransform(a: move.a, b: move.b, c: move.c, d: move.d, tx: move.tx, ty: move.ty))
                    c.interpolationQuality = .low
                    DrawingSurface.drawImage(previous, width: w, height: h, fraction: 0.95)
                    c.restoreGState()
                }
                c.concatenate(CGAffineTransform(a: base.a, b: 0, c: 0, d: base.d, tx: 0, ty: 0))
                DrawingSurface.render(steps, in: c)
                c.restoreGState()
                NSGraphicsContext.restoreGraphicsState()
                previous = c.makeImage()
            }
            let cg = Double(HostClock.elapsed(from: began, to: HostClock.now())) / 1_000_000 / Double(frames)
            var line = "bench \(px)x\(py) px: core graphics \(SpecSteps.decimal(cg, 2)) ms"
            if let renderer = MetalSetup.shared.renderer {
                let target = MetalTarget(renderer: renderer, width: px, height: py, scale: scale)
                began = HostClock.now()
                var last: MTLCommandBuffer?
                for _ in 0..<frames {
                    let scene = Tessellation(steps, base: base)
                    last = target.render(scene, background: [0, 0, 0, 1], trail: move, fade: 0.95)
                    last?.commit()
                }
                last?.waitUntilCompleted()
                let metal = Double(HostClock.elapsed(from: began, to: HostClock.now())) / 1_000_000 / Double(frames)
                line += ", metal \(SpecSteps.decimal(metal, 2)) ms (\(renderer.device.name))"
            }
            report("\(line) a frame")
        }
    }
}
