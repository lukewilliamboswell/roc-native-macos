// The picture of a surface that draws on demand (docs/architecture-media.adoc,
// "A view that moves").

import AppKit
import HostCore
import HostObserve
import QuartzCore
import Synchronization

/// Everything that a picture is drawn from. Its values never change, so any
/// thread can draw it while the surface goes on.
struct SceneDrawing: Sendable {
    let steps: [DrawStep]
    /// The colours that `steps` name, in the surface's appearance.
    let colours: [String: NSColor]
    let mapping: Mapping
    /// The surface's size in points, and the pixels that a point covers.
    let width: Double
    let height: Double
    let scale: Double

    /// The most pixels on a side that one picture can show in a layer.
    static let maxSide = 16_384.0

    /// The picture without its background, or nil once `goes` says no.
    func make(while goes: () -> Bool = { true }) -> CGImage? {
        guard width >= 1, height >= 1, !steps.isEmpty, mapping.isFinite else { return nil }
        let (wide, high) = (Int((width * scale).rounded(.up)), Int((height * scale).rounded(.up)))
        guard let c = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                space: DrawingSurface.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { fatal("could not make a \(wide)x\(high) picture for a drawing surface") }
        // Points, from the top-left corner, y down.
        c.translateBy(x: 0, y: Double(high))
        c.scaleBy(x: scale, y: -scale)
        c.translateBy(x: mapping.dx, y: mapping.dy)
        c.scaleBy(x: mapping.scale, y: mapping.scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        return DrawingSurface.render(steps, colours, in: c, while: goes) ? c.makeImage() : nil
    }
}

/// One picture being drawn away from the main thread.
final class PictureJob: Sendable {
    private let stopped = Atomic(false)
    func stop() { stopped.store(true, ordering: .relaxed) }
    var goes: Bool { !stopped.load(ordering: .relaxed) }
}

/// The jobs whose pictures a surface still wants. A spec's next step waits for them.
@MainActor
final class PictureJobs {
    static let shared = PictureJobs()
    nonisolated static let queue = DispatchQueue(label: "roc-native-macos.surface-pictures", qos: .userInitiated, attributes: .concurrent)

    private var wanted: Set<ObjectIdentifier> = []
    private var settling: [CheckedContinuation<Void, Never>] = []

    var isSettled: Bool { wanted.isEmpty }

    func begin(_ job: PictureJob) { wanted.insert(ObjectIdentifier(job)) }

    func end(_ job: PictureJob) {
        guard wanted.remove(ObjectIdentifier(job)) != nil, isSettled else { return }
        let waiting = settling
        settling = []
        for continuation in waiting { continuation.resume() }
    }

    func settled() async {
        guard !isSettled else { return }
        await withCheckedContinuation { settling.append($0) }
    }
}

/// Shows a surface's scene as one picture. When only the view of the scene
/// changes, the picture moves at once, and one drawn for the new view replaces
/// it as soon as it is ready.
@MainActor
final class SurfacePicture {
    typealias Make = @Sendable (SceneDrawing, PictureJob) -> CGImage?

    let layer = CALayer()
    private let make: Make
    /// The view that the picture on the layer was drawn for.
    private var drawn: SceneDrawing?
    /// The newest view of the same scene, until its own picture is there.
    private var wanted: SceneDrawing?
    private var job: PictureJob?

    init(make: @escaping Make = { drawing, job in drawing.make { job.goes } }) {
        self.make = make
    }

    deinit { job?.stop() }

    /// How many pictures are held: the one shown and the one being drawn.
    var held: Int {
        var shows = false
        if case .some = layer.contents { shows = true }
        return (shows ? 1 : 0) + (job == nil ? 0 : 1)
    }

    var isEmpty: Bool { drawn == nil }

    /// Draw this now. The scene, the size or the look is new, so no older
    /// picture will do.
    func draw(_ drawing: SceneDrawing) {
        stop()
        put(drawing.make(), of: drawing)
        place(for: drawing.mapping)
    }

    /// Show the same scene in another view.
    func move(to drawing: SceneDrawing) {
        guard let drawn, drawing.mapping != (wanted ?? drawn).mapping else { return }
        wanted = drawing
        place(for: drawing.mapping)
        if job == nil { begin() }
    }

    func clear() {
        stop()
        drawn = nil
        layer.contents = nil
    }

    private func stop() {
        wanted = nil
        guard let job else { return }
        job.stop()
        self.job = nil
        PictureJobs.shared.end(job)
    }

    /// Draw the newest view, unless the picture shown is of that view.
    private func begin() {
        guard let drawing = wanted, drawing.mapping != drawn?.mapping else {
            wanted = nil
            return
        }
        let job = PictureJob(), make = make, recording = Observe.current
        self.job = job
        PictureJobs.shared.begin(job)
        PictureJobs.queue.async {
            let start = recording?.now()
            let image = job.goes ? make(drawing, job) : nil
            if let start, case .some = image { recording?.record(.pictureDraw, from: start, arg: Int64(drawing.steps.count)) }
            // Also for a surface that has gone, so that nothing waits for it.
            MainActorHop.post { [weak self] in
                self?.ended(job, drawing, image)
                PictureJobs.shared.end(job)
            }
        }
    }

    private func ended(_ job: PictureJob, _ drawing: SceneDrawing, _ image: CGImage?) {
        guard self.job === job, let wanted else { return }
        self.job = nil
        put(image, of: drawing)
        place(for: wanted.mapping)
        begin()
    }

    private func put(_ image: CGImage?, of drawing: SceneDrawing) {
        drawn = drawing
        DrawingSurface.withoutActions {
            layer.contents = image
            layer.contentsScale = drawing.scale
        }
    }

    /// A picture enlarged or shrunk more than this shows nothing of use.
    private static let zooms = 1.0 / 64 ... 64

    /// Where the picture belongs in a view with this mapping.
    private func place(for mapping: Mapping) {
        guard let drawn else { return }
        let from = drawn.mapping, zoom = mapping.scale / from.scale
        let x = mapping.dx - from.dx * zoom, y = mapping.dy - from.dy * zoom
        // The bitmap can reach past the surface by a part of a pixel.
        let wide = (drawn.width * drawn.scale).rounded(.up) / drawn.scale * zoom, high = (drawn.height * drawn.scale).rounded(.up) / drawn.scale * zoom
        let shows = from.isFinite && mapping.isFinite && Self.zooms.contains(zoom)
            && x < drawn.width && y < drawn.height && x + wide > 0 && y + high > 0
        DrawingSurface.withoutActions {
            layer.isHidden = !shows
            if shows { layer.frame = CGRect(x: x, y: y, width: wide, height: high) }
        }
    }
}
