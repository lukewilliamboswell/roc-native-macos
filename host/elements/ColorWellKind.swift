import AppKit
import HostCore
import HostDrawing

/// Driven runs set the colour through the action without showing native pickers.
@MainActor
final class InputColorWell: NSColorWell {
    var driven = false

    override func activate(_ exclusive: Bool) {
        if !driven { super.activate(exclusive) }
    }

    // Space belongs to the well. Other keys still traverse AppKit's
    // responder chain during a spec.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 {
            if driven { return }
            retainNativeKey(event)
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if !driven || event.keyCode != 49 { super.keyUp(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if !driven { super.mouseDown(with: event) }
    }

    override func performClick(_ sender: Any?) {
        if !driven { super.performClick(sender) }
    }
}

@MainActor
final class ColorWellKind: ElementHandler, ElementKind {
    static let names = ["ui-color-well"]

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let well = InputColorWell(frame: .zero)
        well.driven = host.specSteps != nil
        well.supportsAlpha = false
        well.isContinuous = true
        well.target = self
        well.action = #selector(colorChanged(_:))
        return well
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "value": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let well = n.view as? NSColorWell else { return false }
        switch name {
        case "value":
            if Host.colorWellText(well.color) != value {
                well.color = host.colorWellValue(n)
            }
        case "style":
            switch value ?? "standard" {
            case "standard": well.colorWellStyle = .default
            case "minimal": well.colorWellStyle = .minimal
            case "expanded": well.colorWellStyle = .expanded
            case let other: fatal("colour well style \(other) is not standard, minimal or expanded")
            }
        case "size":
            host.applyControlSize(well, value)
        case "enabled":
            host.applyControlEnabled(well, n, value)
        case "label":
            host.applyControlLabel(well, value)
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        // Deactivating any well makes AppKit build the shared colour panel.
        if let well = n.view as? NSColorWell, well.isActive { well.deactivate() }
        guard let control = n.view as? NSControl else { return }
        control.target = nil
        control.action = nil
    }

    @objc func colorChanged(_ sender: NSColorWell) {
        guard let host else { return }
        guard let node = host.byView[ObjectIdentifier(sender)] else { return }
        let chosen = Host.colorWellText(sender.color)
        sender.color = host.colorWellValue(node)
        if let chosen { host.dispatch("change", at: node, text: chosen) }
    }
}

extension Host {
    /// Quantize only after converting to sRGB, including wide-gamut colours.
    static func colorWellText(_ color: NSColor) -> String? {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        guard components.allSatisfy(\.isFinite) else { return nil }
        let bytes = components.map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "%02x%02x%02x", bytes[0], bytes[1], bytes[2])
    }

    fileprivate func colorWellValue(_ node: Node) -> NSColor {
        let word = node.attrs["value"] ?? ""
        guard let color = ColorWords.rgb(word) else { fatal("colour well value \(Host.quote(word)) must be six hexadecimal digits") }
        return color
    }
}
