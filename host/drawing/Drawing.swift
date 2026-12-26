// Drawing surfaces (`ui-surface`).
//
// A surface is one view that draws an ordered scene (`Ui.Mark`s, one per
// line of its `scene` attribute) with Core Graphics. A new scene redraws
// this view alone: no view per shape, and no layout pass (`scene` is a
// paint-only attribute). Each frame the surface draws is a logical frame:
// it resolves the scene, reading every native source it names
// (SurfaceSource.swift) at the frame's time, and keeps the result, so an
// ordinary AppKit repaint shows that same frame again. A surface that draws on
// demand shows it as one picture, which a new view of the scene only moves
// (SurfacePicture.swift).
//
// A new frame is drawn when the scene, the look or the size changes (at the
// next repaint), and, for a display-paced surface, at each refresh of its
// display (`FrameClock`), while it is in a window and not hidden. The display
// link calls on the main thread, between engine turns, and never calls the
// engine. A refresh the main thread was too busy for is skipped, not queued:
// the next frame covers the time since the last one.
//
// On a Mac with a Metal device, a surface that is display-paced or has shaders
// draws with Metal instead (SurfaceMetal.swift), in the same order. With Core Graphics, a
// surface with a trail keeps two bitmaps: each frame clears one to the
// background, draws the previous frame (the other) into it moved and faded
// by the time since that frame, then the scene over it, and shows it as the
// layer's contents. They are at most `historyPixels` pixels each, at the
// backing scale or below it for a large surface, and are let go when the
// surface leaves its window (docs/architecture-media.adoc, "Drawing surfaces").

import AppKit
import HostCore
import HostObserve
import QuartzCore

// MARK: - The scene

/// A number of a scene: `offset`, plus `scale` times a source's scalar, or,
/// with an `index`, times that value of the source's series.
struct SceneNumber {
    let offset: Double
    let source: String?
    let scale: Double
    var index: Int? = nil
}

/// A step of a path, in scene units.
enum PathStep: Sendable {
    case move(Double, Double)
    case line(Double, Double)
    case quad(Double, Double, Double, Double)
    case curve(Double, Double, Double, Double, Double, Double)
    case close
}

enum SceneShape {
    /// A fixed path.
    case path([PathStep])
    /// A source's series as a polyline across x y w h (`values`: x y w h low high).
    case wave(String, [Double])
    /// Around a centre (`values`: x y radius depth low high).
    case ring(String, [Double])
    /// One series against another, as a polyline in x y w h (`values`: x y w h low high).
    case lissajous(String, String, [Double])
    /// As bars (`values`: x y w h low high gap).
    case bars(String, [Double])
}

enum SceneMark {
    case fill(SceneShape, NSColor, String)
    case stroke(SceneShape, NSColor, String, SceneNumber)
    case text(SceneText)
    case save
    case restore
    case translate(SceneNumber, SceneNumber)
    case rotate(SceneNumber)
    case scale(SceneNumber, SceneNumber)
    case matrix(Double, Double, Double, Double, Double, Double)
    case opacity(SceneNumber)
}

/// The grammar of the `scene` attribute, and its bounds.
enum Scene {
    /// The most points a frame may draw, a source's series included.
    static let maxPoints = 65_536
    /// The largest coordinate, in scene units, either side of zero.
    static let maxCoordinate = 1_000_000.0

    @MainActor static func parse(_ text: String) -> [SceneMark] {
        var marks: [SceneMark] = []
        var points = 0
        var depth = 0
        for (i, line) in text.split(separator: "\n").enumerated() {
            let isText = line.hasPrefix("text ")
            let (words, text) = isText ? parts(ofText: String(line)) : (String(line), "")
            var w = Words(line: words, number: i + 1)
            let verb = w.word("a mark")
            switch verb {
            case "fill":
                let word = w.word("a colour")
                marks.append(.fill(w.shape(&points), ColorWords.color(word), word))
            case "stroke":
                let word = w.word("a colour")
                // A constant width is not negative; a bound one below 0
                // draws as 0.
                let width = w.sceneNumber()
                if width.source == nil, width.offset < 0 { w.fail("a line width is not negative") }
                marks.append(.stroke(w.shape(&points), ColorWords.color(word), word, width))
            case "text":
                let x = w.number("x"), y = w.number("y"), size = w.number("a size")
                if size <= 0 { w.fail("a text's size is more than 0") }
                let room = w.word("a width")
                let least = room == "any" ? nil : Double(room)
                if room != "any", least.map({ $0.isFinite && $0 >= 0 }) != true { w.fail("\(room) is not any or a width that is not negative") }
                let weight = w.word("a weight"), design = w.word("a design")
                let place = w.word("an anchor")
                guard let (across, down) = anchor(place) else { w.fail("\(place) is not an anchor") }
                let word = w.word("a colour")
                let mark = SceneText(text: text, x: x, y: y, room: least, size: size, weight: weight, design: design, anchor: place, across: across, down: down, color: ColorWords.color(word), word: word)
                points += mark.points
                marks.append(.text(mark))
            case "save":
                depth += 1
                marks.append(.save)
            case "restore":
                if depth == 0 { w.fail("restore has no save before it") }
                depth -= 1
                marks.append(.restore)
            case "translate": marks.append(.translate(w.sceneNumber(), w.sceneNumber()))
            case "rotate": marks.append(.rotate(w.sceneNumber()))
            case "scale": marks.append(.scale(w.sceneNumber(), w.sceneNumber()))
            case "matrix":
                let v = (0..<6).map { _ in w.number("a matrix entry") }
                marks.append(.matrix(v[0], v[1], v[2], v[3], v[4], v[5]))
            case "opacity": marks.append(.opacity(w.sceneNumber()))
            default: w.fail("\(verb) is not a mark")
            }
            w.end()
            if points > maxPoints { w.fail("the scene has more than \(maxPoints) points") }
        }
        return marks
    }

    /// The words of one line of a scene.
    struct Words {
        let line: String
        let number: Int
        private let words: [String]
        private var at = 0

        init(line: String, number: Int) {
            self.line = line
            self.number = number
            words = line.split(separator: " ").map(String.init)
        }

        func fail(_ why: String) -> Never {
            fatal("surface scene line \(number) (\(words.first ?? "empty")): \(why) (docs/architecture-media.adoc, \"Drawing surfaces\")")
        }

        mutating func word(_ what: String) -> String {
            guard at < words.count else { fail("it ends where \(what) belongs") }
            defer { at += 1 }
            return words[at]
        }

        mutating func number(_ what: String) -> Double {
            let text = word(what)
            guard let v = Double(text), v.isFinite, abs(v) <= Scene.maxCoordinate else { fail("\(text) is not \(what), a finite number within ±\(Int(Scene.maxCoordinate))") }
            return v
        }

        mutating func count() -> Int {
            let text = word("a count")
            guard let n = Int(text), n >= 0, n <= Scene.maxPoints else { fail("\(text) is not a count up to \(Scene.maxPoints)") }
            return n
        }

        mutating func source() -> String {
            let name = word("a source name")
            if !SurfaceSources.valid(name) { fail("\(name) is not a source name") }
            return name
        }

        /// A constant, `@source:scale:offset`, or `@source[index]:scale:offset`.
        mutating func sceneNumber() -> SceneNumber {
            let text = word("a number")
            guard text.hasPrefix("@") else {
                at -= 1
                return SceneNumber(offset: number("a number"), source: nil, scale: 0)
            }
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let name = parts.first?.split(separator: "@").map(String.init) ?? []
            // `source[index]`: one value of a series.
            let element = name.first?.split(separator: "[", omittingEmptySubsequences: false).map(String.init) ?? []
            guard parts.count == 3, name.count == 1, element.count == 1 || element.count == 2, SurfaceSources.valid(element[0]),
                  let scale = Double(parts[1]), let offset = Double(parts[2]), scale.isFinite, offset.isFinite
            else { fail("\(text) is not @source:scale:offset or @source[index]:scale:offset") }
            guard element.count == 2 else { return SceneNumber(offset: offset, source: element[0], scale: scale) }
            let digits = element[1].split(separator: "]", omittingEmptySubsequences: false).map(String.init)
            guard digits.count == 2, digits[1].isEmpty, let index = Int(digits[0]), index >= 0, index < SurfaceSample.maxSeries
            else { fail("\(text) does not index its source from 0 below \(SurfaceSample.maxSeries)") }
            return SceneNumber(offset: offset, source: element[0], scale: scale, index: index)
        }

