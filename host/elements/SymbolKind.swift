import AppKit

// Even a nil description lets AppKit supply a name such as "trash".
// Only the button title or the image's explicit label should be spoken.
@MainActor
func symbolImage(_ name: String) -> NSImage? {
    let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    icon?.accessibilityDescription = ""
    return icon
}

// AppKit exposes the cell as AXImage. Exposing its parent too produces
// a second, AXUnknown element with the same name. Keep both labels current
// after symbol replacement and expose just the image.
private extension NSImageView {
    func describeSymbol(_ text: String) {
        let label = text.isEmpty ? nil : text
        setAccessibilityLabel(label)
        if cell == nil { setAccessibilityRole(.image) }
        setAccessibilityElement(cell == nil && label != nil)
        cell?.setAccessibilityLabel(label)
        cell?.setAccessibilityElement(label != nil)
    }
}

@MainActor
final class SymbolKind: ElementHandler, ElementKind {
    static let names = ["ui-image"]

    func make(_ n: Node) -> NSView? {
        let image = NSImageView()
        image.symbolConfiguration = NSImage.SymbolConfiguration(textStyle: .body, scale: .medium)
        image.contentTintColor = Host.color("label")
        image.describeSymbol("")
        return image
    }

    func isPaintOnly(_ attr: String) -> Bool {
        switch attr {
        case "label", "color": return true
        default: return false
        }
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let image = n.view as? NSImageView else { return false }
        switch name {
        case "color":
            image.contentTintColor = Host.color(value ?? "label")
        case "symbol":
            image.image = value.flatMap { symbolImage($0) }
            image.describeSymbol(n.attrs["label"] ?? "")
        case "label":
            image.describeSymbol(value ?? "")
        case "text-style", "scale":
            image.symbolConfiguration = NSImage.SymbolConfiguration(
                textStyle: Host.textStyle(n.attrs["text-style"] ?? "body"),
                scale: Host.symbolScale(n.attrs["scale"] ?? "medium"))
        default: return false
        }
        return true
    }
}
