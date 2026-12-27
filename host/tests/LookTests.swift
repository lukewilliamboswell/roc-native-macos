import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// What AppKit draws for the designs of the system font and the colours of a symbol.
@MainActor
enum LookTests {
    private static let page = FontScope(outer: nil, word: "proportional")

    static let cases: [Case] = [
        Case("LookTests.aDesignKeepsTheSizeAndWeight") {
            let styles = ["large-title", "title1", "title2", "title3", "headline", "subheadline", "body", "callout", "footnote", "caption1", "caption2"]
            for style in styles {
                let usual = Host.font(["text-style": style], in: page)
                for design in ["rounded", "serif"] {
                    let font = Host.font(["text-style": style, "design": design], in: page)
                    try check(font.pointSize == usual.pointSize && font.fontName != usual.fontName, "\(design) \(style) is \(font.fontName) of \(font.pointSize) points, not \(usual.pointSize).")
                }
            }
            for weight in ["regular", "medium", "semibold", "bold", "heavy"] {
                let usual = heft(FontWords.font(size: 20, weight: weight, design: "proportional"))
                for design in ["rounded", "rounded-monospaced-digits", "serif", "serif-monospaced-digits"] {
                    let found = heft(FontWords.font(size: 20, weight: weight, design: design))
                    try check(abs(found - usual) < 0.01, "\(design) has the weight \(found) for \(weight), and the usual font \(usual).")
                }
            }
        },
        Case("LookTests.stillDigitsHaveOneWidth") {
            for (design, isStill) in [("proportional", false), ("monospaced-digits", true), ("rounded", false), ("rounded-monospaced-digits", true),
                                      ("serif", false), ("serif-monospaced-digits", true), ("monospaced", true)] {
                let font = FontWords.font(size: 48, weight: "standard", design: design)
                let widths = (0...9).map { NSAttributedString(string: "\($0)", attributes: [.font: font]).size().width }
                let spread = (widths.max() ?? 0) - (widths.min() ?? 0)
                try check(isStill ? spread < 0.01 : spread > 1, "The digits of \(design) differ by \(spread) points.")
            }
        },
        Case("LookTests.aSymbolTakesItsColoursFromTheAppearance") {
            // Black in light and white in dark, behind a colour that is the same in both.
            let ink = "adaptive:000000:ffffff", still = "adaptive:ff0000:ff0000"
            for (color, fixed) in [(ink, false), ("hierarchical:\(ink)", false), ("palette:\(still) \(ink)", true), ("palette:\(still) \(ink) \(ink)", true)] {
                try withSymbol(["color": color]) { image in
                    for (name, bright) in [(NSAppearance.Name.aqua, 0), (.darkAqua, 1), (.accessibilityHighContrastAqua, 0), (.accessibilityHighContrastDarkAqua, 1), (.aqua, 0)] {
                        image.appearance = NSAppearance(named: name)
                        let found = try inks(of: image)
                        try check(found.greys == [bright] && found.hasRed == fixed, "\(color) draws \(found) in \(name.rawValue).")
                    }
                }
            }
        },
        Case("LookTests.aSymbolChangesItsLook") {
            try withSymbol([:]) { image, host, node in
                let usual = try inks(of: image), size = image.intrinsicContentSize
                host.setAttr(node, "color", "hierarchical:adaptive:ff0000:ff0000")
                try check(try inks(of: image).hasRed, "A hierarchical symbol keeps the colour that it had.")
                host.setAttr(node, "color", "multicolor")
                try check(try inks(of: image).colours > 1, "The symbol does not have its own colours.")
                try check(image.intrinsicContentSize == size, "Colours changed the size of the symbol.")
                host.setAttr(node, "scale", "medium:heavy")
                try check(image.intrinsicContentSize != size, "A heavy symbol is as large as a regular one.")
                for name in ["scale", "color"] { host.setAttr(node, name, nil) }
                try check(try inks(of: image) == usual && image.intrinsicContentSize == size, "The symbol does not go back to its usual look.")
            }
        },
    ]

    private static func heft(_ font: NSFont) -> Double {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return (traits?[.weight] as? NSNumber)?.doubleValue ?? .nan
    }

    private static func withSymbol(_ words: [String: String], _ body: (NSImageView) throws -> Void) throws {
        try withSymbol(words) { image, _, _ in try body(image) }
    }

    private static func withSymbol(_ words: [String: String], _ body: (NSImageView, Host, Node) throws -> Void) throws {
        try AlertTests.withHost { host in
            var page = [0] + AlertTests.elem("ui-image", 1, in: 0) + AlertTests.attr("symbol", "person.crop.circle.badge.plus", at: 1)
            page += AlertTests.attr("text-style", "large-title", at: 1)
            for (name, word) in words.sorted(by: { $0.key < $1.key }) { page += AlertTests.attr(name, word, at: 1) }
            host.apply(page)
            let node = host.node(1)
            try body(try require(node.view as? NSImageView, "Missing symbol."), host, node)
        }
    }

    private struct Inks: Equatable { var greys: Set<Int> = [], hasRed = false, colours = 0 }

    /// The solid colours of a symbol: whether it has black (0) or white (1), and red.
    private static func inks(of image: NSImageView) throws -> Inks {
        image.frame = NSRect(x: 0, y: 0, width: 60, height: 60)
        let bitmap = try require(image.bitmapImageRepForCachingDisplay(in: image.bounds), "The symbol has no picture.")
        image.cacheDisplay(in: image.bounds, to: bitmap)
        var found = Inks(), counts: [[Int]: Int] = [:]
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.4 else { continue }
                counts[[color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 4).rounded()) }, default: 0] += 1
            }
        }
        for (color, count) in counts where count > 40 {
            found.colours += 1
            if color == [0, 0, 0] { found.greys.insert(0) } else if color == [4, 4, 4] { found.greys.insert(1) } else if color[0] >= 3, color[1] <= 1, color[2] <= 1 { found.hasRed = true }
        }
        return found
    }
}
