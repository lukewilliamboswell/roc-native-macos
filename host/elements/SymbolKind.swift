import AppKit
import HostCore
import HostDrawing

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
    /// As wide as nearly every symbol, for each text style, scale and weight.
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
        let key = (n.attrs["text-style"] ?? "body") + " " + (n.attrs["scale"] ?? "medium")
        if let known = columns[key] { return known }
        let usual = symbolImage("person.2")?.withSymbolConfiguration(Self.shape(n.attrs))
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
                let table: NSTableView? = host.rowList(of: parent)?.0.table ?? host.rowOutline(of: parent)?.0.table
                return (table as? any RowTable)?.isSidebar == true
            }
            node = parent
        }
        return false
    }

    /// The two words of `scale`, of which the weight can be missing.
    private static func scaleAndWeight(_ attrs: [String: String]) -> (NSImage.SymbolScale, String?) {
        let word = attrs["scale"] ?? "medium"
        guard let colon = word.firstIndex(of: ":") else { return (Host.symbolScale(word), nil) }
        return (Host.symbolScale(String(word[..<colon])), String(word[word.index(after: colon)...]))
    }

    /// What the app says about the look of a symbol beyond one colour and a scale, for a dump.
    static func dump(_ attrs: [String: String]) -> String {
        (layers(attrs).map { " :color \(SpecSteps.atom($0))" } ?? "") + (scaleAndWeight(attrs).1.map { " :weight \($0)" } ?? "")
    }

    /// What decides the size of a symbol. AppKit takes a weight only with a size
    /// in points, so a weight of its own comes with that of the text style.
    private static func shape(_ attrs: [String: String]) -> NSImage.SymbolConfiguration {
        let style = Host.textStyle(attrs["text-style"] ?? "body"), (scale, weight) = scaleAndWeight(attrs)
        guard let weight else { return NSImage.SymbolConfiguration(textStyle: style, scale: scale) }
        return NSImage.SymbolConfiguration(pointSize: NSFont.preferredFont(forTextStyle: style).pointSize, weight: FontWords.weight(weight), scale: scale)
    }

    /// The word for the colours of a symbol that has more than the tint of its view.
    private static func layers(_ attrs: [String: String]) -> String? {
        attrs["color"].flatMap { $0 == "multicolor" || $0.hasPrefix("hierarchical:") || $0.hasPrefix("palette:") ? $0 : nil }
    }

    /// The shape with the colours of the layers, which resolve as they are drawn, so
    /// they follow the appearance as a tint does.
    private static func look(_ attrs: [String: String]) -> NSImage.SymbolConfiguration {
        let shape = shape(attrs)
        guard let word = layers(attrs) else { return shape }
        guard let colon = word.firstIndex(of: ":") else { return shape.applying(.preferringMulticolor()) }
        let colors = word[word.index(after: colon)...].split(separator: " ").map { Host.color(String($0)) }
        guard word.hasPrefix("hierarchical:") else { return shape.applying(NSImage.SymbolConfiguration(paletteColors: colors)) }
        guard let color = colors.first, colors.count == 1 else { fatal("symbol colour \(word) does not have one colour") }
        return shape.applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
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
            let layered = Self.layers(n.attrs) != nil
            // Only a symbol with colours for its layers has no tint.
            if layered || image.contentTintColor == nil { image.symbolConfiguration = Self.look(n.attrs) }
            image.contentTintColor = layered ? nil : Host.color(value ?? "label")
        case "symbol":
            image.image = value.flatMap { symbolImage($0) }
            image.describeSymbol(n.attrs["label"] ?? "")
        case "label":
            image.describeSymbol(value ?? "")
        case "text-style", "scale":
            image.symbolConfiguration = Self.look(n.attrs)
        default: return false
        }
        return true
    }
}
