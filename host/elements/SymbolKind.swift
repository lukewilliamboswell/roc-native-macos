import AppKit
import HostCore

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
    /// As wide as nearly every symbol, for each text style and scale.
    private var columns: [String: Double] = [:]

    func make(_ n: Node) -> NSView? {
        let image = NSImageView()
        image.symbolConfiguration = NSImage.SymbolConfiguration(textStyle: .body, scale: .medium)
        image.contentTintColor = Host.color("label")
        image.describeSymbol("")
        return image
    }

    /// At the start of a row in a sidebar, symbols of different widths take one column,
    /// so that the titles after them begin at one edge.
    func layout(_ n: Node, _ item: LayoutItem) {
        guard case .leaf(let own) = item.content else { return }
        item.content = .leaf { [weak self, weak n] width in
            var answer = own(width)
            if let self, let n, beginsSidebarRow(n) { answer.width = max(answer.width, column(n)) }
            return answer
        }
    }

    private func column(_ n: Node) -> Double {
        let style = n.attrs["text-style"] ?? "body", scale = n.attrs["scale"] ?? "medium"
        let key = style + " " + scale
        if let known = columns[key] { return known }
        let configuration = NSImage.SymbolConfiguration(textStyle: Host.textStyle(style), scale: Host.symbolScale(scale))
        let usual = symbolImage("person.2")?.withSymbolConfiguration(configuration)
        let width = Double(usual?.alignmentRect.width.rounded(.up) ?? 0)
        columns[key] = width
        return width
    }

    private func beginsSidebarRow(_ symbol: Node) -> Bool {
        guard let host else { return false }
        var node = symbol
        while let parent = node.parent {
            if parent.name == "ui-popover", parent.popoverAnchor !== node { return false }
            if parent.view != nil {
                guard let item = symbol.item, parent.item?.children.first === item else { return false }
                let table = host.rowList(of: parent)?.0.table ?? host.rowOutline(of: parent)?.0.table
                return table?.effectiveStyle == .sourceList
            }
            node = parent
        }
        return false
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
