import AppKit
import HostCore

/// A native titled border with one inset child in the box's content view.
@MainActor
final class GroupBox: NSBox {
    private var child: NSView?

    init() {
        super.init(frame: .zero)
        boxType = .primary
        contentViewMargins = .zero
        contentView = FlippedView()
        setHeading("")
    }

    required init?(coder: NSCoder) { fatal("GroupBox is not archived") }

    func setHeading(_ text: String) {
        title = text
        titlePosition = text.isEmpty ? .noTitle : .atTop
        setAccessibilityLabel(text.isEmpty ? nil : text)
    }

    func hold(_ view: NSView?) {
        if child === view { return }
        child?.removeFromSuperview()
        child = view
        if let view { contentView?.addSubview(view) }
    }

    /// What the border and title take around the content.
    var chrome: LayoutInsets {
        let content = NSRect(x: 0, y: 0, width: 200, height: 200), probe = frame
        let was = autoresizesSubviews
        autoresizesSubviews = false
        defer { frame = probe; autoresizesSubviews = was }
        setFrameFromContentFrame(content)
        let outer = alignmentRect(forFrame: frame)
        return LayoutInsets(top: Double(outer.maxY - content.maxY), leading: Double(content.minX - outer.minX),
                            bottom: Double(content.minY - outer.minY), trailing: Double(outer.maxX - content.maxX))
    }
}

@MainActor
final class GroupBoxKind: ElementHandler, ElementKind {
    static let names = ["ui-group-box"]
    private static let titleFont = NSBox().titleFont

    func takesFont(_ n: Node) -> Bool { true }

    func applyFont(_ n: Node) {
        guard let host, let box = n.view as? GroupBox else { return }
        box.titleFont = host.fonts(of: n).font(Self.titleFont)
        applyRule(n)
    }

    func make(_ n: Node) -> NSView? {
        return GroupBox()
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let box = n.view as? GroupBox else { return false }
        switch name {
        case "title":
            box.setHeading(value ?? "")
            applyRule(n)
        case "padding":
            applyRule(n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host, let box = n.view as? GroupBox else { return }
        host.holdOne(n, in: box.hold)
    }

    func layout(_ n: Node, _ item: LayoutItem) { applyRule(n) }

    private func applyRule(_ n: Node) {
        guard let box = n.view as? GroupBox, let item = n.item else { return }
        item.content = .container(LayoutTitledContainer(chrome: box.chrome, padding: LayoutInsets(n.attrs["padding"], usual: "12 12 12 12")))
        host?.sizeChanged(n)
    }
}
