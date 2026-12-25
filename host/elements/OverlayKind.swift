import AppKit
import HostDrawing
import HostCore

@MainActor
final class OverlayKind: ElementHandler, ElementKind {
    static let names = ["ui-overlay"]

    func make(_ n: Node) -> NSView? {
        return Overlay()
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        switch name {
        case "horizontal", "vertical", "padding", "sized-by":
            n.item?.content = .container(LayoutOverlay(n.attrs))
            host?.sizeChanged(n)
        default: return false
        }
        return true
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.content = .container(LayoutOverlay(n.attrs)) }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let overlay = n.view as? Overlay else { return }
        let kids = n.children.filter(\.isLayoutSlot)
        let back = kids.first.flatMap(host.layoutChild), front = kids.dropFirst().first.flatMap(host.layoutChild)
        overlay.hold(back?.view, front?.view)
        // Without a back view, an empty item keeps the front in its place.
        n.item?.hold((back == nil && front == nil) ? [] : [back?.item ?? LayoutItem(.leaf { _ in LayoutAnswer() }), front?.item].compactMap { $0 })
    }
}

/// `ui-overlay`: a background filling the view and sizing it, and a
/// foreground over it, inside `padding`, placed by `horizontal` and
/// `vertical`. The foreground is drawn by its own views, above the
/// background's layer, so it never enters a surface's history.
@MainActor
final class Overlay: NSView {
    private(set) var back: NSView?
    private(set) var front: NSView?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    override func accessibilityLabel() -> String? { (menu as? LocalMenu)?.contents?() ?? super.accessibilityLabel() }

    required init?(coder: NSCoder) { fatal("Overlay is not archived") }

    nonisolated override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let surface = hit as? DrawingSurface, surface === front, surface.letsPointerThrough?() == true else { return hit }
        return back?.hitTest(convert(point, from: superview)) ?? hit
    }

    /// Hold `background` and `foreground` (either may be nil).
    func hold(_ background: NSView?, _ foreground: NSView?) {
        if back === background, front === foreground { return }
        for old in [back, front] where old !== background && old !== foreground { old?.removeFromSuperview() }
        back = background
        front = foreground
        for v in [background, foreground].compactMap({ $0 }) {
            if v.superview !== self { addSubview(v) }
        }
        // The foreground above the background.
        if let background, let foreground { addSubview(foreground, positioned: .above, relativeTo: background) }
    }
}

extension LayoutOverlay {
    @MainActor
    init(_ attrs: [String: String]) {
        self.init(insets: LayoutInsets(attrs["padding"], usual: "16 16 16 16"))
        switch attrs["sized-by"] ?? "background" {
        case "background": break
        case "foreground": sizedByFront = true
        case let word: fatal("overlay sized-by \(word) is not background or foreground")
        }
        switch attrs["horizontal"] ?? "fill" {
        case "leading": across = .start
        case "center": across = .center
        case "trailing": across = .end
        case "fill": across = .fill
        case let word: fatal("overlay horizontal \(word) is not leading, center, trailing or fill")
        }
        switch attrs["vertical"] ?? "bottom" {
        case "top": down = .start
        case "center": down = .center
        case "bottom": down = .end
        case "fill": down = .fill
        case let word: fatal("overlay vertical \(word) is not top, center, bottom or fill")
        }
    }
}
