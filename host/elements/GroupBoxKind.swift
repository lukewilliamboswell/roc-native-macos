import AppKit
import HostCore

/// A native titled border with one inset child in the box's content view.
@MainActor
final class GroupBox: NSBox {
    private var child: NSView?
    private var pins: [NSLayoutConstraint] = []
    var insets: [Double] = [12, 12, 12, 12] {
        didSet { place() }
    }

    init() {
        super.init(frame: .zero)
        boxType = .primary
        contentViewMargins = .zero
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
        if let view, let contentView {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        place()
    }

    private func place() {
        NSLayoutConstraint.deactivate(pins)
        guard let child, let contentView else { pins = []; return }
        pins = insetPins(for: child, in: contentView, insets)
        NSLayoutConstraint.activate(pins)
    }
}

@MainActor
final class GroupBoxKind: ElementHandler, ElementKind {
    static let names = ["ui-group-box"]

    func make(_ n: Node) -> NSView? {
        return GroupBox()
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let box = n.view as? GroupBox else { return false }
        switch name {
        case "title":
            box.setHeading(value ?? "")
        case "padding":
            let e = Host.insets(value ?? "0 0 0 0")
            box.insets = [e.top, e.left, e.bottom, e.right]
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let box = n.view as? GroupBox else { return }
        box.hold(n.children.first { $0.layoutName != nil }.flatMap(host.shownView))
        if host.framedViews.contains(ObjectIdentifier(box)), let parent = n.parent { host.markChildren(parent) }
    }
}
