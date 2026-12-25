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
    /// How far the picture reaches past the surface on each side, in points.
    var margin = CGSize.zero

    /// The most pixels on a side that one picture can show in a layer.
    static let maxSide = 16_384.0

    /// This drawing with a margin of an eighth of the surface, in whole pixels, so the
    /// view can move that far before another picture is there.
    func withMargin() -> SceneDrawing {
        func margin(_ side: Double) -> Double {
            max(0, min(side * scale / 8, (Self.maxSide - side * scale) / 2 - 1)).rounded(.down) / scale
        }
        var wider = self
        wider.margin = CGSize(width: margin(width), height: margin(height))
        return wider
    }

    /// The pixels of the picture.
    private var pixels: (wide: Double, high: Double) {
        ((width * scale).rounded(.up) + 2 * margin.width * scale, (height * scale).rounded(.up) + 2 * margin.height * scale)
    }

    /// A picture enlarged or shrunk more than this shows nothing of use.
    private static let zooms = 1.0 / 64 ... 64

    /// Where this picture belongs in another view of its scene, in the surface's points.
    /// Nil when it is of no use there.
    func place(in view: Mapping) -> CGRect? {
        let zoom = view.scale / mapping.scale
        guard mapping.isFinite, view.isFinite, Self.zooms.contains(zoom) else { return nil }
        // The bitmap can reach past the surface by a part of a pixel.
        return CGRect(x: view.dx - (mapping.dx + margin.width) * zoom, y: view.dy - (mapping.dy + margin.height) * zoom,
                      width: pixels.wide / scale * zoom, height: pixels.high / scale * zoom)
    }

    /// Whether this picture has all that another view of its scene shows.
    func covers(_ view: Mapping) -> Bool {
        // Nothing is missing where there is nothing to see.
        guard !steps.isEmpty, view.isFinite, width >= 1, height >= 1 else { return true }
        guard let place = place(in: view) else { return false }
        // A thousandth of a point is lost to rounding, and nobody sees it.
        let least = 0.001
        return place.minX <= least && place.minY <= least && place.maxX >= width - least && place.maxY >= height - least
    }

    /// The picture without its background, or nil once `goes` says no.
    func make(while goes: () -> Bool = { true }) -> CGImage? {
        guard width >= 1, height >= 1, !steps.isEmpty, mapping.isFinite else { return nil }
        let (wide, high) = (Int(pixels.wide.rounded()), Int(pixels.high.rounded()))
        guard let c = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                space: DrawingSurface.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { fatal("could not make a \(wide)x\(high) picture for a drawing surface") }
        // Points, from the top-left corner, y down.
        c.translateBy(x: 0, y: Double(high))
        c.scaleBy(x: scale, y: -scale)
        c.translateBy(x: mapping.dx + margin.width, y: mapping.dy + margin.height)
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
    var count: Int { wanted.count }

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
/// changes, the picture moves at once if it has all of the new view. Else it
/// stays until one drawn for a newer view is there. Its `PictureStack` says when.
@MainActor
final class SurfacePicture {
    typealias Make = @Sendable (SceneDrawing, PictureJob) -> CGImage?
    typealias Drawn = (drawing: SceneDrawing, image: CGImage?)

    let layer = CALayer()
    private let make: Make
    /// What the picture on the layer was drawn from. Nil once its scene is not the newest.
    private var shown: SceneDrawing?
    /// A picture that is ready, until its stack shows it.
    private var ready: Drawn?
    /// The newest view, and the one that the last round of the stack draws.
    private var wanted: SceneDrawing?
    private var target: Mapping?
    private var job: PictureJob?
    fileprivate var stack: PictureStack?

    init(make: @escaping Make = { drawing, job in drawing.make { job.goes } }) {
        self.make = make
    }

    deinit { job?.stop() }

    /// How many pictures are held: the one shown, one that waits for others and the one being drawn.
    var held: Int {
        var shows = false
        if case .some = layer.contents { shows = true }
        return (shows ? 1 : 0) + (ready == nil ? 0 : 1) + (job == nil ? 0 : 1)
    }

    var isEmpty: Bool { shown == nil && ready == nil }

    /// Draw this now. The scene, the size or the look is new, so no older
    /// picture will do.
    func draw(_ drawing: SceneDrawing) {
        stop()
        shown = nil
        ready = (drawing, drawing.make())
        wanted = drawing
    }

    /// Show the same scene in another view.
    func move(to drawing: SceneDrawing) { wanted = drawing }

    func clear() {
        stop()
        (shown, ready, wanted, target) = (nil, nil, nil, nil)
        layer.contents = nil
        let left = stack
        stack = nil
        left?.remove(self)
    }

    private func stop() {
        guard let job else { return }
        job.stop()
        self.job = nil
        PictureJobs.shared.end(job)
        stack?.waits -= 1
    }

    // MARK: For the stack

    private var newest: SceneDrawing? { ready?.drawing ?? shown }

    /// Whether the newest picture has all of the newest view.
    fileprivate var coversWanted: Bool {
        guard let newest, let wanted else { return true }
        return newest.covers(wanted.mapping)
    }

    /// Whether the picture on the layer has all of the newest view, as when the view came back.
    fileprivate var stillCoversWanted: Bool {
        guard let shown, let wanted else { return false }
        return shown.covers(wanted.mapping)
    }

    fileprivate func dropReady() { ready = nil }

    fileprivate func showWanted() {
        if let wanted { show(in: wanted.mapping) }
    }

    /// Show the view of the last round. A scene drawn since then may only have its own view.
    fileprivate func showTarget() {
        if let target, let newest, newest.covers(target) {
            show(in: target)
        } else if let ready {
            show(in: ready.drawing.mapping)
        }
    }

    /// Draw the newest view, unless the newest picture is of it. True if there is one to wait for.
    fileprivate func begin() -> Bool {
        target = wanted?.mapping
        guard let wanted, wanted.mapping != newest?.mapping else { return false }
        let drawing = wanted.withMargin()
        let job = PictureJob(), make = make, recording = Observe.current
        self.job = job
        PictureJobs.shared.begin(job)
        PictureJobs.queue.async {
            let start = recording?.now()
            let image = job.goes ? make(drawing, job) : nil
            if let start, case .some = image { recording?.record(.pictureDraw, from: start, arg: Int64(drawing.steps.count)) }
            // Also for a surface that has gone, so that nothing waits for it.
            MainActorHop.post { [weak self] in
                self?.ended(job, (drawing, image))
                PictureJobs.shared.end(job)
            }
        }
        return true
    }

    fileprivate func leaveStack() { (stack, target) = (nil, nil) }

    private func ended(_ job: PictureJob, _ drawn: Drawn) {
        guard self.job === job else { return }
        self.job = nil
        ready = drawn
        stack?.waits -= 1
        stack?.advance()
    }

    private func show(in view: Mapping) {
        DrawingSurface.withoutActions {
            if let ready {
                shown = ready.drawing
                layer.contents = ready.image
                layer.contentsScale = ready.drawing.scale
            }
            ready = nil
            let frame = shown?.place(in: view)
            layer.isHidden = frame == nil
            if let frame { layer.frame = frame }
        }
    }
}

/// The pictures of surfaces that overlap and changed in one turn. They move in one
/// frame: when each has all of its newest view, or when a round of drawing has ended.
/// So nothing uncovers a part without a picture, and no surface is ahead of another.
@MainActor
final class PictureStack {
    private var members: [SurfacePicture] = []
    /// How many pictures of this round are still drawn. A round starts when the one
    /// before has ended, and always shows its result, so a long drag goes on.
    fileprivate var waits = 0

    /// These pictures have changed in one turn.
    static func changed(_ pictures: [SurfacePicture]) {
        let stack = pictures.lazy.compactMap(\.stack).first ?? PictureStack()
        for picture in pictures where picture.stack !== stack {
            if let other = picture.stack {
                for member in other.members { member.stack = stack }
                stack.members += other.members
                stack.waits += other.waits
                other.members = []
            } else {
                picture.stack = stack
                stack.members.append(picture)
            }
        }
        if stack.members.allSatisfy(\.coversWanted) { stack.members.forEach { $0.showWanted() } }
        // A new scene may also have stopped the last drawing of a round.
        if stack.waits == 0 { stack.start() }
    }

    fileprivate func remove(_ picture: SurfacePicture) {
        members.removeAll { $0 === picture }
        advance()
    }

    /// The round has ended, unless a picture is still drawn: show what it has and start another.
    fileprivate func advance() {
        guard waits == 0 else { return }
        let moveOn = members.allSatisfy(\.coversWanted), stay = !moveOn && members.allSatisfy(\.stillCoversWanted)
        if stay { members.forEach { $0.dropReady() } }
        if moveOn || stay {
            members.forEach { $0.showWanted() }
        } else {
            members.forEach { $0.showTarget() }
        }
        start()
    }

    /// Draw the newest views. With nothing left to draw, the pictures go their own ways.
    private func start() {
        for member in members where member.begin() { waits += 1 }
        guard waits == 0 else { return }
        members.forEach { $0.leaveStack() }
        members = []
    }
}

/// The surfaces that have changed since the last display.
@MainActor
struct ChangedSurfaces {
    private struct Entry { weak var surface: DrawingSurface? }
    private var entries: [ObjectIdentifier: Entry] = [:]

    mutating func insert(_ surface: DrawingSurface) { entries[ObjectIdentifier(surface)] = Entry(surface: surface) }
    mutating func remove(_ surface: DrawingSurface) { entries[ObjectIdentifier(surface)] = nil }

    /// Take the surfaces of one window.
    mutating func take(in window: NSWindow?) -> [DrawingSurface] {
        let taken = entries.values.compactMap(\.surface).filter { $0.window === window }
        entries = entries.filter { $0.value.surface.map { $0.window !== window } ?? false }
        return taken
    }

    /// The surfaces in groups that overlap each other in their window.
    static func overlapping(_ surfaces: [DrawingSurface]) -> [[DrawingSurface]] {
        let placed = surfaces.map { (surface: $0, frame: $0.convert($0.bounds, to: nil)) }.sorted { $0.frame.minY < $1.frame.minY }
        var leader = Array(placed.indices)
        func lead(_ i: Int) -> Int {
            var i = i
            while leader[i] != i {
                leader[i] = leader[leader[i]]
                i = leader[i]
            }
            return i
        }
        var open: [Int] = []
        for (i, one) in placed.enumerated() {
            open.removeAll { placed[$0].frame.maxY <= one.frame.minY }
            for other in open where placed[other].frame.intersection(one.frame).width > 0 { leader[lead(other)] = lead(i) }
            open.append(i)
        }
        return Dictionary(grouping: placed.indices, by: lead).values.map { $0.map { placed[$0].surface } }
    }
}
