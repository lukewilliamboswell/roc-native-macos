import AppKit
import HostCore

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

/// `ui-overlay`: a background filling the view and sizing it, and a
/// foreground over it, inside `padding`, placed by `horizontal` and
/// `vertical`. The foreground is drawn by its own views, above the
/// background's layer, so it never enters a surface's history.
@MainActor
final class Overlay: NSView {
    private(set) var back: NSView?
    private(set) var front: NSView?
    private var pins: [NSLayoutConstraint] = []
    private var horizontal = "fill"
    private var vertical = "bottom"
    private var insets: [Double] = [16, 16, 16, 16]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatal("Overlay is not archived") }

    override var isFlipped: Bool { true }

    func configure(_ attrs: [String: String]) {
        horizontal = attrs["horizontal"] ?? "fill"
        vertical = attrs["vertical"] ?? "bottom"
        if !["leading", "center", "trailing", "fill"].contains(horizontal) { fatal("overlay horizontal \(horizontal) is not leading, center, trailing or fill") }
        if !["top", "center", "bottom", "fill"].contains(vertical) { fatal("overlay vertical \(vertical) is not top, center, bottom or fill") }
        let e = Host.insets(attrs["padding"] ?? "16 16 16 16")
        insets = [Double(e.top), Double(e.left), Double(e.bottom), Double(e.right)]
        place()
    }

    /// Hold `background` and `foreground` (either may be nil).
    func hold(_ background: NSView?, _ foreground: NSView?) {
        if back === background, front === foreground { return }
        for old in [back, front] where old !== background && old !== foreground { old?.removeFromSuperview() }
        back = background
        front = foreground
        for v in [background, foreground].compactMap({ $0 }) {
            v.translatesAutoresizingMaskIntoConstraints = false
            if v.superview !== self { addSubview(v) }
        }
        // The foreground above the background.
        if let background, let foreground { addSubview(foreground, positioned: .above, relativeTo: background) }
        place()
    }

    private func place() {
        NSLayoutConstraint.deactivate(pins)
        pins = []
        if let back {
            pins += [
                back.topAnchor.constraint(equalTo: topAnchor),
                back.leadingAnchor.constraint(equalTo: leadingAnchor),
                back.trailingAnchor.constraint(equalTo: trailingAnchor),
                back.bottomAnchor.constraint(equalTo: bottomAnchor),
            ]
        }
        if let front {
            let top = front.topAnchor, bottom = bottomAnchor, lead = front.leadingAnchor, trail = trailingAnchor
            // Always inside the padding.
            pins += [
                top.constraint(greaterThanOrEqualTo: topAnchor, constant: insets[0]),
                lead.constraint(greaterThanOrEqualTo: leadingAnchor, constant: insets[1]),
                bottom.constraint(greaterThanOrEqualTo: front.bottomAnchor, constant: insets[2]),
                trail.constraint(greaterThanOrEqualTo: front.trailingAnchor, constant: insets[3]),
            ]
            switch horizontal {
            case "leading": pins.append(lead.constraint(equalTo: leadingAnchor, constant: insets[1]))
            case "trailing": pins.append(trail.constraint(equalTo: front.trailingAnchor, constant: insets[3]))
            case "center": pins.append(front.centerXAnchor.constraint(equalTo: centerXAnchor, constant: (insets[1] - insets[3]) / 2))
            default:
                pins.append(lead.constraint(equalTo: leadingAnchor, constant: insets[1]))
                pins.append(trail.constraint(equalTo: front.trailingAnchor, constant: insets[3]))
            }
            switch vertical {
            case "top": pins.append(top.constraint(equalTo: topAnchor, constant: insets[0]))
            case "bottom": pins.append(bottom.constraint(equalTo: front.bottomAnchor, constant: insets[2]))
            case "center": pins.append(front.centerYAnchor.constraint(equalTo: centerYAnchor, constant: (insets[0] - insets[2]) / 2))
            default:
                pins.append(top.constraint(equalTo: topAnchor, constant: insets[0]))
                pins.append(bottom.constraint(equalTo: front.bottomAnchor, constant: insets[2]))
            }
        }
        NSLayoutConstraint.activate(pins)
    }
}
