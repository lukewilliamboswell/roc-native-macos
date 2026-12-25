import AppKit
import HostCore

/// A row whose selection has the colour that the app gave the list. AppKit draws the
/// shape, which differs between the styles and between neighbours that are selected
/// too. Only its accent colour is replaced, so a list without the keyboard focus and
/// one in an inactive window keep AppKit's grey.
@MainActor
final class TintedRowView: NSTableRowView {
    private let tint: NSColor

    init(tint: NSColor) {
        self.tint = tint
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
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isEmphasized, let context = NSGraphicsContext.current else { return super.drawSelection(in: dirtyRect) }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        super.drawSelection(in: dirtyRect)
        let contrast: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 7 : 4.5
        context.compositingOperation = .sourceIn
        context.cgContext.setFillColor(Self.shade(of: tint, in: effectiveAppearance, contrast: contrast).cgColor)
        context.cgContext.fill(bounds)
        context.cgContext.endTransparencyLayer()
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
