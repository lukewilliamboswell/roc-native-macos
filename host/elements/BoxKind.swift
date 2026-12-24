import AppKit
import HostCore

/// `ui-box`: one child inside `insets`, over a rounded fill with a border.
/// It draws with `NSColor`s in `draw(_:)`, where AppKit has set the view's
/// appearance, so a semantic or adaptive colour follows light and dark mode.
@MainActor
class Surface: NSView {
    /// The fill when the app gives none.
    class var usualFill: NSColor { .controlBackgroundColor }
    lazy var fill: NSColor = type(of: self).usualFill { didSet { needsDisplay = true } }
    var border: Stroke = .none { didSet { lookChanged() } }
    /// The border when the app gives none.
    var usualBorder: Stroke { .none }
    /// What is drawn, which a drop zone changes while a file is over it.
    var shownFill: NSColor { fill }
    var shownBorder: Stroke { border }

    func lookChanged() {
        // Drawn from here on: the layer stops drawing its own fill.
        if case .dashed = shownBorder, let layer {
            layer.backgroundColor = nil
            layer.borderWidth = 0
            layer.cornerRadius = 0
        }
        needsDisplay = true
    }

    /// The radius when the app gives none.
    class var usualRadius: Double { 8 }
    lazy var radius: Double = type(of: self).usualRadius { didSet { needsDisplay = true } }
    private(set) var child: NSView?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    override func accessibilityLabel() -> String? { (menu as? LocalMenu)?.contents?() ?? super.accessibilityLabel() }

    required init?(coder: NSCoder) { fatal("Surface is not archived") }

    /// Hold `view` (or nothing) as the child.
    func hold(_ view: NSView?) {
        if child === view { return }
        child?.removeFromSuperview()
        child = view
        if let view { addSubview(view) }
    }

    nonisolated override var isFlipped: Bool { true }

    /// A fill and a solid border are the layer's own properties: no
    /// backing store to draw into, which at 100,000 boxes was 1.5 GB of
    /// Core Animation memory and most of the first frame's time. A dashed
    /// border is drawn (`draw(_:)`).
    override var wantsUpdateLayer: Bool {
        if case .dashed = shownBorder { return false }
        return true
    }

    override func updateLayer() {
        guard let layer else { return }
        var lineWidth: Double = 0
        var stroke = NSColor.clear
        if case let .solid(color, width) = shownBorder {
            lineWidth = width
            stroke = color
        }
        // As `draw(_:)` strokes a path inset by half the line: the outer
        // corner radius is the radius plus half the line.
        layer.cornerRadius = radius + lineWidth / 2
        layer.backgroundColor = shownFill.cgColor
        layer.borderWidth = lineWidth
        layer.borderColor = stroke.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        var lineWidth: Double = 0
        switch shownBorder {
        case .none: break
        case let .solid(_, width), let .dashed(_, width): lineWidth = width
        }
        let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        // In a layer that holds only alpha, Core Graphics blends a fill that
        // shows nothing into each pixel, and that is slow.
        if shownFill.alphaComponent > 0 {
            shownFill.setFill()
            path.fill()
        }
        switch shownBorder {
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
        if name == "padding" { host.setPadding(n) }
        return host.applyBox(surface, name, value)
    }

    func layout(_ n: Node, _ item: LayoutItem) {
        guard let host else { return }
        item.content = .container(LayoutFrameContainer(insets: host.boxInsets(n)))
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let box = n.view as? Surface else { return }
        host.holdOne(n, in: box.hold)
    }
}

extension Host {
    /// The one child of a box, a group box or a drop zone.
    func holdOne(_ n: Node, in hold: (NSView?) -> Void) {
        guard let item = n.item else { return }
        let child = n.children.first { $0.layoutName != nil }.flatMap(layoutChild)
        hold(child?.view)
        item.hold(child.map { [$0.item] } ?? [])
    }

    /// The padding that the app gives a box or a drop zone, or the usual one.
    func boxInsets(_ n: Node) -> LayoutInsets {
        LayoutInsets(n.attrs["padding"], usual: n.view is DropZoneView ? "16 16 16 16" : "12 12 12 12")
    }

    func setPadding(_ n: Node) {
        guard let item = n.item else { return }
        item.content = .container(LayoutFrameContainer(insets: boxInsets(n)))
        sizeChanged(n)
    }

    func applyBox(_ surface: Surface, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "fill":
            surface.fill = value.map { Host.color($0) } ?? type(of: surface).usualFill
        case "border":
            surface.border = value.map { Host.stroke($0) } ?? surface.usualBorder
        case "radius":
            surface.radius = value.map { Double(Host.points($0, name)) } ?? type(of: surface).usualRadius
        case "padding":
            break  // The layout rule has it (`setPadding`).
        default: return false
        }
        return true
    }
}
