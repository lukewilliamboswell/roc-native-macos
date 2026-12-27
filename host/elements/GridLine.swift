import AppKit
import HostCore

/// The lines of a list in a colour of the app's.
enum GridLine {
    /// The colour of a table that was given none, which is not `gridColor`.
    @MainActor static let usual = NSTableView().gridColor

    /// The app's colour, which gets stronger with Increase Contrast.
    static func color(_ tint: NSColor, on ground: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            guard NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else { return tint.resolved(in: appearance) }
            return color(tint, on: ground, in: appearance, contrast: 3)
        }
    }

    /// The tint as it looks on the ground, or a darker or lighter one with this contrast to it by
    /// WCAG 2. A ground that lets the window through counts as if it lay on the window's own.
    static func color(_ tint: NSColor, on ground: NSColor, in appearance: NSAppearance, contrast: CGFloat) -> NSColor {
        let below = parts(ground, over: parts(.windowBackgroundColor, over: [0, 0, 0], in: appearance), in: appearance)
        let own = parts(tint, over: below, in: appearance)
        let level = luminance(below) + 0.05
        // Black on a light ground, and white on a dark one, has the most contrast.
        let end: CGFloat = 1.05 / level > level / 0.05 ? 1 : 0
        func shade(_ share: CGFloat) -> [CGFloat] { own.map { $0 + (end - $0) * share } }
        func isStrong(_ shade: [CGFloat]) -> Bool {
            let other = luminance(shade) + 0.05
            return max(other, level) / min(other, level) >= contrast
        }
        let share = stride(from: 0, to: 1, by: 0.02).first { isStrong(shade($0)) } ?? 1
        let shown = shade(share)
        return NSColor(srgbRed: shown[0], green: shown[1], blue: shown[2], alpha: 1)
    }

    private static func parts(_ color: NSColor, over ground: [CGFloat], in appearance: NSAppearance) -> [CGFloat] {
        guard let shown = color.resolved(in: appearance).usingColorSpace(.sRGB) else { fatal("A colour has no parts in sRGB") }
        let alpha = shown.alphaComponent
        return zip([shown.redComponent, shown.greenComponent, shown.blueComponent], ground).map { $0 * alpha + $1 * (1 - alpha) }
    }

    private static func luminance(_ parts: [CGFloat]) -> CGFloat {
        let linear = parts.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}

extension NSColor {
    fileprivate func resolved(in appearance: NSAppearance) -> NSColor {
        var shown = self
        appearance.performAsCurrentDrawingAppearance { shown = usingColorSpace(.sRGB) ?? self }
        return shown
    }
}
