import AppKit
import HostCore

/// The header of a list to which the app gave a background. AppKit draws all of it, on a
/// strip that is nearly white, or nearly black in dark mode. Here the strip takes the
/// list's colour and the titles, the lines and the arrow of the sorting stay.
@MainActor
final class ColumnHeader: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        // The rows pass under the header, so a colour that lets them through stays AppKit's.
        guard let color = tableView?.backgroundColor, color.alphaComponent == 1, let context = NSGraphicsContext.current else {
            return super.draw(dirtyRect)
        }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }
        context.cgContext.setFillColor(color.cgColor)
        context.cgContext.fill(dirtyRect)
        context.cgContext.setBlendMode(isDark ? .screen : .multiply)
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        super.draw(dirtyRect)
        context.cgContext.endTransparencyLayer()
    }
}
