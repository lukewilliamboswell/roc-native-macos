import AppKit
import HostCore
import HostDrawing

/// A line drawn around a surface.
enum Stroke {
    case none
    case solid(NSColor, Double)
    case dashed(NSColor, Double)
    /// Straight lines along the edges, where left is leading.
    case sides(SideColors, NSEdgeInsets)
}

/// The colours of the lines along the edges of a box.
enum SideColors {
    case all(NSColor)
    case each(top: NSColor, leading: NSColor, bottom: NSColor, trailing: NSColor)
}

extension SideColors {
    /// The lines along the edges as shapes that meet at a slant in the corners. Sides of
    /// one colour are one shape, without a seam.
    func shapes(_ widths: NSEdgeInsets, in rect: NSRect, mirrored: Bool, flipped: Bool) -> [(color: NSColor, path: NSBezierPath)] {
        let above, below, left, right: NSColor
        switch self {
        case let .all(color): (above, below, left, right) = (color, color, color, color)
        case let .each(top, leading, bottom, trailing): (above, below, left, right) = (top, bottom, mirrored ? trailing : leading, mirrored ? leading : trailing)
        }
        let top = min(widths.top, rect.height), bottom = min(widths.bottom, rect.height - top)
        let start = min(mirrored ? widths.right : widths.left, rect.width), end = min(mirrored ? widths.left : widths.right, rect.width - start)
        func place(_ x: Double, _ down: Double) -> NSPoint { NSPoint(x: rect.minX + x, y: flipped ? rect.minY + down : rect.maxY - down) }
        // Clockwise from the top left.
        let outer = [place(0, 0), place(rect.width, 0), place(rect.width, rect.height), place(0, rect.height)]
        let inner = [place(start, top), place(rect.width - end, top), place(rect.width - end, rect.height - bottom), place(start, rect.height - bottom)]
        var shapes: [(color: NSColor, path: NSBezierPath)] = []
        for (side, (color, width)) in [(above, top), (right, end), (below, bottom), (left, start)].enumerated() where width > 0 {
            let next = (side + 1) % 4
            let path = shapes.first { $0.color == color }?.path ?? NSBezierPath()
            if path.isEmpty { shapes.append((color, path)) }
            path.move(to: outer[side])
            for point in [outer[next], inner[next], inner[side]] { path.line(to: point) }
            path.close()
        }
        return shapes
    }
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
    static func textFont(_ attrs: [String: String], in fonts: FontScope) -> NSFont {
        guard let size = attrs["size"], !["text-style", "font-size", "weight", "design"].contains(where: { attrs[$0] != nil }) else { return font(attrs, in: fonts) }
        return fonts.font(.systemFont(ofSize: NSFont.systemFontSize(for: controlSize(size))))
    }

    /// The font a text's `text-style`, `font-size`, `weight` and `design`
    /// name. The style's own font when nothing overrides it; otherwise the
    /// system face at the style's (or the fixed) size, in the named weight
    /// (`standard` being the style's: bold for a headline, else regular).
    static func font(_ attrs: [String: String], in fonts: FontScope) -> NSFont {
        let styleWord = attrs["text-style"] ?? "body"
        let base = NSFont.preferredFont(forTextStyle: textStyle(styleWord))
        let sizeWord = attrs["font-size"] ?? "standard"
        let size = sizeWord == "standard" ? base.pointSize : points(sizeWord, "font-size")
        if let packaged = attrs["font"] { return PackagedFonts.font(packaged, size: size) }
        let weightWord = attrs["weight"] ?? "standard"
        let design = fonts.design(attrs["design"])
        if weightWord == "standard" && design == "proportional" && sizeWord == "standard" { return base }
        let weight = weightWord == "standard" && styleWord == "headline" ? "bold" : weightWord
        return FontWords.font(size: size, weight: weight, design: design)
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

    /// The colour that the app gives a control, or nil for AppKit's own.
    static func tint(_ word: String?) -> NSColor? {
        guard let word, word != "standard" else { return nil }
        return color(word)
    }

    /// The fills of a box that are no colour, or nil for a colour.
    static func backing(_ word: String) -> BoxBacking? {
        if word.hasPrefix("gradient:") {
            let parts = word.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let direction = GradientDirection(rawValue: parts[1]) else {
                fatal("fill \(word) is not gradient:DIRECTION:COLOUR,COLOUR")
            }
            return .gradient(parts[2].split(separator: ",").map { color(String($0)) }, direction)
        }
        let blending: NSVisualEffectView.BlendingMode
        if word.hasPrefix("material:") { blending = .withinWindow }
        else if word.hasPrefix("material-behind-window:") { blending = .behindWindow }
        else { return nil }
        guard let name = word.split(separator: ":").last, let material = WindowMaterial(rawValue: String(name)) else {
            fatal("fill \(word) names no material")
        }
        return .material(material, blending)
    }

    /// `none`, or `drop:BLUR ACROSS DOWN OPACITY:COLOUR`.
    static func shadow(_ word: String) -> BoxShadow? {
        if word == "none" { return nil }
        let parts = word.split(separator: ":", maxSplits: 2).map(String.init)
        let numbers = parts.count == 3 ? parts[1].split(separator: " ").compactMap { Double(String($0)) } : []
        guard numbers.count == 4, parts[0] == "drop" else { fatal("shadow \(word) is not none or drop:BLUR ACROSS DOWN OPACITY:COLOUR") }
        return BoxShadow(color: color(parts[2]), opacity: fraction(parts[1].split(separator: " ").last.map(String.init) ?? ""),
                         blur: min(numbers[0], 100), across: max(-100, min(numbers[1], 100)), down: max(-100, min(numbers[2], 100)))
    }

    /// A number held to 0 to 1, where NaN is 0.
    static func fraction(_ word: String) -> Double {
        guard let value = Double(word) else { fatal("\(word) is not a number") }
        return value > 0 ? min(value, 1) : 0
    }

    /// `none`, `line:WIDTH:COLOUR`, `dashed:WIDTH:COLOUR` or `sides:TOP LEADING BOTTOM TRAILING:COLOUR`.
    static func stroke(_ word: String) -> Stroke {
        if word == "none" { return .none }
        let parts = word.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { fatal("border \(word) is not none, line:W:COLOUR, dashed:W:COLOUR or sides:T L B T:COLOURS") }
        if parts[0] == "sides" { return .sides(sideColors(parts[2]), insets(parts[1])) }
        let width = points(parts[1], "border width")
        switch parts[0] {
        case "line": return .solid(color(parts[2]), width)
        case "dashed": return .dashed(color(parts[2]), width)
        default: fatal("border \(word) is not none, line:W:COLOUR, dashed:W:COLOUR or sides:T L B T:COLOURS")
        }
    }

    /// `COLOUR` for all sides, or `TOP,LEADING,BOTTOM,TRAILING`.
    private static func sideColors(_ text: String) -> SideColors {
        let colors = text.split(separator: ",").map { color(String($0)) }
        switch colors.count {
        case 1: return .all(colors[0])
        case 4: return .each(top: colors[0], leading: colors[1], bottom: colors[2], trailing: colors[3])
        default: fatal("the sides of a border have \(colors.count) colours, not one or four")
        }
    }
}
