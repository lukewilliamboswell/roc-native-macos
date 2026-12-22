import AppKit
import HostCore

/// The colours a look or a scene can name.
package enum ColorWords {
    /// A semantic colour, `clear`, or `adaptive:RRGGBB:RRGGBB` (light, dark).
    package static func color(_ word: String) -> NSColor {
        switch word {
        case "label": return .labelColor
        case "secondary-label": return .secondaryLabelColor
        case "tertiary-label": return .tertiaryLabelColor
        case "quaternary-label": return .quaternaryLabelColor
        case "accent": return .controlAccentColor
        case "link": return .linkColor
        case "placeholder-text": return .placeholderTextColor
        case "separator": return .separatorColor
        case "window-background": return .windowBackgroundColor
        case "control-background": return .controlBackgroundColor
        case "under-page-background": return .underPageBackgroundColor
        case "text-background": return .textBackgroundColor
        case "selected-content-background": return .selectedContentBackgroundColor
        case "red": return .systemRed
        case "orange": return .systemOrange
        case "yellow": return .systemYellow
        case "green": return .systemGreen
        case "mint": return .systemMint
        case "teal": return .systemTeal
        case "cyan": return .systemCyan
        case "blue": return .systemBlue
        case "indigo": return .systemIndigo
        case "purple": return .systemPurple
        case "pink": return .systemPink
        case "brown": return .systemBrown
        case "gray": return .systemGray
        case "clear": return .clear
        default:
            let parts = word.split(separator: ":").map(String.init)
            guard parts.count == 3, parts[0] == "adaptive", let light = rgb(parts[1]), let dark = rgb(parts[2]) else {
                fatal("colour \(word) is not a semantic colour or adaptive:RRGGBB:RRGGBB")
            }
            return NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            }
        }
    }

    /// Six hexadecimal digits as an sRGB colour.
    package static func rgb(_ hex: String) -> NSColor? {
        guard hex.utf8.count == 6, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let value = UInt32(hex, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xff) / 255, green = Double((value >> 8) & 0xff) / 255, blue = Double(value & 0xff) / 255
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}