        mutating func shape(_ points: inout Int) -> SceneShape {
            let kind = word("a shape")
            switch kind {
            case "rect", "oval":
                let x = number("x"), y = number("y"), width = number("a width"), height = number("a height")
                if width < 0 || height < 0 { fail("a \(kind)'s size is not negative") }
                points += kind == "rect" ? 4 : 13
                if kind == "rect" { return .path([.move(x, y), .line(x + width, y), .line(x + width, y + height), .line(x, y + height), .close]) }
                return .path(Scene.oval(x, y, width, height))
            case "line", "polygon":
                let n = count()
                var steps: [PathStep] = []
                steps.reserveCapacity(n + 1)
                for i in 0..<n {
                    let x = number("x"), y = number("y")
                    steps.append(i == 0 ? .move(x, y) : .line(x, y))
                }
                if kind == "polygon", n > 0 { steps.append(.close) }
                points += n
                return .path(steps)
            case "path":
                let n = count()
                var steps: [PathStep] = []
                for _ in 0..<n {
                    let op = word("a path step")
                    switch op {
                    case "M": steps.append(.move(number("x"), number("y"))); points += 1
                    case "L": steps.append(.line(number("x"), number("y"))); points += 1
                    case "Q": steps.append(.quad(number("x"), number("y"), number("x"), number("y"))); points += 2
                    case "C": steps.append(.curve(number("x"), number("y"), number("x"), number("y"), number("x"), number("y"))); points += 3
                    case "Z": steps.append(.close)
                    default: fail("\(op) is not a path step (M, L, Q, C or Z)")
                    }
                }
                if case .move = steps.first {} else if !steps.isEmpty { fail("a path starts with M") }
                return .path(steps)
            case "lissajous":
                let across = source(), down = source()
                var v = (0..<4).map { _ in number("x, y, width or height") }
                v.append(number("low"))
                v.append(number("high"))
                if v[2] < 0 || v[3] < 0 { fail("a lissajous's size is not negative") }
                if v[4] == v[5] { fail("low and high are different numbers") }
                return .lissajous(across, down, v)
            case "wave", "bars":
                let name = source()
                var v = (0..<4).map { _ in number("x, y, width or height") }
                v.append(number("low"))
                v.append(number("high"))
                if kind == "bars" { v.append(number("a gap")) }
                if v[2] < 0 || v[3] < 0 { fail("a \(kind)'s size is not negative") }
                if v[4] == v[5] { fail("low and high are different numbers") }
                return kind == "wave" ? .wave(name, v) : .bars(name, v)
            case "ring":
                let name = source()
                let v = ["x", "y", "a radius", "a depth", "low", "high"].map { number($0) }
                if v[4] == v[5] { fail("low and high are different numbers") }
                return .ring(name, v)
            default:
                fail("\(kind) is not a shape")
            }
        }

        func end() {
            if at < words.count { fail("\(words[at]) is left over") }
        }
    }

    /// An ellipse in a rectangle as four cubic curves (the usual 0.5523
    /// control distance), from its top.
    static func oval(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> [PathStep] {
        let k = 0.5522847498, rx = width / 2, ry = height / 2, cx = x + rx, cy = y + ry
        return [
            .move(cx, y),
            .curve(cx + k * rx, y, x + width, cy - k * ry, x + width, cy),
            .curve(x + width, cy + k * ry, cx + k * rx, y + height, cx, y + height),
            .curve(cx - k * rx, y + height, x, cy + k * ry, x, cy),
            .curve(x, cy - k * ry, cx - k * rx, y, cx, y),
            .close,
        ]
    }
}

// MARK: - A frame

/// One drawing step of a resolved frame: every number read, every source
/// sampled.
enum DrawStep: Sendable {
    case figure(fill: Bool, color: NSColor, word: String, width: Double, path: [PathStep])
    case text(SceneText)
    case save
    case restore
    case transform(Double, Double, Double, Double, Double, Double)
    case opacity(Double)
}

/// A surface's scene units in view points: `x' = x * scale + dx`.
struct Mapping: Equatable, Sendable {
    let scale: Double
    let dx: Double
    let dy: Double

    var isFinite: Bool { scale.isFinite && scale > 0 && dx.isFinite && dy.isFinite }
}

extension DrawingSurface {
    /// The scene at `time`: each source it names asked once per mark.
    static func resolve(_ marks: [SceneMark], at time: Double) -> [DrawStep] {
        var steps: [DrawStep] = []
        steps.reserveCapacity(marks.count)
        var points = 0
        func series(_ name: String) -> [Float] {
            guard let sample = SurfaceSources.shared.source(name)?.latest(at: time) else { return [] }
            guard case let .series(values) = sample else { fatal("surface source \(name) gave a number where the scene needs a series") }
            if values.count > SurfaceSample.maxSeries { fatal("surface source \(name) gave \(values.count) values, more than the \(SurfaceSample.maxSeries) a series may hold") }
            return values
        }
        func value(_ n: SceneNumber) -> Double {
            guard let name = n.source else { return n.offset }
            if let index = n.index {
                // One value of the series; past its end, it reads 0.
                let values = series(name)
                return index < values.count ? n.offset + n.scale * Double(values[index]) : n.offset
            }
            guard let sample = SurfaceSources.shared.source(name)?.latest(at: time) else { return n.offset }
            guard case let .scalar(v) = sample else { fatal("surface source \(name) gave a series where the scene needs a number") }
            return n.offset + n.scale * Double(v)
        }
        func path(_ shape: SceneShape) -> [PathStep] {
            switch shape {
            case let .path(fixed):
                return fixed
            case let .wave(name, v):
                let values = series(name)
                let n = values.count
                var out: [PathStep] = []
                out.reserveCapacity(n)
                for (i, value) in values.enumerated() {
                    let t = (Double(value) - v[4]) / (v[5] - v[4])
                    let x = v[0] + (n == 1 ? 0 : v[2] * Double(i) / Double(n - 1))
                    let y = v[1] + v[3] * (1 - t)
                    out.append(i == 0 ? .move(x, y) : .line(x, y))
                }
                if n == 1, case let .move(x, y) = out[0] { out.append(.line(x, y)) }
                return out
            case let .lissajous(across, down, v):
                let xs = series(across), ys = series(down)
                let n = min(xs.count, ys.count)
                var out: [PathStep] = []
                out.reserveCapacity(n)
                for i in 0..<n {
                    let tx = (Double(xs[i]) - v[4]) / (v[5] - v[4]), ty = (Double(ys[i]) - v[4]) / (v[5] - v[4])
                    let x = v[0] + v[2] * tx, y = v[1] + v[3] * (1 - ty)
                    out.append(i == 0 ? .move(x, y) : .line(x, y))
                }
                if n == 1, case let .move(x, y) = out[0] { out.append(.line(x, y)) }
                return out
            case let .ring(name, v):
                let values = series(name)
                let n = values.count
                var out: [PathStep] = []
                out.reserveCapacity(n + 1)
                for (i, value) in values.enumerated() {
                    let t = (Double(value) - v[4]) / (v[5] - v[4])
                    let r = v[2] + v[3] * t
                    let angle = 2 * Double.pi * Double(i) / Double(n)
                    let x = v[0] + r * sin(angle), y = v[1] - r * cos(angle)
                    out.append(i == 0 ? .move(x, y) : .line(x, y))
                }
                if n > 0 { out.append(.close) }
                return out
            case let .bars(name, v):
                let values = series(name)
                let n = values.count
                guard n > 0 else { return [] }
                let pitch = v[2] / Double(n), width = max(0, pitch - v[6]), bottom = v[1] + v[3]
                var out: [PathStep] = []
                out.reserveCapacity(n * 5)
                for (i, value) in values.enumerated() {
                    let t = min(1, max(0, (Double(value) - v[4]) / (v[5] - v[4])))
                    let x = v[0] + pitch * Double(i) + (pitch - width) / 2, top = bottom - v[3] * t
                    out += [.move(x, bottom), .line(x + width, bottom), .line(x + width, top), .line(x, top), .close]
                }
                return out
            }
        }
        for mark in marks {
            switch mark {
            case let .fill(shape, color, word):
                let p = path(shape)
                points += p.count
                if !p.isEmpty { steps.append(.figure(fill: true, color: color, word: word, width: 0, path: p)) }
            case let .stroke(shape, color, word, width):
                let p = path(shape)
                points += p.count
                if !p.isEmpty { steps.append(.figure(fill: false, color: color, word: word, width: max(0, value(width)), path: p)) }
            case let .text(text):
                points += text.points
                steps.append(.text(text))
            case .save: steps.append(.save)
            case .restore: steps.append(.restore)
            case let .translate(x, y): steps.append(.transform(1, 0, 0, 1, value(x), value(y)))
            case let .rotate(angle):
                let a = value(angle)
                steps.append(.transform(cos(a), sin(a), -sin(a), cos(a), 0, 0))
            case let .scale(x, y): steps.append(.transform(value(x), 0, 0, value(y), 0, 0))
            case let .matrix(a, b, c, d, tx, ty): steps.append(.transform(a, b, c, d, tx, ty))
            case let .opacity(amount): steps.append(.opacity(min(1, max(0, value(amount)))))
            }
        }
        if points > Scene.maxPoints { fatal("a surface frame draws \(points) points, more than \(Scene.maxPoints)") }
        return steps
    }

    /// The colours that `steps` name, as they are in the current drawing
    /// appearance, so any thread can draw with them.
    static func colours(of steps: [DrawStep]) -> [String: NSColor] {
        var colours: [String: NSColor] = [:]
        for step in steps {
            let (color, word): (NSColor, String)
            switch step {
            case let .figure(_, itsColor, itsWord, _, _): (color, word) = (itsColor, itsWord)
            case let .text(text): (color, word) = (text.color, text.word)
            case .save, .restore, .transform, .opacity: continue
            }
            if colours[word] == nil { colours[word] = NSColor(cgColor: color.cgColor) ?? color }
        }
        return colours
    }

