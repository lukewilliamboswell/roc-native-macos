import AppKit

@MainActor
final class OverlayKind: ElementHandler, ElementKind {
    static let names = ["ui-overlay"]

    func make(_ n: Node) -> NSView? {
        return Overlay()
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let overlay = n.view as? Overlay else { return false }
        switch name {
        case "horizontal", "vertical", "padding":
            overlay.configure(n.attrs)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let overlay = n.view as? Overlay else { return }
        let kids = n.children.filter(\.isLayoutSlot)
        overlay.hold(kids.first.flatMap(host.shownView), kids.dropFirst().first.flatMap(host.shownView))
    }
}
