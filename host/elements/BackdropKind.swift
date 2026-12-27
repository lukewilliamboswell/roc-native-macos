import AppKit
import HostCore

/// What a window shows behind its title bar, toolbar, page and status bar. It
/// fills the window or its content pane, whatever size the content has, and is
/// only there to be seen.
@MainActor
final class BackdropView: RegionView {
    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        setAccessibilityHidden(true)
    }

    required init?(coder: NSCoder) { fatal("BackdropView is not archived") }

    /// Below the page, and above the material of the window.
    func stand(behind page: NSView, in holder: NSView) {
        frame = holder.bounds
        holder.addSubview(self, positioned: .below, relativeTo: page)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func accessibilityChildren() -> [Any]? { [] }

    override func place() {
        guard let item, bounds.width > 0, bounds.height > 0 else { return }
        item.place(in: bounds.size, of: self)
    }
}

@MainActor
final class BackdropKind: ElementHandler, ElementKind {
    static let names = ["ui-backdrop"]

    func mount(_ n: Node) {
        guard let host else { return }
        guard let window = n.parent, window.name == "ui-window", window.parent === host.root || window.parent?.name == "ui-windows",
              window.children.count(where: { $0.name == "ui-backdrop" }) == 1 else {
            fatal("a backdrop must be the only one of a Ui.window")
        }
    }

    func make(_ n: Node) -> NSView? {
        host?.markChildren(n)
        return BackdropView()
    }

    /// The window gives it its size, and it has none of its own.
    func layout(_ n: Node, _ item: LayoutItem) { item.hidden = true }

    func refresh(_ n: Node) {
        guard let host, n.parent != nil, let view = n.view as? BackdropView else { return }
        let children = n.children.compactMap(host.layoutChild)
        guard children.count <= 1 else { fatal("a backdrop has one view, not \(children.count)") }
        view.hold(children.first?.view, children.first?.item)
        let window = host.controlWindow(of: n)
        window.work.arrange += 1
        window.setBackdrop(view)
    }

    func unmount(_ n: Node, in window: WindowHost) {
        if n.view === window.backdrop { window.setBackdrop(nil) }
    }
}