    /// Draw `steps` into `c`, this thread's current graphics context, whose
    /// transform is the scene's space. Without `colours`, they resolve in the
    /// current drawing appearance. False when `goes` ended it before the last.
    @discardableResult
    nonisolated static func render(_ steps: [DrawStep], _ colours: [String: NSColor] = [:], in c: CGContext, while goes: () -> Bool = { true }) -> Bool {
        var alpha = 1.0
        var saved: [Double] = []
        for step in steps {
            guard goes() else { return false }
            switch step {
            case let .figure(fill, named, word, width, path):
                let color = colours[word] ?? named
                let shape = NSBezierPath()
                for p in path {
                    switch p {
                    case let .move(x, y): shape.move(to: NSPoint(x: x, y: y))
                    case let .line(x, y): shape.line(to: NSPoint(x: x, y: y))
                    case let .quad(cx, cy, x, y): shape.curve(to: NSPoint(x: x, y: y), controlPoint: NSPoint(x: cx, y: cy))
                    case let .curve(ax, ay, bx, by, x, y): shape.curve(to: NSPoint(x: x, y: y), controlPoint1: NSPoint(x: ax, y: ay), controlPoint2: NSPoint(x: bx, y: by))
                    case .close: shape.close()
                    }
                }
                c.setAlpha(alpha)
                if fill {
                    color.setFill()
                    shape.fill()
                } else {
                    shape.lineWidth = width
                    shape.lineJoinStyle = .round
                    shape.lineCapStyle = .round
                    color.setStroke()
                    shape.stroke()
                }
            case let .text(text):
                c.setAlpha(alpha)
                (colours[text.word] ?? text.color).setFill()
                text.draw(in: c)
            case .save:
                saved.append(alpha)
                c.saveGState()
            case .restore:
                alpha = saved.popLast() ?? 1
                c.restoreGState()
            case let .transform(a, b, cc, d, tx, ty):
                c.concatenate(CGAffineTransform(a: a, b: b, c: cc, d: d, tx: tx, ty: ty))
            case let .opacity(amount):
                alpha *= amount
            }
        }
        for _ in saved { c.restoreGState() }
        return true
    }

