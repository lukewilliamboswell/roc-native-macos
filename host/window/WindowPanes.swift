import AppKit
import HostCore

/// A window's content with a sidebar and an inspector beside it. AppKit owns the widths, what
/// it hides in a narrow window and how a pane moves. The host adds what the
/// person chose, which outlives the window under the name in `remember`.
@MainActor
final class WindowPanes: NSSplitViewController {
    /// What the person chose for one side.
    struct Choice: Equatable {
        var collapsed: Bool
        var width: CGFloat?

        init(collapsed: Bool, width: CGFloat?) {
            self.collapsed = collapsed
            self.width = width
        }

        /// Nil for a word that no host saved. A width that is no length is left out.
        init?(saved: String) {
            let words = saved.split(separator: " ").map(String.init)
            switch words.first {
            case "shown": collapsed = false
            case "collapsed": collapsed = true
            default: return nil
            }
            width = words.count > 1 ? Double(words[1]).flatMap { $0.isFinite && $0 > 0 ? CGFloat($0) : nil } : nil
        }

        var saved: String { (collapsed ? "collapsed" : "shown") + (width.map { " \(Double($0))" } ?? "") }
    }

    private struct Side {
        let role: String
        let node: Node
        let item: NSSplitViewItem
        let page: PageView
        /// The widths that a drag stays within. AppKit has its own where the app names none.
        let least: CGFloat
        let most: CGFloat
        var choice: Choice
        /// Watches AppKit hide the pane in a narrow window.
        var observation: NSKeyValueObservation?
    }

    let node: Node
    /// The window's own page and status bar are in here.
    let center = PaneView()
    private let centerItem: NSSplitViewItem
    private let centerNode: Node
    private weak var owner: WindowHost?
    private var sides: [Side] = []
    private let remember: String?
    private var placed = false
    /// How many panes are moving.
    private var moves = 0
    /// The sides that the person moved in these moves, and whether each is to be
    /// hidden. AppKit can end two quick moves with the state after the first. When
    /// the person has dragged a divider or the window since, that decides instead.
    private var wanted: [Int: Bool] = [:]
    /// The names that the open windows remember their panes under.
    private static var names: Set<String> = []
    private var beforeMove: [CGFloat] = []
    private var settling: [CheckedContinuation<Void, Never>] = []

    init(owner: WindowHost, node: Node, choices: [String: Choice]) {
        self.owner = owner
        self.node = node
        remember = node.attrs["remember"]
        if let remember, !Self.names.insert(remember).inserted {
            fatal("Ui.panes: another open window has remember \(Host.quote(remember)) too. Give each window its own name")
        }
        let content = NSViewController()
        content.view = center
        centerItem = NSSplitViewItem(viewController: content)
        guard let centerNode = node.children.first(where: { $0.name == "ui-pane" && $0.attrs["role"] == nil }) else {
            fatal("ui-panes has no content")
        }
        self.centerNode = centerNode
        super.init(nibName: nil, bundle: nil)
        let split = PanesSplitView()
        split.beforeMove = { [weak self] in self.map { $0.beforeMove = $0.extents } }
        split.onMove = { [weak self] in self?.dividerMoved() }
        split.onResize = { [weak self] in self?.wanted = [:] }
        split.isVertical = true
        split.dividerStyle = .thin
        splitView = split
        for child in node.children where child.name == "ui-pane" {
            guard let role = child.attrs["role"] else {
                addSplitViewItem(centerItem)
                continue
            }
            addSide(role, child, choices[role])
        }
    }

    required init?(coder: NSCoder) { fatal("WindowPanes is not archived") }

    private func addSide(_ role: String, _ n: Node, _ kept: Choice?) {
        guard let key = LocalStorage.panePrefixes[role] else { fatal("ui-pane: unknown role \(Host.quote(role))") }
        let opening = n.attrs["opening"] ?? "shown"
        guard opening == "shown" || opening == "collapsed" else { fatal("ui-pane: unknown opening \(Host.quote(opening))") }
        let saved = remember.flatMap { LocalStorage.current.get(key + $0) }.flatMap(Choice.init(saved:))
        let choice = kept ?? saved ?? Choice(collapsed: opening == "collapsed", width: nil)
        let area = PaneView(), page = PageView()
        area.addSubview(page)
        area.onLayout = { [weak area, weak page] in
            guard let area, let page else { return }
            page.frame = area.bounds
            page.place()
        }
        page.document.onChange = { [weak self] in self?.owner?.relayout = true }
        let controller = NSViewController()
        controller.view = area
        let item = role == "sidebar" ? NSSplitViewItem(sidebarWithViewController: controller) : NSSplitViewItem(inspectorWithViewController: controller)
        // A narrow window hides both sides.
        item.canCollapseFromWindowResize = true
        if let least = n.attrs["min-width"], let most = n.attrs["max-width"] {
            item.minimumThickness = max(1, Host.points(least, "min-width"))
            item.maximumThickness = max(item.minimumThickness, Host.points(most, "max-width"))
        }
        item.isCollapsed = choice.collapsed
        addSplitViewItem(item)
        sides.append(Side(role: role, node: n, item: item, page: page, least: item.minimumThickness, most: item.maximumThickness, choice: choice))
    }

