import AppKit
import HostObserve

/// What a drawing surface asks of the page that shows it.
@MainActor
package protocol SurfacePage: AnyObject {
    /// The capture tick a frame's own tick replaces while it draws.
    var observation: ObserveTick? { get set }
    /// Whether the page takes no more turns.
    var isRetired: Bool { get }
    /// Whether a spec drives the page.
    var isDriven: Bool { get }
    /// The movements on the page's surfaces that the app hears next.
    var movement: SurfaceMovement { get }
    func post(_ body: @escaping @MainActor @Sendable () -> Void)
    func markSurfaceAccessibility(_ surface: DrawingSurface)
    /// Record that a surface drew this many marks on the main thread.
    func countMarks(_ count: Int, drawnIn surface: DrawingSurface)
    /// The window's id in a capture, or 0.
    func observationID(of window: NSWindow?) -> Int64
    func isMinimized(_ window: NSWindow) -> Bool
}