    /// Change a layer at once, without the animation that Core Animation adds.
    package static func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// Draw `image`, made from a bitmap of this surface's history, over
    /// `width` by `height` points from the top-left corner of the current
    /// graphics context (flipped), at `fraction` of its opacity.
    static func drawImage(_ image: CGImage, width: Double, height: Double, fraction: Double = 1) {
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        NSImage(cgImage: image, size: rect.size).draw(in: rect, from: NSRect(x: 0, y: 0, width: 0, height: 0), operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
    }

    /// Run `draw` with `c` as the current graphics context (its transform
    /// y down), in this surface's appearance.
    func drawing(into c: CGContext, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance(draw)
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - The surface

/// A trail: how the previous frame is drawn beneath each new one.
struct TrailSpec: Equatable {
    let halfLifeMs: Double
    let zoom: Double
    let turn: Double
    let shiftX: Double
    let shiftY: Double
}

/// `ui-surface`: a drawing surface (see the top of this file).
@MainActor
package final class DrawingSurface: NSView {
    package weak var host: (any SurfacePage)?
    /// The most pixels one history bitmap holds; a larger surface keeps its
    /// history below its backing scale. Measured on Apple silicon (M-series,
    /// Core Graphics on the CPU), compositing the previous frame costs about
    /// 14 ms a megapixel, so this keeps a trail's frame near 7 ms.
    static let historyPixels = 500_000.0
    nonisolated static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The pixels a point covers in what the surface draws: its window's
    /// backing scale, except in a spec, which draws at 2 on any display
    /// (as `probe` renders Core Graphics), so a probe reads the same pixels
    /// on a 1x screen as on a Retina one.
    private var drawingScale: Double {
        switch Settings.current.scale {
        case .window: return Double(window?.backingScaleFactor ?? 2)
        case .fixed(let scale): return Double(scale)
        }
    }

    private var marks: [SceneMark] = []
    /// Metal draws no text, so a scene with one is drawn with Core Graphics.
    private var holdsText = false
    private var mayUseMetal: Bool { SurfaceRenderer.mayUseMetal && !holdsText }
    /// Scene units in points: nil for `points`, else the rectangle to show.
    private var space: CGRect?
    private var background: NSColor = .clear
    private(set) var pacing = SurfacePacing.onDemand
    /// Whether the display paces the surface now.
    var displayPaced: Bool {
        switch pacing {
        case .onDemand: false
        case .display: true
        case .ambient: !AmbientMotion.shared.isStill
        }
    }
    /// An ambient picture that shows a frame and is not to move.
    private var standsStill: Bool { pacing.isAmbient && !displayPaced && frames > 0 }
    /// The most frames a second, if fewer than the display has.
    var frameRate: Float? { pacing.isAmbient ? AmbientMotion.rate : nil }
    /// When an ambient picture that stands still drew its last frame.
    private var rested: Double?
    /// The numbers of its last frame, which it keeps meanwhile.
    private var lastParams: [String: Float] = [:]
    private var trail: TrailSpec?
    private var resetWord = "0"
    package private(set) var label = ""
    private var surfaceAccessibility = SurfaceAccessibility()
    private var descriptionDetails: String?
    package var regionCount: Int { surfaceAccessibility.count }
    private var layoutPosts = 0
    /// How often this surface told AppKit that its accessible parts moved or changed.
    var accessibilityLayoutPosts: Int { layoutPosts }
    // A label may be truncated, repeated or changed while this view is alive.
    private var coreGraphicsID: Int64?

    /// Logical frames drawn so far, and the last one's time and steps.
    private(set) var frames = 0
    private var lastTime: Double?
    private var last: [DrawStep] = []
    /// Whether the next repaint draws a new frame first.
    private var due = true
    /// While the surface draws on demand with Core Graphics.
    private let picture: SurfacePicture
    /// Whether the picture is of an older frame, size or look.
    private var pictureDue = true
    /// Whether the picture only has another view to show.
    private var pictureMoves = false
    /// Whether another surface of this turn has brought the picture up to date.
    private var pictureIsNew = false
    private static var changed = ChangedSurfaces()
    /// The colours that the picture was drawn with.
    private var colours: [String: NSColor] = [:]
    /// How many times the frame of the last change was lost.
    private var losses = 0
    private var wasShown = false

    /// The two history bitmaps, the one the next frame draws into, the
    /// latest frame's image (from the other) and the scale they are at.
    private var bitmaps: [CGContext] = []
    private var next = 0
    private var current: CGImage?
    private var historyScale = 1.0
    private var historySize = (width: 0, height: 0)
    /// While drawing with Metal (SurfaceMetal.swift).
    private(set) var metal: MetalSurface?

    /// The shaders the app asks for, the programs drawing now (the last
    /// good of each stage), each stage's errors, and the status last
    /// reported (SurfaceShaders.swift).
    private var shaders = ShaderRequest()
    private var warpProgram: ShaderProgram?
    private var compositeProgram: ShaderProgram?
    private var shaderErrors = StageErrors()
    /// The frame time these shaders started at, and the frames since.
    private var shaderEpoch: Double?
    private var shaderFrames: UInt32 = 0
    private var reported: String?
    private var shadersDirty = false
    /// The GPU stopped a frame that ran these sources, so they don't run again.
    private var gpuStopped = false
    private var awaitsSetup = false
    /// Reports the shader status (`none`, `running`, `fallback`, or
    /// `failed` and an error a line) as the `shader` event's payload.
    package var onShaderStatus: ((String) -> Void)?
    /// Whether the app has a handler for this input (SurfaceGestures.swift).
    package var hearsInput: ((SurfaceInput) -> Bool)?
    /// Tells the app of the input, as the event's payload.
    package var onInput: ((SurfaceInput, String, SurfaceReport) -> Void)?
    /// Whether the app has a handler for the size.
    package var hearsSize: (() -> Bool)?
    /// Whether what is behind the surface gets the pointer.
    package var letsPointerThrough: (() -> Bool)?
    /// Where the pointer is, while it is over the surface with no button down.
    var pointerPlace: NSPoint?
    /// Tells the app of the size, in whole points.
    package var onSize: ((UInt32, UInt32) -> Void)?
    /// The size that the app has heard, and whether a report waits.
    private var heardSize: (UInt32, UInt32)?
    private var sizeWaits = false
    /// The press that the pointer holds.
    var press: SurfacePress?
    /// The next frame time a `ROC_SURFACE_SHOTS` snapshot is due, and how many.
    private var nextShot: Double?
    private var shots = 0

    init(picture: SurfacePicture) {
        self.picture = picture
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // What a scene draws outside the surface is not shown.
        clipsToBounds = true
        setAccessibilityElement(false)
        setAccessibilityRole(.image)
        // Without this VoiceOver takes the drawing for a disabled one.
        setAccessibilityEnabled(true)
        _ = FrameClock.shared
    }

    package convenience init() { self.init(picture: SurfacePicture()) }

    required init?(coder: NSCoder) { fatal("DrawingSurface is not archived") }

    package nonisolated override var isFlipped: Bool { true }

    /// The attributes a surface reads. `DrawingSurfaceKind` classifies their layout cost.
    package static let attributes = ["scene", "space", "background", "pacing", "trail", "reset", "label", "details", "regions", "shader-warp", "shader-composite", "shader-params", "shader-colors"]

    package func apply(_ name: String, _ value: String?) {
        let word = value ?? ""
        switch name {
        case "scene":
            marks = Scene.parse(word)
            let held = holdsText
            holdsText = marks.contains { if case .text = $0 { true } else { false } }
            if held != holdsText { updateRenderer() }
        case "space":
            let parts = word.split(separator: " ").map(String.init)
            if word.isEmpty || word == "points" {
                space = nil
            } else {
                let v = parts.dropFirst().compactMap { Double($0) }.filter { $0.isFinite }
                guard parts.count == 5, parts[0] == "fit", v.count == 4, v[2] > 0, v[3] > 0 else {
                    fatal("surface space \(word) is not points or fit X Y WIDTH HEIGHT")
                }
                space = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            }
            markAccessibilityChanged()
            if showsPicture, !pictureDue {
                // The frame stays, and its picture moves.
                pictureMoves = true
                needsDisplay = true
                Self.changed.insert(self)
                return
            }
        case "background":
            background = ColorWords.color(value ?? "clear")
        case "pacing":
            switch value ?? "on-demand" {
            case "on-demand": pacing = .onDemand
            case "display": pacing = .display
            case "ambient": pacing = .ambient
            default: fatal("surface pacing \(word) is not on-demand, display or ambient")
            }
            // The next link has the rate of the new pacing.
            FrameClock.shared.stop(self)
            updateTicking()
        case "trail":
            let parts = word.split(separator: " ").map(String.init)
            let was = trail
            if word.isEmpty || word == "none" {
                trail = nil
            } else if parts.count == 6, parts[0] == "trail" {
                let v = parts.dropFirst().compactMap { Double($0) }.filter { $0.isFinite }
                guard v.count == 5, v[0] > 0, v[1] > 0 else { fatal("surface trail \(word) is not trail HALF-LIFE ZOOM TURN SHIFT-X SHIFT-Y, a positive half-life and zoom") }
                trail = TrailSpec(halfLifeMs: v[0], zoom: v[1], turn: v[2], shiftX: v[3], shiftY: v[4])
            } else {
                fatal("surface trail \(word) is not none or trail HALF-LIFE ZOOM TURN SHIFT-X SHIFT-Y")
            }
            if (was == nil) != (trail == nil) {
                // Starting or ending a trail starts from an empty history.
                releaseHistory()
                layer?.contents = nil
                if !displayPaced { updateRenderer() }
            }
        case "reset":
            // A new value clears the trail.
            let next = value ?? "0"
            if resetWord != next { clearHistory() }
            resetWord = next
        case "label":
            label = word
            markAccessibilityChanged()
            return
        case "details":
            surfaceAccessibility.pendingDetails = word
            markAccessibilityChanged()
            return
        case "regions":
            surfaceAccessibility.pendingRegions = word
            markAccessibilityChanged()
            return
        case "shader-warp", "shader-composite", "shader-params", "shader-colors":
            var next = shaders
            if name == "shader-warp" { next.warp = word }
            if name == "shader-composite" { next.composite = word }
            if name == "shader-params" {
                next.params = ShaderRequest.parseParams(word)
                next.paramsWord = word
                if standsStill, next.shape.numbers == shaders.shape.numbers {
                    // The numbers would move the picture.
                    shaders = next
                    return
                }
            }
            if name == "shader-colors" { next.colors = ShaderRequest.parseColors(word) }
            let restart = next.warp != shaders.warp || next.composite != shaders.composite
            shaders = next
            if restart {
                gpuStopped = false
                // New sources start from an empty history and time 0.
                shaderEpoch = nil
                metal?.clear()
            }
            // Once for all the attributes of a turn: after it, or at the
            // next frame, whichever is first.
            if !shadersDirty {
                shadersDirty = true
                host?.post { [weak self] in self?.settleShaders() }
            }
        default:
            break
        }
        wantFrame()
    }

    private func markAccessibilityChanged() {
        host?.markSurfaceAccessibility(self)
    }

    package func reconcileAccessibility() -> Bool {
        // The state calls the surface's AppKit setters while updating its
        // own region records. Move it out to avoid overlapping Swift access.
        var state = surfaceAccessibility
        let changed = state.reconcile(in: self)
        surfaceAccessibility = state
        return changed
    }

    func setDescriptionDetails(_ details: String?) {
        descriptionDetails = details
        setAccessibilityHelp(toolTip)
    }

    package override func setAccessibilityHelp(_ accessibilityHelp: String?) {
        // A tooltip wrapper also supplies help. Keep the graphic's own
        // description in the tree and leave the visual tooltip in place.
        super.setAccessibilityHelp(descriptionDetails ?? accessibilityHelp)
    }

    package func postAccessibilityLayoutChanged() {
        guard window != nil else { return }
        NSAccessibility.post(element: self, notification: .layoutChanged)
        layoutPosts += 1
    }

    /// Draw a new frame at the next repaint.
    package func wantFrame() {
        losses = 0
        due = true
        pictureDue = true
        needsDisplay = true
        if window != nil, showsPicture { Self.changed.insert(self) }
    }

    /// Without ticks nothing but the next change would draw a frame that was
    /// due, so it is drawn as soon as it can be.
    private func drawIfDue() {
        if due, !ticking, isShown { needsDisplay = true }
    }

    /// The way of a frame to the screen ended. One paced on demand that never
    /// reached it is drawn once more. If that is lost too, it waits until the
    /// display is back, because a display that takes none would keep the GPU busy.
    private func frameArrived(isShown: Bool) {
        guard !ticking else { return }
        if isShown {
            losses = 0
            return drawIfDue()
        }
        losses += 1
        guard losses == 1 else { return }
        due = true
        drawIfDue()
    }

    /// Forget the trail: the next frame draws over the background alone.
    func clearHistory() {
        current = nil
        metal?.clear()
        wantFrame()
    }

    private func releaseHistory() {
        bitmaps = []
        current = nil
        historySize = (0, 0)
    }

    // MARK: Frames

    /// A display refresh (or a spec's `frame`): one new frame now.
    func tick(at time: Double, link: (tick: Double, target: Double)? = nil, manualUsesUptime: Bool = false) {
        let interval = Signposts.begin(.frame)
        defer { interval?.end() }
        let timing = SurfaceFrameTiming(label: label, time: time, link: link)
        guard let session = Observe.current else {
            drawFrame(timing, observed: nil)
            return
        }
        let host = host
        let previous = host?.observation
        let tick = ObserveTick(session, window: host?.observationID(of: window) ?? 0)
        tick.paint = true
        host?.observation = tick
        defer {
            host?.observation = previous
            tick.finish()
        }
        let observed = session.recordsSurfaceFrames ? FrameRecords.Draw(
            tick, timing: timing, manualUsesUptime: manualUsesUptime
        ) : nil
        drawFrame(timing, observed: observed)
    }

    private func drawFrame(_ timing: SurfaceFrameTiming, observed: FrameRecords.Draw?) {
        produce(timing, observed: observed)
        if frames > 0 { needsDisplay = true }
    }

    /// A surface with a shader starts with its own picture. Until Metal and
    /// the shader are ready it shows its background, because the scene
    /// without the shader can look like something else.
    private var awaitsShader: Bool {
        frames == 0 && mayUseMetal && shaderWord == "pending"
    }

    /// The size changed, and no frame has it yet.
    private var awaitsNewSize = false

    /// Draw the frame of a new size as the view gets it, so that the window never shows
    /// the picture of the old size, stretched. Until Metal's first frame is on the screen
    /// the view has no such picture.
    private func drawNewSize() {
        guard awaitsNewSize else { return }
        awaitsNewSize = false
        guard let metal, metal.hasShown, isShown else { return }
        // The last tick drew for a moment that is still to come.
        let time = max(FrameClock.shared.now, lastTime ?? 0)
        produce(SurfaceFrameTiming(label: label, time: time, link: nil), forNewSize: true)
    }

    /// The new frame, if one is due. A surface on the frame clock draws
    /// its frames at its ticks alone, so a change waits for the next one.
    package func produceIfDue() {
        if due, !ticking, isShown || !usesMetalOnDemand { produce(SurfaceFrameTiming(label: label, time: FrameClock.shared.now, link: nil)) }
    }

    /// How long after its display-link target a frame reaches the glass:
    /// Metal's measure of its last frames, 0 for Core Graphics.
    var presentLag: Double { metal?.presentLag ?? 0 }

    /// The display is back, or another one shows the window.
    package func displayReturned() {
        guard let metal else { return drawIfDue() }
        guard !ticking else { return metal.displayReturned() }
        // No tick counts how long a frame stays away.
        if metal.awaiting > 0 {
            metal.renew()
            due = true
        }
        if losses > 1 {
            losses = 0
            due = true
        }
        drawIfDue()
    }

    /// The clock's source changed, and with it the screen.
    func clockChanged() {
        metal?.renew()
        if !ticking { wantFrame() }
    }

    /// Every frame so far is drawn and on its screen.
    func framesSettled() async { await metal?.settled() }

    /// Draw one logical frame for this clock sample.
    private func produce(_ timing: SurfaceFrameTiming, forNewSize: Bool = false, observed: FrameRecords.Draw? = nil) {
        settleShaders()
        guard !awaitsShader else { return }
        let time = timing.time
        let steps = DrawingSurface.resolve(marks, at: time)
        if let metal {
            // A frame the GPU is too far behind for is skipped; the next
            // covers its time.
            guard render(steps, with: metal, timing: timing, forNewSize: forNewSize, observed: observed) else { return }
            releaseHistory()
            snapshotIfDue(at: time)
        } else {
            if timing.link != nil { _ = AVTiming.shared.frame(timing, metal: false) }
            if let trail { composite(steps, trail, at: time) }
            if let observed {
                let id = coreGraphicsID ?? observed.session.nextID()
                coreGraphicsID = id
                observed.session.frames.coreGraphics(observed, surface: id)
            }
        }
        last = steps
        lastTime = time
        frames += 1
        due = false
    }

    /// Into the bitmap the previous frame is not in: the background, the
    /// previous frame moved and faded by the time since it, then the scene.
    private func composite(_ steps: [DrawStep], _ trail: TrailSpec, at time: Double) {
        let width = Double(bounds.width), height = Double(bounds.height)
        guard width >= 1, height >= 1 else { releaseHistory(); return }
        let scale = min(drawingScale, (DrawingSurface.historyPixels / (width * height)).squareRoot())
        let size = (width: Int((width * scale).rounded(.up)), height: Int((height * scale).rounded(.up)))
        if bitmaps.isEmpty || size != historySize || scale != historyScale {
            bitmaps = (0..<2).compactMap { _ in
                DrawingSurface.makeBitmapContext(width: size.width, height: size.height, scale: scale)
            }
            if bitmaps.count != 2 { fatal("could not make a \(size.width)x\(size.height) history bitmap for a drawing surface") }
            historySize = size
            historyScale = scale
            current = nil
            next = 0
        }
        let c = bitmaps[next]
        let imageWidth = Double(size.width) / scale, imageHeight = Double(size.height) / scale
        drawing(into: c) {
            c.saveGState()
            c.clear(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
            c.setFillColor(background.cgColor)
            c.fill(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
            if let previous = current, let lastTime {
                let dt = max(0, time - lastTime)
                c.saveGState()
                c.translateBy(x: trail.shiftX * dt, y: trail.shiftY * dt)
                c.translateBy(x: width / 2, y: height / 2)
                c.rotate(by: trail.turn * dt)
                let zoom = pow(trail.zoom, dt)
                c.scaleBy(x: zoom, y: zoom)
                c.translateBy(x: -width / 2, y: -height / 2)
                c.interpolationQuality = .low
                DrawingSurface.drawImage(previous, width: imageWidth, height: imageHeight, fraction: pow(0.5, dt * 1000 / trail.halfLifeMs))
                c.restoreGState()
            }
            c.saveGState()
            let m = mapping()
            c.translateBy(x: m.dx, y: m.dy)
            c.scaleBy(x: m.scale, y: m.scale)
            DrawingSurface.render(steps, in: c)
            c.restoreGState()
            c.restoreGState()
        }
        current = c.makeImage()
        next = 1 - next
    }

    /// A frame with Metal: the same order as `composite`, at the full
    /// backing resolution; a warp shader takes the trail's place, and a
    /// composite shader maps the result to the screen. False when the
    /// frame was skipped.
    private func render(_ steps: [DrawStep], with metal: MetalSurface, timing: SurfaceFrameTiming, forNewSize: Bool,
                        observed: FrameRecords.Draw?) -> Bool {
        let time = timing.time
        layoutMetal()
        var move: Affine?
        var fade = 1.0
        let stages = shaderFrame(at: time, metal: metal)
        if stages?.warp != nil {
            // The warp shader replaces the trail.
        } else if let trail, let lastTime {
            let dt = max(0, time - lastTime)
            let cx = Double(bounds.width) / 2, cy = Double(bounds.height) / 2
            let angle = trail.turn * dt, zoom = pow(trail.zoom, dt)
            // Shift, then about the centre: turn, then zoom.
            let turnAndZoom = Affine(a: cos(angle) * zoom, b: sin(angle) * zoom, c: -sin(angle) * zoom, d: cos(angle) * zoom, tx: 0, ty: 0)
            move = Affine(tx: trail.shiftX * dt + cx, ty: trail.shiftY * dt + cy).concat(turnAndZoom).concat(Affine(tx: -cx, ty: -cy))
            fade = pow(0.5, dt * 1000 / trail.halfLifeMs)
        }
        let m = mapping()
        var scene = Tessellation([], base: Affine())
        var paint: [Float] = [0, 0, 0, 0]
        effectiveAppearance.performAsCurrentDrawingAppearance {
            scene = Tessellation(steps, base: Affine(a: m.scale, d: m.scale, tx: m.dx, ty: m.dy))
            if let c = background.usingColorSpace(.sRGB) {
                let a = Double(c.alphaComponent)
                paint = [Float(Double(c.redComponent) * a), Float(Double(c.greenComponent) * a), Float(Double(c.blueComponent) * a), Float(a)]
            }
        }
        let avFrame = timing.link == nil ? 0 : AVTiming.shared.frame(timing, metal: true)
        let drawn = metal.frame(scene, background: paint, trail: move, fade: fade, shaders: stages,
                                label: timing.label, timing: avFrame, aim: timing.link?.target, waitsForImage: !ticking, forNewSize: forNewSize, observed: observed)
        if !drawn { AVTiming.shared.skippedFrame() }
        if drawn, stages != nil { shaderFrames &+= 1 }
        return drawn
    }

    // MARK: Shaders

    /// This frame's shader inputs, or nil when no stage is ready.
    private func shaderFrame(at time: Double, metal: MetalSurface) -> ShaderFrame? {
        guard let target = metal.target else { return nil }
        return shaderFrame(at: time, width: target.width, height: target.height)
    }

    private func shaderFrame(at time: Double, width: Int, height: Int, dt fixed: Double? = nil) -> ShaderFrame? {
        guard warpProgram != nil || compositeProgram != nil else { return nil }
        if shaderEpoch == nil {
            shaderEpoch = time
            shaderFrames = 0
        }
        var dt: Float = 0
        if let lastTime { dt = Float(max(0, time - lastTime)) }
        if pacing.isAmbient {
            // The picture goes on from where it stood.
            if let rested, let epoch = shaderEpoch {
                shaderEpoch = epoch + max(0, time - rested)
                dt = 0
            }
            rested = ticking ? nil : time
        }
        let elapsed = Float(max(0, time - (shaderEpoch ?? time)))
        if let fixed { dt = Float(fixed) }
        let w = Float(width), h = Float(height)
        let uniforms: [Float] = [
            w, h, 1 / w, 1 / h, w / h, elapsed, dt, Float(bitPattern: shaderFrames),
            DrawingSurface.scalar("audio.bass", at: time), DrawingSurface.scalar("audio.mids", at: time),
            DrawingSurface.scalar("audio.treble", at: time), DrawingSurface.scalar("audio.level", at: time),
        ]
        // Each param read once, by name, in each program's own order.
        var values: [String: Float] = [:]
        for (name, number) in shaders.params { values[name] = (standsStill ? lastParams[name] : nil) ?? Float(paramValue(number, at: time)) }
        lastParams = values
        let colors = shaderColors()
        return ShaderFrame(
            warp: warpProgram, composite: compositeProgram, uniforms: uniforms,
            warpParams: warpProgram?.params.values(colors, values) ?? [],
            compositeParams: compositeProgram?.params.values(colors, values) ?? [],
            audio: DrawingSurface.audioBlock(at: time))
    }

    /// The app's colours in this appearance: linear sRGB light, and the opacity.
    private func shaderColors() -> [String: [Float]] {
        guard !shaders.colors.isEmpty else { return [:] }
        var found: [String: [Float]] = [:]
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (name, word) in shaders.colors {
                guard let c = ColorWords.color(word).usingColorSpace(.sRGB) else { continue }
                found[name] = [c.redComponent, c.greenComponent, c.blueComponent].map { Float(ShaderParams.linear(Double($0))) } + [Float(c.alphaComponent)]
            }
        }
        return found
    }

    /// `bench-surfaces`: this surface's last scene and its shaders drawn
    /// `frames` times at 60 Hz into a target of `width` by `height` pixels
    /// (at 2 pixels a point, the scene fitted as the surface fits it), each
    /// waited for; the GPU's mean and most time a frame, in milliseconds,
    /// or nil without a shader running.
    package func benchShaders(frames: Int, width: Int, height: Int) -> (Double, Double)? {
        guard let metal, warpProgram != nil || compositeProgram != nil else { return nil }
        let target = MetalTarget(renderer: metal.renderer, width: width, height: height, scale: 2)
        let w = Double(width) / 2, h = Double(height) / 2
        let m = DrawingSurface.mapping(space: space, width: w, height: h)
        var sum = 0.0, most = 0.0
        let start = FrameClock.shared.now
        for i in 0..<frames {
            let time = start + Double(i) / 60
            var scene = Tessellation([], base: Affine())
            effectiveAppearance.performAsCurrentDrawingAppearance {
                scene = Tessellation(DrawingSurface.resolve(marks, at: time), base: Affine(a: m.scale, d: m.scale, tx: m.dx, ty: m.dy))
            }
            guard let stages = shaderFrame(at: time, width: width, height: height, dt: 1.0 / 60),
                  let commands = target.render(scene, background: [0, 0, 0, 1], trail: nil, fade: 1, shaders: stages)
            else { return nil }
            commands.commit()
            commands.waitUntilCompleted()
            let ms = (commands.gpuEndTime - commands.gpuStartTime) * 1000
            sum += ms
            most = max(most, ms)
            shaderFrames &+= 1
        }
        return (sum / Double(max(frames, 1)), most)
    }

    /// A param's number at `time`, as a scene's numbers read.
    private func paramValue(_ n: SceneNumber, at time: Double) -> Double {
        guard let name = n.source else { return n.offset }
        guard let sample = SurfaceSources.shared.source(name)?.latest(at: time) else { return n.offset }
        switch sample {
        case let .scalar(v): return n.index == nil ? n.offset + n.scale * Double(v) : n.offset
        case let .series(values):
            guard let i = n.index else { fatal("surface source \(name) gave a series where a shader param needs a number") }
            return i < values.count ? n.offset + n.scale * Double(values[i]) : n.offset
        }
    }

    /// The shader attributes changed since the programs were brought in line.
    private func settleShaders() {
        guard shadersDirty else { return }
        shadersDirty = false
        updateRenderer()
    }

    /// Bring the programs in line with what the app asks for and the
    /// renderer in use, and report the status when it changes. A stage
    /// still compiling keeps its last good program (or none) and calls
    /// back here when done; a spec waits for it.
    func updateShaders() {
        guard shaders.wanted else {
            warpProgram = nil
            compositeProgram = nil
            shaderErrors = StageErrors()
            report("none")
            return
        }
        guard let metal else {
            // Core Graphics: the marks and the trail alone. A surface that
            // will draw with Metal, but is hidden, not yet in a window or
            // ahead of the setup, says nothing new.
            if !mayUseMetal { report("fallback") }
            return
        }
        guard !gpuStopped else { return }
        var pending = false
        for stage in [ShaderStage.warp, .composite] {
            let source = stage.isWarp ? shaders.warp : shaders.composite
            if source.isEmpty {
                set(stage, nil)
                shaderErrors[stage] = nil
                continue
            }
            if let problem = shaders.paramProblem {
                shaderErrors[stage] = [ShaderError(stage: stage, line: 0, column: 0, message: problem)]
                continue
            }
            switch metal.programs.program(stage, source, params: shaders.shape) {
            case let .ready(program):
                set(stage, program)
                shaderErrors[stage] = nil
            case let .failed(errors):
                // The last good program keeps drawing.
                shaderErrors[stage] = errors
            case let .pending(compile):
                pending = true
                compile.finished.append { [weak self] in self?.updateShaders() }
            }
        }
        if pending { return }
        let errors = (shaderErrors[.warp] ?? []) + (shaderErrors[.composite] ?? [])
        report(errors.isEmpty ? "running" : (["failed"] + errors.map { $0.word }).joined(separator: "\n"))
    }

    private func set(_ stage: ShaderStage, _ program: ShaderProgram?) {
        let old = stage.isWarp ? warpProgram : compositeProgram
        if old === program { return }
        if stage.isWarp { warpProgram = program } else { compositeProgram = program }
        if stage.isWarp, old == nil || program == nil { metal?.clear() }
        wantFrame()
    }

    /// The GPU failed a frame that ran a shader: drop both stages until
    /// the app sends new sources, and say why.
    private func shaderFault(_ why: String) {
        guard warpProgram != nil || compositeProgram != nil else { return }
        gpuStopped = true
        warpProgram = nil
        compositeProgram = nil
        for stage in [ShaderStage.warp, .composite] where !(stage.isWarp ? shaders.warp : shaders.composite).isEmpty {
            shaderErrors[stage] = [ShaderError(stage: stage, line: 0, column: 0, message: "the GPU stopped the frame (\(why)); the surface draws without its shaders until they change")]
        }
        metal?.clear()
        wantFrame()
        let errors = (shaderErrors[.warp] ?? []) + (shaderErrors[.composite] ?? [])
        report((["failed"] + errors.map { $0.word }).joined(separator: "\n"))
    }

    private func report(_ status: String) {
        guard status != reported else { return }
        defer { drawIfDue() }
        // The first `none` of a surface without shaders says nothing.
        if reported == nil, status == "none" { reported = status; return }
        reported = status
        onShaderStatus?(status)
    }

    /// The status word a dump shows: running, failed, fallback or pending.
    var shaderWord: String? {
        guard shaders.wanted else { return nil }
        guard let r = reported, r != "none" else { return "pending" }
        return r.split(separator: "\n").first.map(String.init)
    }

    /// `ROC_SURFACE_SHOTS`: this frame as a PNG, every two seconds of frame time.
    private func snapshotIfDue(at time: Double) {
        guard let dir = Settings.current.surfaceShots, let target = metal?.target else { return }
        guard let due = nextShot else { nextShot = time + SurfaceDiagnostics.every; return }
        guard time >= due else { return }
        nextShot = time + SurfaceDiagnostics.every
        shots += 1
        target.writePNG("\(dir)/\(SurfaceDiagnostics.fileName(label))-\(shots).png")
    }

    /// The Metal layer to the view's size and backing scale.
    private func layoutMetal() {
        let width = Double(bounds.width), height = Double(bounds.height)
        metal?.layout(width: width, height: height, scale: DrawingSurface.metalScale(width: width, height: height, scale: drawingScale))
    }

    /// The scale at which a texture can hold a surface of this size. Metal
    /// makes none of more pixels on a side.
    static func metalScale(width: Double, height: Double, scale: Double) -> Double {
        min(scale, SceneDrawing.maxSide / max(width, height, 1))
    }

    /// Start the setup of Metal, and change to it when it is done.
    private func prepareMetal() {
        let setup = MetalSetup.shared
        setup.start()
        guard setup.isMaking, !awaitsSetup else { return }
        awaitsSetup = true
        setup.whenFinished { [weak self] in
            guard let self else { return }
            awaitsSetup = false
            if window != nil { updateRenderer() }
        }
    }

    /// A surface paced on demand that Metal draws, now or when its setup is
    /// done, because it has shaders or a trail that Metal began.
    private var usesMetalOnDemand: Bool {
        !displayPaced && mayUseMetal && (shaders.wanted || (trail != nil && metal != nil))
    }

    /// Draw with Metal while it is chosen and there, and the surface is on
    /// the frame clock or has shaders; with Core Graphics otherwise. A trail
    /// stays with the renderer that began it when the pacing stops. A
    /// surface paced on demand keeps its picture while it is hidden.
    package func updateRenderer() {
        defer { FrameClock.shared.keep(self, onDemand: metal != nil && !displayPaced) }
        if displayPaced || usesMetalOnDemand, window != nil, mayUseMetal { prepareMetal() }
        let wants = mayUseMetal && (ticking || (usesMetalOnDemand && window != nil && (metal != nil || isShown)))
        if wants, metal == nil {
            guard let renderer = MetalSetup.shared.renderer, let layer else {
                updateShaders()
                return
            }
            let made = MetalSurface(renderer, over: layer, makeLayer: MetalSetup.shared.makeLayer)
            made.onShaderFault = { [weak self] why in self?.shaderFault(why) }
            made.onFirstShown = { [weak self] in self?.needsDisplay = true }
            made.onFree = { [weak self] in self?.drawIfDue() }
            made.onArrived = { [weak self] in self?.frameArrived(isShown: $0) }
            metal = made
            layoutMetal()
            if trail != nil, bitmaps.count == 2, case .some = current {
                // The trail goes on from the last frame, which is in the
                // bitmap that the next one would not have drawn into.
                made.target?.inherit(bitmaps[1 - next], width: historySize.width, height: historySize.height,
                                      points: CGSize(width: Double(historySize.width) / historyScale, height: Double(historySize.height) / historyScale))
            }
            needsDisplay = true
        } else if !wants, let old = metal {
            old.remove(mayWait: host?.isRetired == false)
            metal = nil
            wantFrame()
        }
        updateShaders()
    }

    /// Which renderer draws this surface.
    var rendererName: String { metal == nil ? "core graphics" : "metal (\(metal?.renderer.device.name ?? ""))" }

    package override func layout() {
        super.layout()
        surfaceAccessibility.updateFrames(in: self)
        layoutMetal()
    }

    /// A flipped (top-left origin, y down) premultiplied RGBA8 sRGB bitmap context scaled in points.
    nonisolated static func makeBitmapContext(width: Int, height: Int, scale: Double) -> CGContext? {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        c.translateBy(x: 0, y: Double(height))
        c.scaleBy(x: scale, y: -scale)
        return c
    }

    /// Map a scene's coordinate space into a rectangle of `width` by `height` points.
    static func mapping(space: CGRect?, width: Double, height: Double) -> Mapping {
        guard let space else { return Mapping(scale: 1, dx: 0, dy: 0) }
        let s = min(width / space.width, height / space.height)
        return Mapping(scale: s, dx: (width - space.width * s) / 2 - space.minX * s, dy: (height - space.height * s) / 2 - space.minY * s)
    }

    /// The scene's units in this view's points.
    func mapping() -> Mapping {
        DrawingSurface.mapping(space: space, width: Double(bounds.width), height: Double(bounds.height))
    }

    /// Whether the surface shows its frame as one picture that can move.
    /// One picture can't hold every pixel of a longer surface, so that draws itself in `draw(_:)`.
    private var showsPicture: Bool {
        !displayPaced && trail == nil && metal == nil && !usesMetalOnDemand && Double(max(bounds.width, bounds.height)) * drawingScale <= SceneDrawing.maxSide
    }

    /// Bring the picture up to date, with those of all surfaces that changed in the same
    /// turn, so that the ones that overlap change in one frame.
    private func updatePicture() {
        let isNew = pictureIsNew
        pictureIsNew = false
        if isNew, !pictureDue, !pictureMoves { return }
        // AppKit asks by itself too, as when the system's colours change.
        if !pictureMoves { pictureDue = true }
        let others = Self.changed.take(in: window).filter {
            $0 !== self && $0.showsPicture && ($0.pictureDue || $0.pictureMoves) && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }
        for surface in others { surface.pictureIsNew = true }
        for group in ChangedSurfaces.overlapping([self] + others) {
            for surface in group { surface.givePicture() }
            PictureStack.changed(group.map(\.picture))
        }
    }

    /// Draw the picture for a new frame, size or look, and only say where it goes for a new view.
    private func givePicture() {
        guard let layer else { return }
        produceIfDue()
        let draws = pictureDue
        (pictureDue, pictureMoves) = (false, false)
        if draws { effectiveAppearance.performAsCurrentDrawingAppearance { colours = DrawingSurface.colours(of: last) } }
        let drawing = SceneDrawing(steps: last, colours: colours, mapping: mapping(), width: Double(bounds.width), height: Double(bounds.height), scale: drawingScale)
        if draws {
            picture.draw(drawing)
            host?.countMarks(last.count, drawnIn: self)
        } else {
            picture.move(to: drawing)
        }
        DrawingSurface.withoutActions {
            layer.contents = nil
            effectiveAppearance.performAsCurrentDrawingAppearance { layer.backgroundColor = background.cgColor }
            if picture.layer.superlayer !== layer { layer.addSublayer(picture.layer) }
        }
    }

    /// The surface has another way to show its frames, or left its window.
    private func releasePicture() {
        guard !picture.isEmpty || picture.layer.superlayer != nil else { return }
        pictureDue = true
        picture.clear()
        colours = [:]
        DrawingSurface.withoutActions {
            picture.layer.removeFromSuperlayer()
            layer?.backgroundColor = nil
        }
    }

    /// How many pictures the surface holds, for tests.
    var picturesHeld: Int { picture.held }

    // MARK: Showing it

    /// Supply the latest frame when AppKit draws this view into a spec PNG.
    /// A surface before its first frame has its background on the screen.
    private func withLayerFrame(_ use: (CGImage) -> Void) -> Bool {
        drawNewSize()
        if let target = metal?.target, target.hasHistory { return target.withFrameImage(use) }
        if trail != nil {
            produceIfDue()
            if let current { use(current) }
        } else if metal != nil, let c = NSGraphicsContext.current?.cgContext {
            c.setFillColor(background.cgColor)
            c.fill(bounds)
        }
        return true
    }

    private var capturing = false
    package private(set) var captureReadFailed = false

    /// Use the view's drawing path just for the cache pass, then restore
    /// both the presentation layer and the normal drawing policy.
    package func prepareCapture() -> (@MainActor () -> Void)? {
        captureReadFailed = false
        // AppKit caches the layer of a surface that shows a picture.
        guard wantsUpdateLayer, !showsPicture else { return nil }
        let previous = layer?.contents
        let metalLayer = metal?.stage
        let wasHidden = metalLayer?.isHidden ?? false
        capturing = true
        layer?.contents = nil
        metalLayer?.isHidden = true
        needsDisplay = true
        return {
            self.capturing = false
            self.layer?.contents = previous
            metalLayer?.isHidden = wasHidden
            self.needsDisplay = true
        }
    }

    /// With a trail the layer shows the latest history bitmap, and a surface
    /// that draws on demand has its picture. For a display-paced one with
    /// neither, `draw(_:)` draws the frame at the backing scale. It also draws
    /// the background of a surface that has no frame yet.
    package override var wantsUpdateLayer: Bool { !capturing && !awaitsShader && (trail != nil || metal != nil || showsPicture) }

    package override func updateLayer() {
        if showsPicture { return updatePicture() }
        releasePicture()
        if let metal {
            drawNewSize()
            produceIfDue()
            // The Metal layer above shows the frame.
            if metal.hasShown { layer?.contents = nil }
            return
        }
        produceIfDue()
        // Metal may have taken over just now, and has shown nothing yet.
        if metal == nil { layer?.contents = current }
    }

    package override func draw(_ dirtyRect: NSRect) {
        if capturing {
            if !withLayerFrame({ image in
                DrawingSurface.drawImage(image, width: bounds.width, height: bounds.height)
            }) {
                captureReadFailed = true
            }
            return
        }
        releasePicture()
        produceIfDue()
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(background.cgColor)
        c.fill(bounds)
        let m = mapping()
        c.saveGState()
        c.translateBy(x: m.dx, y: m.dy)
        c.scaleBy(x: m.scale, y: m.scale)
        DrawingSurface.render(last, in: c)
        c.restoreGState()
        if !displayPaced { host?.countMarks(last.count, drawnIn: self) }
    }

    package override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            surfaceAccessibility.updateFrames(in: self)
            awaitsNewSize = true
            clearHistory()
            layoutMetal()
            noteSize()
        }
    }

    /// A layout can change the size many times. The app hears of the last one, in a turn
    /// after it, and of none that it knows.
    private func noteSize() {
        guard !sizeWaits, let host, hearsSize?() == true else { return }
        sizeWaits = true
        host.post { [weak self] in
            guard let self else { return }
            sizeWaits = false
            let size = (UInt32(max(0, bounds.width.rounded())), UInt32(max(0, bounds.height.rounded())))
            if let heardSize, heardSize == size { return }
            heardSize = size
            onSize?(size.0, size.1)
        }
    }

    /// A frame may have been lost while the size changed. During the drag
    /// one is often on its way, so a fresh layer then could stop the picture.
    package override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        displayReturned()
    }

    package override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        clearHistory()
        layoutMetal()
    }

    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        wantFrame()
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            // Removed: let go of the pictures and stop the frames.
            releaseHistory()
            releasePicture()
            Self.changed.remove(self)
            layer?.contents = nil
            lastTime = nil
            interruptPress()
        }
        updateTicking()
        wantFrame()
    }

    package override func viewDidHide() {
        super.viewDidHide()
        interruptPress()
        pointerLeaves(as: .earlier)
        updateTicking()
    }

    package override func viewDidUnhide() {
        super.viewDidUnhide()
        updateTicking()
    }

    /// Whether the person can see the surface's window with it in place.
    private var isShown: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        let driven = host?.isDriven == true || Settings.current.screen == .virtual || Settings.current.avTiming
        let minimized = window.isMiniaturized || host?.isMinimized(window) == true
        return window.isVisible && !minimized && (driven || window.occlusionState.contains(.visible))
    }

    /// Display-paced surfaces run while their window is visible.
    package func updateTicking() {
        let isShown = isShown, isBack = isShown && !wasShown
        wasShown = isShown
        AmbientMotion.shared.keep(self, pacing.isAmbient && window != nil)
        if displayPaced, isShown { FrameClock.shared.start(self) } else { FrameClock.shared.stop(self) }
        if pacing.isAmbient, !ticking, rested == nil { rested = lastTime }
        updateRenderer()
        if isBack { displayReturned() }
    }

    /// Ambient pictures stand still now, or move again.
    func ambientMotionChanged() {
        updateTicking()
        wantFrame()
    }

    package var ticking: Bool { FrameClock.shared.isTicking(self) }

    /// Whether a mark of the scene reads `source`.
    package func reads(_ source: String) -> Bool {
        func shape(_ s: SceneShape) -> Bool {
            switch s {
            case .path: return false
            case let .wave(name, _), let .ring(name, _), let .bars(name, _): return name == source
            case let .lissajous(across, down, _): return across == source || down == source
            }
        }
        func number(_ n: SceneNumber) -> Bool { n.source == source }
        if shaders.params.contains(where: { number($0.1) }) { return true }
        return marks.contains { mark in
            switch mark {
            case let .fill(s, _, _): return shape(s)
            case let .stroke(s, _, _, width): return shape(s) || number(width)
            case let .translate(x, y), let .scale(x, y): return number(x) || number(y)
            case let .rotate(n), let .opacity(n): return number(n)
            case .text, .save, .restore, .matrix: return false
            }
        }
    }

    // MARK: Probes (specs)

    /// What the surface shows, drawn at twice its size in points into an
    /// sRGB bitmap; the colour at the point (`x`, `y`) from its top-left, as
    /// percentages of red, green, blue (not premultiplied) and opacity.
    package func probe(_ x: Double, _ y: Double) -> [Int] {
        produceIfDue()
        if showsPicture, pictureDue || pictureMoves { updatePicture() }
        if let metal {
            // The read follows the frames on the same queue.
            guard let target = metal.target else { return [0, 0, 0, 0] }
            let p = target.pixel(Int(x * target.scale), Int(y * target.scale))
            return DrawingSurface.percentages(p[0], p[1], p[2], p[3])
        }
        let scale = 2.0
        let width = Double(bounds.width), height = Double(bounds.height)
        let px = max(1, Int((width * scale).rounded(.up))), py = max(1, Int((height * scale).rounded(.up)))
        guard let c = DrawingSurface.makeBitmapContext(width: px, height: py, scale: scale)
        else { fatal("could not make a bitmap to probe a drawing surface") }
        drawing(into: c) {
            if showsPicture {
                layer?.render(in: c)
            } else if trail != nil {
                if let current {
                    DrawingSurface.drawImage(current, width: Double(historySize.width) / historyScale, height: Double(historySize.height) / historyScale)
                }
            } else {
                c.setFillColor(background.cgColor)
                c.fill(CGRect(x: 0, y: 0, width: width, height: height))
                let m = mapping()
                c.translateBy(x: m.dx, y: m.dy)
                c.scaleBy(x: m.scale, y: m.scale)
                DrawingSurface.render(last, in: c)
            }
        }
        let col = Int(x * scale), row = Int(y * scale)
        guard col >= 0, row >= 0, col < px, row < py, let data = c.data else { return [0, 0, 0, 0] }
        let p = data.assumingMemoryBound(to: UInt8.self) + row * px * 4 + col * 4
        return DrawingSurface.percentages(Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
    }

    /// A premultiplied 8-bit pixel as percentages, not premultiplied.
    static func percentages(_ r: Int, _ g: Int, _ b: Int, _ a: Int) -> [Int] {
        func channel(_ v: Int) -> Int { a == 0 ? 0 : Int((Double(v) / Double(a) * 100).rounded()) }
        return [channel(r), channel(g), channel(b), Int((Double(a) / 255 * 100).rounded())]
    }

    /// The surface's head in a spec's dump: its label, size, pacing and
    /// trail (`:trail held` once its trail has a bitmap, `empty` before).
    package func dumpHead(topOffset: CGFloat?) -> String {
        let pacing = pacing.rawValue
        // `if case`, not `current != nil`: Swift 6.3 resolves `!=` on an
        // optional CF type to `Equatable`'s, through the CoreFoundation
        // overlay's `_CFObject` conformance, which the catalog does not own.
        var hasImage = false
        if case .some = current { hasImage = true }
        let held = hasImage || metal?.target?.hasHistory == true
        let history = trail == nil ? "" : " :trail \(held ? "held" : "empty")"
        let shading = shaderWord.map { " :shader \($0)" } ?? ""
        let top = topOffset.map { " :top-offset \(Int($0.rounded()))" } ?? ""
        return "\(SpecSteps.quote(label)) :width \(Int(bounds.width)) :height \(Int(bounds.height))\(top) :pacing \(pacing)\(displayPaced ? " :ticking \(ticking ? "#t" : "#f")" : "")\(history)\(shading)"
    }

    /// The last frame's scene, one form a line, for a spec's dump: the
    /// space it maps from, then each step in the order it drew.
    package func sceneForms() -> [String] {
        guard !last.isEmpty || space != nil else { return [] }
        var lines: [String] = []
        let m = mapping()
        if let space {
            lines.append("(space :fit \(SpecSteps.decimal(space.minX)) \(SpecSteps.decimal(space.minY)) \(SpecSteps.decimal(space.width)) \(SpecSteps.decimal(space.height)) :scale \(SpecSteps.decimal(m.scale, 3)) :offset \(SpecSteps.decimal(m.dx)) \(SpecSteps.decimal(m.dy)))")
        } else {
            lines.append("(space :points)")
        }
        for step in last {
            switch step {
            case let .figure(fill, _, word, width, path):
                var ends: [String] = []
                for p in path {
                    switch p {
                    case let .move(x, y), let .line(x, y), let .quad(_, _, x, y), let .curve(_, _, _, _, x, y):
                        ends.append("\(SpecSteps.decimal(x)),\(SpecSteps.decimal(y))")
                    case .close: ends.append("close")
                    }
                }
                let paint = fill ? "fill \(SpecSteps.atom(word))" : "stroke \(SpecSteps.atom(word)) \(SpecSteps.decimal(width))"
                lines.append("(\(paint) \(ends.joined(separator: " ")))")
            case let .text(text):
                let room = text.room.map { " :max-width \(SpecSteps.decimal($0))" } ?? ""
                let look = [("anchor", text.anchor, "center"), ("weight", text.weight, "regular"), ("design", text.design, "proportional")]
                    .map { $0.1 == $0.2 ? "" : " :\($0.0) \($0.1)" }.joined()
                lines.append("(text \(SpecSteps.quote(text.text)) \(SpecSteps.atom(text.word)) \(SpecSteps.decimal(text.size)) \(SpecSteps.decimal(text.x)),\(SpecSteps.decimal(text.y))\(look)\(room))")
            case .save: lines.append("(save)")
            case .restore: lines.append("(restore)")
            case let .transform(a, b, c, d, tx, ty):
                lines.append("(transform \([a, b, c, d, tx, ty].map { SpecSteps.decimal($0, 3) }.joined(separator: " ")))")
            case let .opacity(amount): lines.append("(opacity \(SpecSteps.decimal(amount, 3)))")
            }
        }
        return lines
    }
}