    // MARK: What the panes hold

    func hold(_ view: NSView, _ item: LayoutItem, in n: Node) {
        let page = n === centerNode ? owner?.page : sides.first { $0.node === n }?.page
        page?.document.hold(view, item)
        owner?.relayout = true
    }

    /// The pages beside the window's own.
    var pages: [PageView] { sides.map(\.page) }

    func isCollapsed(_ n: Node) -> Bool { sides.first { $0.node === n }?.item.isCollapsed ?? false }

    /// Whether `view` is in a pane that is hidden, or is about to be.
    func hides(_ view: NSView) -> Bool {
        sides.contains { $0.item.isCollapsed && view.isDescendant(of: $0.item.viewController.view) }
    }

    // MARK: Widths

    private func frame(_ item: NSSplitViewItem) -> NSRect {
        guard let index = splitViewItems.firstIndex(where: { $0 === item }), index < splitView.arrangedSubviews.count else { return .zero }
        return splitView.arrangedSubviews[index].frame
    }

    /// What the shown sides take from the window's width.
    var sideWidth: CGFloat { sides.reduce(0) { $0 + ($1.item.isCollapsed ? 0 : frame($1.item).width) } }

    /// The width that the content needs. AppKit hides a side for it.
    var contentWidth: CGFloat = 0 {
        didSet {
            if centerItem.minimumThickness != contentWidth { centerItem.minimumThickness = contentWidth }
            view.layoutSubtreeIfNeeded()
        }
    }

    /// Give the sides the widths that the person chose, once the window has its size.
    func open() {
        guard !placed, splitView.bounds.width > 0 else { return }
        placed = true
        for index in sides.indices {
            if !sides[index].item.isCollapsed {
                pin(index)
                release(index)
            }
            sides[index].observation = sides[index].item.observe(\.isCollapsed, options: [.prior]) { [weak self] _, change in
                let before = change.isPrior
                MainActor.assumeIsolated { self?.collapses(index, before: before) }
            }
        }
    }

    /// Leave AppKit only the chosen width to show the side with. One that would
    /// leave the content too little room is made smaller.
    private func pin(_ index: Int) {
        let side = sides[index]
        guard let width = side.choice.width else { return }
        let least = max(1, side.least), most = side.most < 0 ? .infinity : side.most
        let others = sideWidth - (side.item.isCollapsed ? 0 : frame(side.item).width)
        let chosen = max(least, min(width, most, splitView.bounds.width - others - contentWidth - 2 * splitView.dividerThickness - 16))
        side.item.minimumThickness = chosen
        side.item.maximumThickness = chosen
    }

    /// Let the person drag the side again, from where it is now. AppKit goes back
    /// to its own width when only the limits change.
    private func release(_ index: Int) {
        let side = sides[index]
        view.layoutSubtreeIfNeeded()
        // A divider's place counts from the leading edge, also from right to left.
        let place = splitViewItems.firstIndex { $0 === side.item }, now = frame(side.item).width
        let isLeading = place == 0
        side.item.minimumThickness = side.least
        side.item.maximumThickness = side.most
        guard let place, side.choice.width != nil, !side.item.isCollapsed else { return }
        (splitView as? PanesSplitView)?.place(isLeading ? now : splitView.bounds.width - now - splitView.dividerThickness, divider: isLeading ? 0 : place - 1)
        view.layoutSubtreeIfNeeded()
    }

    // MARK: What the person does

    override func toggleSidebar(_ sender: Any?) {
        change("sidebar")
    }

    override func toggleInspector(_ sender: Any?) {
        change("inspector")
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let role: String? = switch item.action {
        case #selector(toggleSidebar(_:)): "sidebar"
        case #selector(toggleInspector(_:)): "inspector"
        default: nil
        }
        if let role, !has(role) || owner?.hasAttachedSheet != false { return false }
        // AppKit gives a menu item its title too.
        return super.validateUserInterfaceItem(item)
    }

