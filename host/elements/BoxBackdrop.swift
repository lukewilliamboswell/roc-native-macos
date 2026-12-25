import AppKit
import HostCore
import HostDrawing

/// A fill that a box's own layer can't draw.
enum BoxBacking {
    case material(WindowMaterial, NSVisualEffectView.BlendingMode)
    case gradient([NSColor], GradientDirection)
}

enum GradientDirection: String {
    case toBottom = "to-bottom", toTrailing = "to-trailing"
    case toBottomTrailing = "to-bottom-trailing", toTopTrailing = "to-top-trailing"

    /// Where the first and the last colour are, in a layer whose y goes up.
    func ends(mirrored: Bool) -> (CGPoint, CGPoint) {
        let (leading, trailing) = mirrored ? (1.0, 0.0) : (0.0, 1.0)
        return switch self {
        case .toBottom: (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0))
        case .toTrailing: (CGPoint(x: leading, y: 0.5), CGPoint(x: trailing, y: 0.5))
        case .toBottomTrailing: (CGPoint(x: leading, y: 1), CGPoint(x: trailing, y: 0))
        case .toTopTrailing: (CGPoint(x: leading, y: 0), CGPoint(x: trailing, y: 1))
        }
    }
}

struct BoxShadow {
    let color: NSColor
    let opacity: Double
    let blur: Double
    let across: Double
    let down: Double
}

/// What a box shows behind its child beyond a colour and one line around it: a
/// material, a gradient, a shadow, lines on single sides. Only a box that has one
/// of them has this view. It takes no click and says nothing to VoiceOver.
@MainActor
final class BoxBackdrop: NSView {
    struct Look {
        var backing: BoxBacking?
        var shadow: BoxShadow?
        /// Lines on single sides, or the dashes over a backing.
        var border: Stroke = .none
        /// The radius of the box's outline, and of the path that dashes follow.
        var radius = 0.0
        var pathRadius = 0.0
    }