// MARK: - The frame clock

/// Each display-paced surface's frames, and what the Metal surfaces paced on
/// demand share with them. The frames come at the display's refresh
/// (`NSView.displayLink`, on the main run loop in its common modes), or,
/// under a spec, only when a `frame` step advances the controlled clock,
/// so a spec runs the same everywhere.
@MainActor
package final class FrameClock {
    package static let shared = FrameClock()

    /// Whether frames come from `frame` steps rather than the display.
    package private(set) var manual = Settings.current.frames == .manual
    /// The controlled clock's time, in seconds.
    package private(set) var manualTime = 0.0
    private var manualUsesUptime = false
    /// The surfaces on the clock, in the order they started.
    private var ticking: [DrawingSurface] = []
    /// The Metal surfaces that are paced on demand.
    private var onDemand: [DrawingSurface] = []
    private var links: [ObjectIdentifier: FrameLink] = [:]
    init() {
        SyntheticSource.followsTime = !manual
        SyntheticSource.registerAll()
        // A frame that was on its way when the display went may never be
        // reported.
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { FrameClock.shared.displayReturned() }
            }
        }
    }

    package func displayReturned() {
        for s in ticking + onDemand { s.displayReturned() }
    }

    func keep(_ s: DrawingSurface, onDemand isKept: Bool) {
        let index = onDemand.firstIndex { $0 === s }
        if isKept, index == nil { onDemand.append(s) }
        if !isKept, let index { onDemand.remove(at: index) }
    }

    /// Where the frames that this clock paces appear.
    func screen(on layer: CAMetalLayer, device: MTLDevice) -> any FrameScreen {
        manual ? SteppedScreen(device) : DisplayScreen(layer)
    }

    /// The time a new frame is drawn at: monotonic seconds.
    var now: Double { manual ? manualTime : HostClock.seconds(HostClock.now()) }

    func isTicking(_ s: DrawingSurface) -> Bool { ticking.contains { $0 === s } }

    package var tickingCount: Int { ticking.count }

    func start(_ s: DrawingSurface) {
        guard !isTicking(s) else { return }
        ticking.append(s)
        if !manual { links[ObjectIdentifier(s)] = FrameLink(view: s) }
    }

    func stop(_ s: DrawingSurface) {
        ticking.removeAll { $0 === s }
        links.removeValue(forKey: ObjectIdentifier(s))?.stop()
    }

    /// The controlled clock on by `seconds`, and one frame for every
    /// surface on it.
    package func advance(_ seconds: Double) {
        manualTime += seconds
        for s in ticking { s.tick(at: manualTime, manualUsesUptime: manualUsesUptime) }
    }

    /// Wait, without holding the main thread, until the shaders are compiled,
    /// the pictures of moved views are drawn and the frames of the last step have
    /// arrived. The next step then finds every surface ready, and none skips a frame.
    package func settled() async {
        await MetalSetup.shared.settled()
        await PictureJobs.shared.settled()
        guard manual else { return }
        for s in ticking + onDemand { await s.framesSettled() }
    }

    package var isSettled: Bool {
        MetalSetup.shared.isSettled && PictureJobs.shared.isSettled
            && (!manual || (ticking + onDemand).allSatisfy { $0.metal?.isSettled != false })
    }

    /// Frames from the display from here on (`clock:display`), or from
    /// `frame` steps (`clock:manual`).
    package func use(manual: Bool) {
        guard manual != self.manual else { return }
        let surfaces = ticking
        for s in surfaces { stop(s) }
        self.manual = manual
        if manual {
            manualTime = HostClock.seconds(HostClock.now())
            manualUsesUptime = true
        }
        SyntheticSource.followsTime = !manual
        for s in surfaces {
            start(s)
            s.clockChanged()
        }
        for s in onDemand { s.clockChanged() }
    }
}

/// A surface's display link. AppKit's (macOS 14) follows the screen the view
/// is on, calls on the main thread, and skips refreshes the main thread was
/// too busy for.
@MainActor
final class FrameLink: NSObject {
    private var link: CADisplayLink?
    private weak var surface: DrawingSurface?

    init(view: DrawingSurface) {
        surface = view
        super.init()
        let link = view.displayLink(target: self, selector: #selector(fire(_:)))
        if let rate = view.frameRate {
            var range = CAFrameRateRange()
            (range.minimum, range.maximum) = (rate / 2, rate)
            link.preferredFrameRateRange = range
        }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc func fire(_ link: CADisplayLink) {
        guard let surface else { stop(); return }
        // The frame is drawn for when it will be on the screen, not for
        // now: the refresh it targets, plus how far behind their targets
        // its last frames reached the glass (Metal's presented times). Its
        // sources read the sound heard then, and its shaders' time and dt
        // count in the same refreshes.
        surface.tick(at: link.targetTimestamp + surface.presentLag, link: (link.timestamp, link.targetTimestamp))
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}
