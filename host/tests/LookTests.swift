import AppKit
@testable import HostCore
@testable import HostDrawing
@testable import HostTestSupport
@testable import RocHost

/// What AppKit draws for the designs of the system font.
@MainActor
enum LookTests {
    static let cases: [Case] = [
        Case("LookTests.aDesignKeepsTheSizeAndWeight") {
            let styles = ["large-title", "title1", "title2", "title3", "headline", "subheadline", "body", "callout", "footnote", "caption1", "caption2"]
            for style in styles {
                let usual = Host.font(["text-style": style])
                for design in ["rounded", "serif"] {
                    let font = Host.font(["text-style": style, "design": design])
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
    ]

    private static func heft(_ font: NSFont) -> Double {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return (traits?[.weight] as? NSNumber)?.doubleValue ?? .nan
    }
}
