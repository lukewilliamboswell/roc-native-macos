import AppKit
import HostCore

/// A window's bottom bar: one child in insets under a native separator.
@MainActor
final class StatusBarView: NSView, LayoutRegion {
    static let insets = LayoutInsets(top: 5, leading: 8, bottom: 4, trailing: 8)
    private let separator = NSBox()
    private var child: NSView?
    private weak var item: LayoutItem?
    var measuredIn: LayoutEnvironment?

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        separator.boxType = .separator
        addSubview(separator)
    }

    required init?(coder: NSCoder) { fatal("StatusBarView is not archived") }

    nonisolated override var isFlipped: Bool { true }

    /// `item` is the bar's own, around the child.
    func hold(_ child: NSView, _ item: LayoutItem?) {
        guard self.child !== child else { return }
        self.child = child
        self.item = item
        measuredIn = LayoutEnvironment(self)
        holdSubviews([separator, child])
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        checkEnvironment(item)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        checkEnvironment(item)
    }

    func layoutChanged(_ root: LayoutItem) { windowHost?.relayout = true }

    private var windowHost: WindowHost? { (window?.contentView as? ContentView)?.windowHost }

    func place(_ item: LayoutItem) {
        // The line is in the middle of the separator's own five points.
        separator.frame = separator.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: bounds.width, height: 1))
        item.place(in: bounds.size, of: self)
    }
}

@MainActor
final class StatusBarKind: ElementHandler, ElementKind {
    static let names = ["ui-status-bar"]

    func mount(_ n: Node) {
        guard let host else { return }
        guard n.parent?.name == "ui-window", n.parent?.parent === host.root || n.parent?.parent?.name == "ui-windows" else {
            fatal("Ui.window status_bar must be a direct child of the outermost Ui.window")
        }
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        host.markChildren(n)
        return StatusBarView()
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.content = .container(LayoutFrameContainer(insets: StatusBarView.insets)) }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let bar = n.view as? StatusBarView, n.parent != nil else { return }
        let children = n.children.compactMap(host.layoutChild)
        guard children.count == 1 else {
            fatal("Ui.window status_bar requires exactly one view-bearing child, got \(children.count)")
        }
        let window = host.controlWindow(of: n)
        window.work.arrange += 1
        bar.hold(children[0].view, n.item)
        n.item?.hold([children[0].item])
        window.setStatusBar(n)
    }

    func unmount(_ n: Node, in window: WindowHost) {
        if n === window.statusBar { window.setStatusBar(nil) }
    }
}
