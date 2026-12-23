import AppKit
import HostCore

/// `ui-box`: one child inside `insets`, over a rounded fill with a border.
/// It draws with `NSColor`s in `draw(_:)`, where AppKit has set the view's
/// appearance, so a semantic or adaptive colour follows light and dark mode.
@MainActor
class Surface: NSView {
    var fill: NSColor = .clear { didSet { needsDisplay = true } }
    var border: Stroke = .none {
        didSet {
            // Drawn from here on: the layer stops drawing its own fill.
            if case .dashed = border, let layer {
                layer.backgroundColor = nil
                layer.borderWidth = 0
                layer.cornerRadius = 0
            }
            needsDisplay = true
        }
    }
    var radius: Double = 8 { didSet { needsDisplay = true } }
    private(set) var child: NSView?
    private var pins: [NSLayoutConstraint] = []
    /// Top, leading, bottom, trailing. No admissible evidence identifies
    /// the macOS 15 library exporting the CGFloat descriptor that NSEdgeInsets needs.
    var insets: [Double] = [12, 12, 12, 12] {
        didSet { place() }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatal("Surface is not archived") }

    /// Hold `view` (or nothing) as the child.
    func hold(_ view: NSView?) {
        if child === view { return }
        child?.removeFromSuperview()
        child = view
        guard let view else { pins = []; return }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        place()
    }

    private func place() {
        NSLayoutConstraint.deactivate(pins)
        guard let view = child else { pins = []; return }
        pins = insetPins(for: view, in: self, insets)
        NSLayoutConstraint.activate(pins)
    }

    /// A fill and a solid border are the layer's own properties: no
    /// backing store to draw into, which at 100,000 boxes was 1.5 GB of
    /// Core Animation memory and most of the first frame's time. A dashed
    /// border is drawn (`draw(_:)`).
    override var wantsUpdateLayer: Bool {
        if case .dashed = border { return false }
        return true
    }

    override func updateLayer() {
        guard let layer else { return }
        var lineWidth: Double = 0
        var stroke = NSColor.clear
        if case let .solid(color, width) = border {
            lineWidth = width
            stroke = color
        }
        // As `draw(_:)` strokes a path inset by half the line: the outer
        // corner radius is the radius plus half the line.
        layer.cornerRadius = radius + lineWidth / 2
        layer.backgroundColor = fill.cgColor
        layer.borderWidth = lineWidth
        layer.borderColor = stroke.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var lineWidth: Double = 0
        switch border {
        case .none: break
        case let .solid(_, width), let .dashed(_, width): lineWidth = width
        }
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        // In a layer that holds only alpha, Core Graphics blends a fill that
        // shows nothing into each pixel, and that is slow.
        if fill.alphaComponent > 0 {
            fill.setFill()
            path.fill()
        }
        switch border {
        case .none:
            break
        case let .solid(color, width):
            path.lineWidth = width
            color.setStroke()
            path.stroke()
        case let .dashed(color, width):
            path.lineWidth = width
            path.setLineDash([6, 4], count: 2, phase: 0)
            color.setStroke()
            path.stroke()
        }
    }
}

@MainActor
final class BoxKind: ElementHandler, ElementKind {
    static let names = ["ui-box"]

    func make(_ n: Node) -> NSView? {
        return Surface()
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "fill", "border", "radius": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let surface = n.view as? Surface else { return false }
        guard let host else { return false }
        return host.applyBox(surface, name, value)
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let box = n.view as? Surface else { return }
        box.hold(n.children.first { $0.layoutName != nil }.flatMap(host.shownView))
        if host.framedViews.contains(ObjectIdentifier(box)), let parent = n.parent { host.markChildren(parent) }
    }
}

extension Host {
    func applyBox(_ surface: Surface, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "fill":
            surface.fill = Host.color(value ?? "clear")
        case "border":
            surface.border = Host.stroke(value ?? "none")
        case "radius":
            surface.radius = Host.points(value ?? "0", name)
        case "padding":
            let e = Host.insets(value ?? "0 0 0 0")
            surface.insets = [e.top, e.left, e.bottom, e.right]
        default: return false
        }
        return true
    }
}
