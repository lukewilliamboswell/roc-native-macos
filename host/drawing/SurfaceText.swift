// A line of text in a scene (docs/architecture-media.adoc, "The scene on the wire").

import AppKit
import CoreText
import HostCore

/// The system faces that a look or a scene can name.
package enum FontWords {
    package static func weight(_ word: String) -> NSFont.Weight {
        switch word {
        case "light": return .light
        case "standard", "regular": return .regular
        case "medium": return .medium
        case "semibold": return .semibold
        case "bold": return .bold
        case "heavy": return .heavy
        default: fatal("weight \(word) is not in the grammar")
        }
    }

    package static func font(size: Double, weight: String, design: String) -> NSFont {
        let heft = Self.weight(weight)
        switch design {
        case "proportional": return .systemFont(ofSize: size, weight: heft)
        case "monospaced-digits": return .monospacedDigitSystemFont(ofSize: size, weight: heft)
        case "monospaced": return .monospacedSystemFont(ofSize: size, weight: heft)
        case "rounded": return designed(.rounded, .systemFont(ofSize: size, weight: heft))
        case "rounded-monospaced-digits": return designed(.rounded, .monospacedDigitSystemFont(ofSize: size, weight: heft))
        case "serif": return designed(.serif, .systemFont(ofSize: size, weight: heft))
        case "serif-monospaced-digits": return designed(.serif, .monospacedDigitSystemFont(ofSize: size, weight: heft))
        default: fatal("design \(design) is not in the grammar")
        }
    }

    /// `font` in another design, with its size, weight and digits, or `font`
    /// itself on a system without that design.
    private static func designed(_ design: NSFontDescriptor.SystemDesign, _ font: NSFont) -> NSFont {
        font.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: font.pointSize) } ?? font
    }
}

/// One `text` line of a scene. Its values never change, so any thread can draw it.
struct SceneText: Sendable {
    let text: String
    let x: Double
    let y: Double
    /// The most room that it may take, or nil for as much as it needs.
    let room: Double?
    let size: Double
    /// Words of `FontWords`. AppKit does not say that a font may go to another
    /// thread, so the thread that draws makes its own.
    let weight: String
    let design: String
    /// The part of its box that is at its place, as the scene names it, and as the
    /// parts of the box that are left of `x` and above `y`.
    let anchor: String
    let across: Double
    let down: Double
    let color: NSColor
    /// The colour as the scene names it.
    let word: String

    /// The points of a frame that it counts for.
    var points: Int { max(1, text.utf8.count) }

    /// Draw it in the fill colour of `c`, whose y goes down.
    func draw(in c: CGContext) {
        guard !text.isEmpty, let line = line() else { return }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        c.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x - width * across, ty: y - (ascent + descent) * down + ascent)
        CTLineDraw(line, c)
    }

    /// The text laid out, with an ellipsis in place of what has no room. Nil if
    /// there is no room for the ellipsis either.
    func line() -> CTLine? {
        let whole = laidOut(text)
        guard let room, CTLineGetTypographicBounds(whole, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(whole) > room else { return whole }
        return CTLineCreateTruncatedLine(whole, room, .end, laidOut("\u{2026}"))
    }

    private func laidOut(_ text: String) -> CTLine {
        let font = FontWords.font(size: size, weight: weight, design: design)
        let colour = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, colour: true]))
    }
}

extension Scene {
    /// The words of a `text` line, and the text after them. The text is what the
    /// app wrote, spaces and all. It can begin with an accent, which Swift would
    /// join to the space before it, so this counts bytes.
    static func parts(ofText line: String) -> (words: String, text: String) {
        var spaces = 0
        for at in line.utf8.indices where line.utf8[at] == 32 {
            spaces += 1
            if spaces == 9 { return (String(line[..<at]), String(line[line.utf8.index(after: at)...])) }
        }
        return (line, "")
    }

    /// Where the point of a text is on its box, as the parts to its left and above it.
    static func anchor(_ word: String) -> (Double, Double)? {
        switch word {
        case "top-left": return (0, 0)
        case "top": return (0.5, 0)
        case "top-right": return (1, 0)
        case "left": return (0, 0.5)
        case "center": return (0.5, 0.5)
        case "right": return (1, 0.5)
        case "bottom-left": return (0, 1)
        case "bottom": return (0.5, 1)
        case "bottom-right": return (1, 1)
        default: return nil
        }
    }
}
