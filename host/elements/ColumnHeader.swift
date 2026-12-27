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
        // In a light window the strip is white, or a light grey if the window is not active, which is
        // made white. It vanishes when multiplied. In a dark one it is grey, so it is taken away to
        // black, the titles made as much brighter, and both added to the list.
        context.cgContext.setBlendMode(isDark ? .plusLighter : .multiply)
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        super.draw(dirtyRect)
        if isDark {
            context.cgContext.setBlendMode(.plusDarker)
            context.cgContext.setFillColor(NSColor(white: 1 - Self.strip, alpha: 1).cgColor)
            context.cgContext.fill(dirtyRect)
            context.cgContext.setBlendMode(.colorDodge)
            context.cgContext.setFillColor(NSColor(white: Self.strip, alpha: 1).cgColor)
            context.cgContext.fill(dirtyRect)
        } else {
            context.cgContext.setBlendMode(.colorDodge)
            context.cgContext.setFillColor(NSColor(white: 1 - Self.paper, alpha: 1).cgColor)
            context.cgContext.fill(dirtyRect)
        }
        context.cgContext.endTransparencyLayer()
    }

    /// No grey of AppKit's strip in a dark window is lighter than this.
    private static let strip: CGFloat = 0.28
    /// No grey of the strip in a light window is darker than this.
    private static let paper: CGFloat = 0.94
}
