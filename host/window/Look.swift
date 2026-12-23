import AppKit
import HostCore
import HostDrawing

/// A line drawn around a surface.
enum Stroke {
    case none
    case solid(NSColor, Double)
    case dashed(NSColor, Double)
}

extension Host {
    // MARK: Look grammar (docs/architecture-views.adoc)

    /// A whole number of points.
    static func points(_ text: String, _ what: String) -> CGFloat {
        guard let n = UInt32(text) else { fatal("\(what) \(text) is not a whole number of points") }
        return CGFloat(Double(n))
    }

    /// `TOP LEADING BOTTOM TRAILING`.
    static func insets(_ text: String) -> NSEdgeInsets {
        let parts = text.split(separator: " ").map(String.init)
        guard parts.count == 4 else { fatal("padding \(text) is not four numbers") }
        return NSEdgeInsets(
            top: points(parts[0], "padding"), left: points(parts[1], "padding"),
            bottom: points(parts[2], "padding"), right: points(parts[3], "padding"))
    }

    static func textStyle(_ word: String) -> NSFont.TextStyle {
        switch word {
        case "large-title": return .largeTitle
        case "title1": return .title1
        case "title2": return .title2
        case "title3": return .title3
        case "headline": return .headline
        case "subheadline": return .subheadline
        case "body": return .body
        case "callout": return .callout
        case "footnote": return .footnote
        case "caption1": return .caption1
        case "caption2": return .caption2
        default: fatal("text style \(word) is not one of AppKit's")
        }
    }

    /// The font of a view that takes a control size as well as a text's look,
    /// in whichever order they arrive. A look that the app gives comes first.
    static func textFont(_ attrs: [String: String]) -> NSFont {
        guard let size = attrs["size"], !["text-style", "font-size", "weight", "design"].contains(where: { attrs[$0] != nil }) else { return font(attrs) }
        return .systemFont(ofSize: NSFont.systemFontSize(for: controlSize(size)))
    }

    /// The font a text's `text-style`, `font-size`, `weight` and `design`
    /// name. The style's own font when nothing overrides it; otherwise the
    /// system face at the style's (or the fixed) size, in the named weight
    /// (`standard` being the style's: bold for a headline, else regular).
    static func font(_ attrs: [String: String]) -> NSFont {
        let styleWord = attrs["text-style"] ?? "body"
        let base = NSFont.preferredFont(forTextStyle: textStyle(styleWord))
        let sizeWord = attrs["font-size"] ?? "standard"
        let size = sizeWord == "standard" ? base.pointSize : points(sizeWord, "font-size")
        if let packaged = attrs["font"] { return PackagedFonts.font(packaged, size: size) }
        let weightWord = attrs["weight"] ?? "standard"
        let design = attrs["design"] ?? "proportional"
        if weightWord == "standard" && design == "proportional" && sizeWord == "standard" { return base }
        let weight: NSFont.Weight
        switch weightWord {
        case "standard": weight = styleWord == "headline" ? .bold : .regular
        case "light": weight = .light
        case "regular": weight = .regular
        case "medium": weight = .medium
        case "semibold": weight = .semibold
        case "bold": weight = .bold
        case "heavy": weight = .heavy
        default: fatal("weight \(weightWord) is not in the grammar")
        }
        switch design {
        case "proportional": return .systemFont(ofSize: size, weight: weight)
        case "monospaced-digits": return .monospacedDigitSystemFont(ofSize: size, weight: weight)
        case "monospaced": return .monospacedSystemFont(ofSize: size, weight: weight)
        default: fatal("design \(design) is not proportional, monospaced-digits or monospaced")
        }
    }

    static func textAlignment(_ word: String) -> NSTextAlignment {
        switch word {
        case "natural": return .natural
        case "leading": return NSApp.userInterfaceLayoutDirection == .rightToLeft ? .right : .left
        case "center": return .center
        case "trailing": return NSApp.userInterfaceLayoutDirection == .rightToLeft ? .left : .right
        case "justified": return .justified
        default: fatal("text align \(word) is not in the grammar")
        }
    }

    func setOverflow(_ label: NSTextField, _ word: String) {
        var lines = 1
        switch word {
        case "clip": label.lineBreakMode = .byClipping
        case "truncate-head": label.lineBreakMode = .byTruncatingHead
        case "truncate-middle": label.lineBreakMode = .byTruncatingMiddle
        case "truncate-tail": label.lineBreakMode = .byTruncatingTail
        case "wrap": label.lineBreakMode = .byWordWrapping; lines = 0
        default:
            guard word.hasPrefix("wrap:"), let n = Int(word.dropFirst("wrap:".count)), n > 0 else { fatal("overflow \(word) is not in the grammar") }
            label.lineBreakMode = .byWordWrapping
            lines = n
        }
        label.maximumNumberOfLines = lines
        label.cell?.wraps = lines != 1
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = true
    }

    static func symbolScale(_ word: String) -> NSImage.SymbolScale {
        switch word {
        case "small": return .small
        case "medium": return .medium
        case "large": return .large
        default: fatal("symbol scale \(word) is not small, medium or large")
        }
    }

    static func controlSize(_ word: String) -> NSControl.ControlSize {
        switch word {
        case "mini": return .mini
        case "small": return .small
        case "regular": return .regular
        case "large": return .large
        default: fatal("control size \(word) is not mini, small, regular or large")
        }
    }

    static func color(_ word: String) -> NSColor { ColorWords.color(word) }

    /// `none`, `line:WIDTH:COLOUR` or `dashed:WIDTH:COLOUR`.
    static func stroke(_ word: String) -> Stroke {
        if word == "none" { return .none }
        let parts = word.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { fatal("border \(word) is not none, line:W:COLOUR or dashed:W:COLOUR") }
        let width = points(parts[1], "border width")
        switch parts[0] {
        case "line": return .solid(color(parts[2]), width)
        case "dashed": return .dashed(color(parts[2]), width)
        default: fatal("border \(word) is not none, line:W:COLOUR or dashed:W:COLOUR")
        }
    }
}