    var look = Look() {
        didSet {
            updateMaterial()
            needsDisplay = true
        }
    }
    private(set) var effect: NSVisualEffectView?
    private var maskRadius = 0.0
    private var parts: [CALayer] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatal("BoxBackdrop is not archived") }

    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        effect?.frame = bounds
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    private var mirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }

    /// AppKit makes a material opaque with Reduce Transparency, and outlines it for
    /// increased contrast where it does so for its own.
    private func updateMaterial() {
        guard case let .material(material, blending) = look.backing else {
            effect?.removeFromSuperview()
            effect = nil
            return
        }
        let view = effect ?? NSVisualEffectView(frame: bounds)
        view.material = material.native
        view.blendingMode = blending
        view.state = .followsWindowActiveState
        if effect == nil {
            effect = view
            maskRadius = 0
            addSubview(view)
        }
    }

    override func updateLayer() {
        guard let layer else { return }
        DrawingSurface.withoutActions {
            for part in parts { part.removeFromSuperlayer() }
            parts = []
            guard bounds.width > 0, bounds.height > 0 else { return }
            let radius = Surface.fitting(look.radius, in: bounds)
            if let effect, maskRadius != radius {
                maskRadius = radius
                effect.maskImage = radius > 0 ? Self.mask(radius) : nil
            }
            if let shadow = look.shadow, let part = shade(shadow, radius) { parts.append(part) }
            if case let .gradient(colors, direction) = look.backing, let first = colors.first {
                let part = CAGradientLayer()
                part.frame = bounds
                part.cornerRadius = radius
                part.colors = (colors.count == 1 ? [first, first] : colors).map(\.cgColor)
                (part.startPoint, part.endPoint) = direction.ends(mirrored: mirrored)
                parts.append(part)
            }
            switch look.border {
            case .none, .solid: break
            case let .sides(colors, widths): parts.append(lines(colors, widths, radius))
            case let .dashed(color, width): parts.append(dashes(color.cgColor, width))
            }
            for part in parts { layer.addSublayer(part) }
        }
    }

    /// Straight lines along the edges, cut off by the rounded outline. They meet at a
    /// slant in a corner, so that two colours share it, and a translucent colour is as
    /// dark there as elsewhere.
    private func lines(_ colors: SideColors, _ widths: NSEdgeInsets, _ radius: Double) -> CALayer {
        let outline = CALayer()
        outline.frame = bounds
        outline.zPosition = 1
        if radius > 0 {
            outline.cornerRadius = radius
            outline.masksToBounds = true
        }
        let across = bounds.width, height = bounds.height
        switch colors {
        case let .all(color):
            // The lines at the sides end where those at the top and the bottom begin.
            let top = min(widths.top, height), bottom = min(widths.bottom, height - top), between = height - top - bottom
            let (left, right) = mirrored ? (widths.right, widths.left) : (widths.left, widths.right)
            for frame in [CGRect(x: 0, y: height - top, width: across, height: top), CGRect(x: 0, y: 0, width: across, height: bottom),
                          CGRect(x: 0, y: bottom, width: min(left, across), height: between),
                          CGRect(x: max(0, across - right), y: bottom, width: min(right, across), height: between)]
                where frame.size.width > 0 && frame.size.height > 0 {
                let line = CALayer()
                line.frame = frame
                line.backgroundColor = color.cgColor
                outline.addSublayer(line)
            }
        case .each:
            for (color, path) in colors.shapes(widths, in: bounds, mirrored: mirrored, flipped: false) {
                let line = CAShapeLayer()
                line.frame = bounds
                line.path = path.cgPath
                line.fillColor = color.cgColor
                line.contentsScale = window?.backingScaleFactor ?? 2
                outline.addSublayer(line)
            }
        }
        return outline
    }

    private func dashes(_ color: CGColor, _ width: Double) -> CALayer {
        let part = CAShapeLayer()
        part.frame = bounds
        part.zPosition = 1
        let rect = bounds.insetBy(dx: min(width, bounds.width) / 2, dy: min(width, bounds.height) / 2)
        let radius = Surface.fitting(look.pathRadius, in: rect)
        part.path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).cgPath
        part.fillColor = nil
        part.strokeColor = color
        part.lineWidth = width
        part.lineDashPattern = [NSNumber(value: 6), NSNumber(value: 4)]
        return part
    }

    // MARK: Shadows

    /// The shadow outside the box alone, so that it doesn't darken a fill that lets
    /// something through. It is one small picture whose middle is stretched, which all
    /// boxes with this shadow share.
    private func shade(_ shadow: BoxShadow, _ radius: Double) -> CALayer? {
        guard let color = shadow.color.usingColorSpace(.sRGB) else { return nil }
        let alpha = Double(color.alphaComponent) * shadow.opacity
        guard alpha > 0 else { return nil }
        let reach = shadow.blur + max(abs(shadow.across), abs(shadow.down)) + 2
        // So far in from an edge, a line along it looks the same everywhere.
        let corner = (reach + radius).rounded(.up)
        let least = 2 * corner + 1
        let (across, down) = (bounds.width > least, bounds.height > least)
        let size = CGSize(width: across ? least : bounds.width, height: down ? least : bounds.height)
        let key = ShadeKey(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: alpha, blur: shadow.blur, across: mirrored ? -shadow.across : shadow.across, down: shadow.down,
                           radius: radius, width: size.width, height: size.height, reach: reach, scale: Double(window?.backingScaleFactor ?? 2))
        guard let image = Self.picture(key) else { return nil }
        let part = CALayer()
        part.frame = bounds.insetBy(dx: -reach, dy: -reach)
        part.zPosition = -1
        part.contents = image
        part.contentsScale = key.scale
        let whole = CGSize(width: size.width + 2 * reach, height: size.height + 2 * reach)
        part.contentsCenter = CGRect(x: across ? (reach + corner) / whole.width : 0, y: down ? (reach + corner) / whole.height : 0,
                                     width: across ? 1 / whole.width : 1, height: down ? 1 / whole.height : 1)
        return part
    }

    private struct ShadeKey: Hashable {
        let red, green, blue, alpha: Double
        let blur, across, down, radius, width, height, reach, scale: Double
    }

    private static var pictures: [ShadeKey: CGImage] = [:]
    static let keptPictures = 32

    private static func picture(_ key: ShadeKey) -> CGImage? {
        if let image = pictures[key] { return image }
        let box = CGRect(x: key.reach, y: key.reach, width: key.width, height: key.height)
        let whole = CGRect(x: 0, y: 0, width: key.width + 2 * key.reach, height: key.height + 2 * key.reach)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: Int((whole.width * key.scale).rounded(.up)), height: Int((whole.height * key.scale).rounded(.up)),
                                bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        c.scaleBy(x: key.scale, y: key.scale)
        let outline = NSBezierPath(roundedRect: box, xRadius: key.radius, yRadius: key.radius)
        let outside = NSBezierPath(rect: whole)
        outside.append(outline)
        outside.windingRule = .evenOdd
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        outside.addClip()
        // The box itself lies beside the picture, so that its edge doesn't show in the
        // soft pixels of a corner. Core Graphics takes the offset and the blur in pixels.
        let aside = whole.width + 2 * key.reach
        let caster = NSBezierPath(roundedRect: box.offsetBy(dx: aside, dy: 0), xRadius: key.radius, yRadius: key.radius)
        c.setShadow(offset: CGSize(width: (key.across - aside) * key.scale, height: -key.down * key.scale), blur: key.blur * key.scale,
                    color: NSColor(srgbRed: key.red, green: key.green, blue: key.blue, alpha: key.alpha).cgColor)
        NSColor.black.setFill()
        caster.fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = c.makeImage() else { return nil }
        if pictures.count >= keptPictures { pictures = [:] }
        pictures[key] = image
        return image
    }

    static var pictureCount: Int { pictures.count }

    /// A rounded square whose middle AppKit stretches over the material.
    private static func mask(_ radius: Double) -> NSImage {
        let side = 2 * radius + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// The rounded area of a box that has a shadow.
@MainActor
final class BoxInside: NSView {
    var radius = 0.0 { didSet { if radius != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatal("BoxInside is not archived") }

    nonisolated override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.cornerRadius = Surface.fitting(radius, in: bounds) }

    override func setFrameSize(_ size: NSSize) {
        let shown = Surface.fitting(radius, in: bounds)
        super.setFrameSize(size)
        if Surface.fitting(radius, in: bounds) != shown { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
