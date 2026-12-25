import AppKit

@MainActor
final class DisclosureKind: ElementHandler, ElementKind {
    static let names = ["ui-disclosure"]

    func make(_ n: Node) -> NSView? {
        let triangle = InputButton(title: "", target: self, action: #selector(toggled(_:)))
        triangle.setButtonType(.pushOnPushOff)
        triangle.bezelStyle = .disclosure
        return triangle
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "tint": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let button = n.view as? NSButton else { return false }
        switch name {
        case "checked":
            host.setChecked(button, value, mixed: false)
            // TODO(appkit-disclosure-expanded)
            button.cell?.setAccessibilityExpanded(button.state == .on)
        case "label": host.applyControlLabel(button, value)
        case "tint": tint(button, Host.tint(value))
        default: return host.applyButton(button, n, name, value)
        }
        return true
    }

    /// The first colour gives the triangle a cell that can draw it, as a face does for a button.
    /// It arrives in the batch that makes the triangle, before AppKit decides at the first layout who draws it.
    private func tint(_ button: NSButton, _ color: NSColor?) {
        if let cell = button.cell as? TintedTriangleCell {
            cell.tint = color
            return button.needsDisplay = true
        }
        guard let color, let old = button.cell as? NSButtonCell else { return }
        let new = TintedTriangleCell(textCell: "")
        new.setButtonType(.pushOnPushOff)
        new.bezelStyle = .disclosure
        new.state = old.state
        new.setAccessibilityExpanded(old.isAccessibilityExpanded())
        new.tint = color
        button.replace(old, with: new)
    }

    func detach(_ n: Node) {
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func toggled(_ sender: NSButton) {
        guard let host, let n = host.byView[ObjectIdentifier(sender)] else { return }
        host.flip(n)
    }
}

/// AppKit's triangle in a colour. AppKit draws it, so its shape, its size and the way it points
/// are the same, and the colour takes the place of AppKit's greys.
final class TintedTriangleCell: NSButtonCell {
    var tint: NSColor?

    override func drawBezel(withFrame frame: NSRect, in view: NSView) {
        guard let tint, let context = NSGraphicsContext.current?.cgContext else { return super.drawBezel(withFrame: frame, in: view) }
        context.saveGState()
        defer { context.restoreGState() }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        super.drawBezel(withFrame: frame, in: view)
        context.setBlendMode(.sourceIn)
        context.setFillColor(shown(tint, in: view.effectiveAppearance).cgColor)
        context.fill(frame)
    }

    /// Darker while it is held in a light window and lighter in a dark one, as AppKit's own is, or
    /// the other way for a colour that has no room left. Faded while it can't be used.
    func shown(_ tint: NSColor, in appearance: NSAppearance) -> NSColor {
        guard isEnabled else { return tint.withAlphaComponent(tint.alphaComponent * ButtonFace.disabledOpacity) }
        guard isHighlighted, let tint = tint.usingColorSpace(.sRGB) else { return tint }
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, light = ButtonFace.luminance(tint)
        let goesLighter = isDark ? light < 0.7 : light < 0.05
        return tint.blended(withFraction: 0.35, of: goesLighter ? .white : .black) ?? tint
    }
}