    private func change(_ role: String) {
        guard let owner, let host = owner.host else { return }
        let now: @MainActor @Sendable () -> Void = { [weak self, weak owner, weak host] in
            // The input before it can have opened a sheet or taken the pane away.
            guard let self, self.owner != nil, owner?.hasAttachedSheet == false, let index = sides.firstIndex(where: { $0.role == role }) else {
                host?.ignore("pane change", .noTarget, in: owner)
                return
            }
            toggle(index)
        }
        if !host.keepPaneChange(in: owner, now) { now() }
    }

    func has(_ role: String) -> Bool { sides.contains { $0.role == role } }

    private func moveSide(_ role: String) {
        if role == "sidebar" { super.toggleSidebar(nil) } else { super.toggleInspector(nil) }
    }

    private func toggle(_ index: Int) {
        let hides = !sides[index].item.isCollapsed
        wanted[index] = hides
        moves += 1
        pin(index)
        owner?.focusWillChange(in: sides[index].item.viewController.view)
        NSAnimationContext.runAnimationGroup({ _ in moveSide(sides[index].role) }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.moved() }
        })
        sides[index].choice.collapsed = hides
        save(index)
        // The next key goes to a control that stays.
        owner?.syncFocus()
    }

    private func moved() {
        moves -= 1
        changed()
        guard moves == 0 else { return }
        for index in sides.indices {
            if let hides = wanted[index], sides[index].item.isCollapsed != hides { sides[index].item.isCollapsed = hides }
            release(index)
        }
        wanted = [:]
        for waiting in settling { waiting.resume() }
        settling = []
    }

    /// Return once no pane moves.
    func settled() async {
        if moves > 0 { await withCheckedContinuation { settling.append($0) } }
    }

    private var extents: [CGFloat] { sides.map { $0.item.isCollapsed ? 0 : $0.item.viewController.view.frame.width } }

    /// Only the side whose divider moved gets a new choice. AppKit may have
    /// hidden the other one.
    private func dividerMoved() {
        view.layoutSubtreeIfNeeded()
        let now = extents
        for index in sides.indices where now[index] != beforeMove[index] {
            let item = sides[index].item
            wanted[index] = nil
            sides[index].choice.collapsed = item.isCollapsed
            if !item.isCollapsed { sides[index].choice.width = item.viewController.view.frame.width }
            save(index)
        }
    }

    private func save(_ index: Int) {
        guard let remember, let key = LocalStorage.panePrefixes[sides[index].role] else { return }
        LocalStorage.current.set(key + remember, sides[index].choice.saved)
    }

    /// For the next page in the same window.
    var choices: [String: Choice] { sides.reduce(into: [:]) { $0[$1.role] = $1.choice } }

    // MARK: What AppKit does

    /// A pane is shown or hidden by the person or for lack of room.
    private func collapses(_ index: Int, before: Bool) {
        guard let owner else { return }
        let item = sides[index].item
        if before { owner.focusWillChange(in: item.viewController.view) } else { changed() }
    }

    private func changed() {
        guard let owner else { return }
        owner.loopDirty = true
        owner.relayout = true
        owner.host?.post { [weak owner] in owner?.syncFocus() }
    }

    func detach() {
        for side in sides { side.observation?.invalidate() }
        if owner != nil, let remember { Self.names.remove(remember) }
        owner = nil
    }
}

/// One pane's view. AppKit gives it a size, and it places what it holds.
@MainActor
final class PaneView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Tells when the person has moved a divider, with the mouse or VoiceOver.
@MainActor
final class PanesSplitView: NSSplitView {
    var beforeMove: (() -> Void)?
    var onMove: (() -> Void)?
    var onResize: (() -> Void)?

    /// AppKit hides a side for lack of room only while the person resizes the
    /// window. A pane that moves is a live resize of this view too.
    override func setFrameSize(_ size: NSSize) {
        if size.width != frame.width, window?.inLiveResize == true { onResize?() }
        super.setFrameSize(size)
    }

    override func mouseDown(with event: NSEvent) {
        beforeMove?()
        super.mouseDown(with: event)
        onMove?()
    }

    override func setPosition(_ position: CGFloat, ofDividerAt index: Int) {
        beforeMove?()
        place(position, divider: index)
        onMove?()
    }

    func place(_ position: CGFloat, divider index: Int) { super.setPosition(position, ofDividerAt: index) }
}
