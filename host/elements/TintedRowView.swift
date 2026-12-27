import AppKit
import HostCore

/// The shape behind a selected row or tile.
@MainActor
enum SelectionShape: Equatable {
    case automatic, square, pill, rounded(CGFloat)

    init(word: String?) {
        switch word ?? "automatic" {
        case "automatic": self = .automatic
        case "square": self = .square
        case "pill": self = .pill
        case let other where other.hasPrefix("rounded:"): self = .rounded(Host.points(String(other.dropFirst("rounded:".count)), "selection shape"))
        case let other: fatal("selection shape \(other) is not automatic, square, pill or rounded")
        }
    }

    /// The radius of the corners, or nil for the usual shape of the element.
    func radius(in size: NSSize) -> CGFloat? {
        let most = min(size.width, size.height) / 2
        return switch self {
        case .automatic: nil
        case .square: 0
        case .pill: min(most, 18)
        case .rounded(let radius): min(most, radius)
        }
    }
}

/// A row whose selection has the colour or the shape that the app gave the list, or that goes
/// with the background that it gave. AppKit draws the shape that is not the app's, which differs
/// between the styles and between neighbours that are selected too. Only the colour is replaced.
@MainActor
final class TintedRowView: NSTableRowView {
    /// Without the keyboard focus, or in an inactive window, a selection is a shade of what is
    /// behind it. AppKit's own is one grey, which stands out on a ground in a colour. The text on it
    /// has as much contrast as on AppKit's, or nearly so.
    static var quiet: NSColor {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? .unemphasizedSelectedContentBackgroundColor : .labelColor.withAlphaComponent(0.1)
    }

    private let tint: NSColor?, shape: SelectionShape, hasGround: Bool

    /// Lays the row out again once it is in sight.
    weak var pool: RowViewPool?

    init(tint: NSColor?, shape: SelectionShape, hasGround: Bool) {
        self.tint = tint
        self.shape = shape
        self.hasGround = hasGround
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatal("TintedRowView is not archived") }

    /// The line under a row begins at its text, and stops short of a selected neighbour. AppKit
    /// places it with the row, and does not do so again for a row view that draws its own selection.
    override var isNextRowSelected: Bool {
        didSet { if isNextRowSelected != oldValue { needsLayout = true } }
    }

    override func layout() {
        for cell in subviews { cell.layoutSubtreeIfNeeded() }
        super.layout()
        // AppKit gives the line no place in a row that it makes ahead of a scroll.
        if visibleRect.isEmpty, (superview as? any RowTable)?.hasRowLines == true { pool?.waitForSight(self) }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return super.drawSelection(in: dirtyRect) }
        let own = ownColor
        guard shape == .automatic else {
            (own ?? (isEmphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)).setFill()
            return ownShape.fill()
        }
        guard let own else { return super.drawSelection(in: dirtyRect) }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        super.drawSelection(in: dirtyRect)
        context.compositingOperation = .sourceIn
        context.cgContext.setFillColor(own.cgColor)
        context.cgContext.fill(bounds)
        context.cgContext.endTransparencyLayer()
    }

    /// The colour of the selection, or nil for AppKit's.
    private var ownColor: NSColor? {
        guard isEmphasized else { return tint != nil || hasGround ? Self.quiet : nil }
        let contrast: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 7 : 4.5
        return tint.map { Self.shade(of: $0, in: effectiveAppearance, contrast: contrast) }
    }

    /// As wide as AppKit's selection in the style of the list.
    private var ownShape: NSBezierPath {
        let style = (superview as? NSTableView)?.effectiveStyle
        let area = bounds.insetBy(dx: style == .inset || style == .sourceList ? 10 : 0, dy: 0)
        let radius = shape.radius(in: area.size) ?? 0
        return NSBezierPath(roundedRect: area, xRadius: radius, yRadius: radius)
    }

    /// The tint, or a darker one to which AppKit's white text has this contrast.
    static func shade(of tint: NSColor, in appearance: NSAppearance, contrast: CGFloat) -> NSColor {
        var parts: [CGFloat] = [0, 0, 0]
        appearance.performAsCurrentDrawingAppearance {
            guard let color = tint.usingColorSpace(.sRGB) else { fatal("A tint has no colour in sRGB") }
            parts = [color.redComponent, color.greenComponent, color.blueComponent]
        }
        // The lightest surface with this contrast to white, by WCAG 2.
        let most = 1.05 / contrast - 0.05
        let linear = parts.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        let scale = min(1, most / max(luminance, most))
        let shown = scale == 1 ? parts : linear.map { value in
            let part = value * scale
            return part <= 0.0031308 ? part * 12.92 : 1.055 * pow(part, 1 / 2.4) - 0.055
        }
        return NSColor(srgbRed: shown[0], green: shown[1], blue: shown[2], alpha: 1)
    }
}
