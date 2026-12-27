import AppKit
import HostObserve
import HostCore

/// A window's content with a sidebar and an inspector beside it. AppKit owns the widths
/// and how a pane moves. The host adds what the person chose, which outlives the
/// window under the name in `remember`, and hides what a narrow window has no room for.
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

    /// Why a side goes or comes, for the capture.
    enum Cause: String {
        case opening = "the window opened"
        case edge = "the window's edge was dragged"
        case width = "the window or its content has another width"
        case zoom = "the window zooms"
        case fullScreen = "the window leaves full screen"
        case menu = "a menu command"
        case button = "a toolbar button"
        case divider = "its divider was dragged"
        case room = "the other side needs its room"
        case last = "the last of several quick changes"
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
        /// What AppKit puts around the pane's own width.
        var edge: CGFloat = 0
        /// Watches the pane come and go.
        var observation: NSKeyValueObservation?
        /// Why the host last asked for a change, and the window's width for it.
        var asked: (cause: Cause, width: CGFloat)?
        /// What the capture last heard.
        var notedHidden = false
    }

    let node: Node
    /// The window's own page and status bar are in here.
    let center = PaneView()
    private let centerItem: NSSplitViewItem
    private let centerNode: Node
    private weak var owner: WindowHost?
    private let storage: LocalStorage
    private var sides: [Side] = []
    private let remember: String?
    private var placed = false
    /// How many panes are moving.
    private var moves = 0
    /// The sides that the person moved in these moves, and whether each is to be
    /// hidden. AppKit can end two quick moves with the state after the first. When
    /// the person has dragged a divider since, that decides instead.
    private var wanted: [Int: Bool] = [:]
    /// The side that the person showed last with a command or its divider.
    private var shownByHand: Int?
    /// What a divider takes beside the panes. AppKit's `dividerThickness` counts none of
    /// it when the divider lies over a pane, so it is measured.
    private var gap: CGFloat = 0
    /// Whether the person is resizing the window.
    private var isResizing = false
    /// Whether the first measurement has decided which sides show.
    private var begun = false
    /// Whether the person holds a divider. A turn can lay the window out meanwhile, and
    /// `choice` doesn't yet have what they do.
    private var holdsDivider = false
    /// The names that the open windows remember their panes under.
    private static var names: Set<String> = []
    private var beforeMove: [CGFloat] = []
    private var settling: [CheckedContinuation<Void, Never>] = []

    init(owner: WindowHost, node: Node, choices: [String: Choice]) {
        self.owner = owner
        self.storage = owner.paneStorage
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
        split.beforeMove = { [weak self] in self.map { ($0.beforeMove, $0.holdsDivider) = ($0.extents, true) } }
        split.onMove = { [weak self] in self?.dividerMoved() }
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
        let saved = remember.flatMap { storage.get(key + $0) }.flatMap(Choice.init(saved:))
        let choice = kept ?? saved ?? Choice(collapsed: opening == "collapsed", width: nil)
        let area = PaneView(), page = PageView()
        area.fill = Self.fill(n)
        area.addSubview(page)
        page.automaticallyAdjustsContentInsets = false
        area.onLayout = { [weak area, weak page] in
            guard let area, let page else { return }
            page.frame = area.bounds
            let covered = area.covered
            if page.contentInsets.top != covered { page.contentInsets = NSEdgeInsets(top: covered, left: 0, bottom: 0, right: 0) }
            page.place()
        }
        page.document.onChange = { [weak self] in self?.owner?.relayout = true }
        let controller = NSViewController()
        controller.view = area
        let item = role == "sidebar" ? NSSplitViewItem(sidebarWithViewController: controller) : NSSplitViewItem(inspectorWithViewController: controller)
        // AppKit would show and hide a side over and over in one drag. `makeRoom` decides once.
        item.canCollapseFromWindowResize = false
        if let least = n.attrs["min-width"], let most = n.attrs["max-width"] {
            item.minimumThickness = max(1, Host.points(least, "min-width"))
            item.maximumThickness = max(item.minimumThickness, Host.points(most, "max-width"))
        }
        item.isCollapsed = choice.collapsed
        addSplitViewItem(item)
        sides.append(Side(role: role, node: n, item: item, page: page, least: item.minimumThickness, most: item.maximumThickness, choice: choice))
    }

    private static func fill(_ n: Node) -> NSColor? {
        let word = n.attrs["background"] ?? "standard"
        if word == "standard" { return nil }
        guard word.hasPrefix("solid:") else { fatal("ui-pane: unknown background \(Host.quote(word))") }
        return WindowFill.color(String(word.dropFirst("solid:".count)))
    }

    func paint(_ n: Node) {
        pane(of: n)?.fill = Self.fill(n)
    }

    func pane(of n: Node) -> PaneView? { sides.first { $0.node === n }?.item.viewController.view as? PaneView }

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

    /// The width that the content needs. A side is hidden for it.
    var contentWidth: CGFloat = 0 {
        didSet {
            if centerItem.minimumThickness != contentWidth { centerItem.minimumThickness = contentWidth }
            view.layoutSubtreeIfNeeded()
        }
    }

    /// Hide the sides while the window gets its saved frame, or they would widen it.
    func awaitFrame() {
        guard !begun else { return }
        for side in sides { side.item.isCollapsed = true }
    }

    /// Show the sides before the window's size is chosen: all those that the person
    /// didn't hide, or those that have room in the `width` that the window is to keep.
    func begin(in width: CGFloat?, shownByHand role: String?) {
        guard !begun else { return }
        begun = true
        shownByHand = sides.firstIndex { $0.role == role }
        for side in sides { side.item.isCollapsed = side.choice.collapsed }
        guard let width else { return }
        view.layoutSubtreeIfNeeded()
        for index in sides.indices { measureEdge(index) }
        makeRoom(in: width, .opening)
        for side in sides where side.item.isCollapsed { owner?.focusWillChange(in: side.item.viewController.view) }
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
            if sides[index].item.isCollapsed { note(index, .opening, splitView.bounds.width) }
            sides[index].asked = nil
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
        let low = max(1, side.least), most = side.most < 0 ? .infinity : side.most
        let others = sideWidth - (side.item.isCollapsed ? 0 : frame(side.item).width)
        let chosen = max(low, min(width, most, splitView.bounds.width - others - contentWidth - 2 * splitView.dividerThickness - 16))
        side.item.minimumThickness = chosen
        side.item.maximumThickness = chosen
    }

    /// Let the person drag the side again, from where it is now. AppKit goes back
    /// to its own width when only the limits change.
    private func release(_ index: Int) {
        let side = sides[index]
        view.layoutSubtreeIfNeeded()
        let now = frame(side.item).width
        measureEdge(index)
        side.item.minimumThickness = isResizing ? 1 : side.least
        side.item.maximumThickness = side.most
        if side.choice.width != nil, !side.item.isCollapsed { setWidth(index, now) }
    }

    private func measureEdge(_ index: Int) {
        let side = sides[index]
        guard !side.item.isCollapsed else { return }
        sides[index].edge = max(side.edge, frame(side.item).width - side.item.viewController.view.frame.width)
        let shown = splitViewItems.filter { !$0.isCollapsed }
        let rest = splitView.bounds.width - shown.reduce(0) { $0 + frame($1).width }
        gap = max(gap, min(splitView.dividerThickness, rest / CGFloat(max(1, shown.count - 1))))
    }

    /// AppKit asks for no size below the sides' least widths, so these don't count while
    /// the person drags the window. `makeRoom` keeps to them instead: the content gives
    /// way first, and a side hides before it gets narrower.
    func resizeStarts() {
        isResizing = true
        for index in sides.indices { moves == 0 ? release(index) : (sides[index].item.minimumThickness = 1) }
    }

    func resizeEnded(at width: CGFloat) {
        makeRoom(in: width, .edge)
        isResizing = false
        // Those that still move are released after that.
        guard moves == 0 else { return }
        for index in sides.indices { release(index) }
        restoreWidths()
    }

    /// The least that a side takes of the window's width.
    private func least(_ index: Int) -> CGFloat { max(1, sides[index].least) + sides[index].edge + gap }

    /// Decide which sides the window shows at this width. One that shows keeps its room
    /// before a hidden one gets any. When not all of them fit, the sidebar goes first,
    /// and last the one that the person showed by hand. A side that the person hid stays hidden.
    func makeRoom(in width: CGFloat, _ cause: Cause) {
        let chosen = sides.indices.filter { !sides[$0].choice.collapsed }
        let shown = chosen.filter { !sides[$0].item.isCollapsed }, hidden = chosen.filter { sides[$0].item.isCollapsed }
        var needed = shown.reduce(contentWidth) { $0 + least($1) }
        for index in shown.filter({ $0 != shownByHand }) + shown.filter({ $0 == shownByHand }) where needed > width {
            needed -= least(index)
            setHidden(index, true, cause, width)
        }
        for index in hidden.reversed() where needed + least(index) <= width {
            needed += least(index)
            setHidden(index, false, cause, width)
        }
    }

    private func setHidden(_ index: Int, _ hides: Bool, _ cause: Cause, _ width: CGFloat) {
        sides[index].asked = (cause, width)
        if wanted[index] != nil { wanted[index] = hides }
        sides[index].item.isCollapsed = hides
        // AppKit has told of the change by now, if there was one.
        if moves == 0 { sides[index].asked = nil }
    }

    /// The window, its content or a pane has another width than before. During a drag of
    /// the window's edge the width that the person asks for decides instead, and during
    /// a drag of a divider nothing does until the person lets go.
    func fit() {
        guard placed, moves == 0, !isResizing, !holdsDivider else { return }
        makeRoom(in: splitView.bounds.width, .width)
        restoreWidths()
    }

    /// Give a side that was squeezed the width that the person chose, as far as it fits.
    func restoreWidths() {
        guard placed, moves == 0, !holdsDivider else { return }
        view.layoutSubtreeIfNeeded()
        let shown = sides.indices.filter { !sides[$0].item.isCollapsed }
        var spare = splitView.bounds.width - shown.reduce(contentWidth) { $0 + least($1) }
        for index in shown {
            let side = sides[index], low = max(1, side.least), now = side.item.viewController.view.frame.width
            guard let width = side.choice.width else {
                spare -= max(0, now - low)
                continue
            }
            let chosen = max(low, min(width, side.most < 0 ? .infinity : side.most, low + max(0, spare)))
            spare -= chosen - low
            if now < chosen { setWidth(index, chosen + side.edge) }
        }
    }

    private func setWidth(_ index: Int, _ width: CGFloat) {
        guard let place = splitViewItems.firstIndex(where: { $0 === sides[index].item }) else { return }
        // A divider's place counts from the leading edge, also from right to left.
        let isLeading = place == 0
        (splitView as? PanesSplitView)?.place(isLeading ? width : splitView.bounds.width - width - splitView.dividerThickness, divider: isLeading ? 0 : place - 1)
        view.layoutSubtreeIfNeeded()
    }

    // MARK: What the person does

    override func toggleSidebar(_ sender: Any?) {
        change("sidebar", sender is NSMenuItem ? .menu : .button)
    }

    override func toggleInspector(_ sender: Any?) {
        change("inspector", sender is NSMenuItem ? .menu : .button)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let role: String? = switch item.action {
        case #selector(toggleSidebar(_:)): "sidebar"
        case #selector(toggleInspector(_:)): "inspector"
        default: nil
        }
        if let role {
            guard has(role), owner?.hasAttachedSheet == false else { return false }
            // AppKit's answer also titles the item, and a toolbar button would
            // draw that title over its icon.
            if !(item is NSMenuItem) { return true }
        }
        return super.validateUserInterfaceItem(item)
    }

    private func change(_ role: String, _ cause: Cause) {
        guard let owner, let host = owner.host else { return }
        let now: @MainActor @Sendable () -> Void = { [weak self, weak owner, weak host] in
            // The input before it can have opened a sheet or taken the pane away.
            guard let self, self.owner != nil, owner?.hasAttachedSheet == false, let index = sides.firstIndex(where: { $0.role == role }) else {
                host?.ignore("pane change", .noTarget, in: owner)
                return
            }
            toggle(index, cause)
        }
        if !host.keepPaneChange(in: owner, now) { now() }
    }

    var roleShownByHand: String? { shownByHand.map { sides[$0].role } }

    func has(_ role: String) -> Bool { sides.contains { $0.role == role } }

    private func moveSide(_ role: String) {
        if role == "sidebar" { super.toggleSidebar(nil) } else { super.toggleInspector(nil) }
    }

    private func toggle(_ index: Int, _ cause: Cause) {
        let hides = !sides[index].item.isCollapsed
        wanted[index] = hides
        sides[index].choice.collapsed = hides
        if hides {
            if shownByHand == index { shownByHand = nil }
        } else if let owner {
            // AppKit widens the window for the side, as far as it can get.
            shownByHand = index
            let room = owner.widestForPanes
            var needed = contentWidth + least(index)
            for other in sides.indices where other != index && !sides[other].item.isCollapsed {
                if needed + least(other) > room { setHidden(other, true, .room, splitView.bounds.width) } else { needed += least(other) }
            }
        }
        sides[index].asked = (cause, splitView.bounds.width)
        moves += 1
        pin(index)
        owner?.focusWillChange(in: sides[index].item.viewController.view)
        NSAnimationContext.runAnimationGroup({ _ in moveSide(sides[index].role) }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.moved() }
        })
        save(index)
        // The next key goes to a control that stays.
        owner?.syncFocus()
    }

    private func moved() {
        moves -= 1
        changed()
        guard moves == 0 else { return }
        for index in sides.indices {
            if let hides = wanted[index], sides[index].item.isCollapsed != hides { setHidden(index, hides, .last, splitView.bounds.width) }
            release(index)
            // What AppKit does by itself later has no cause of the host's.
            sides[index].asked = nil
        }
        wanted = [:]
        view.window?.layoutIfNeeded()
        owner?.fitPanes()
        for waiting in settling { waiting.resume() }
        settling = []
    }

    /// Return once no pane moves.
    func settled() async {
        if moves > 0 { await withCheckedContinuation { settling.append($0) } }
    }

    private var extents: [CGFloat] { sides.map { $0.item.isCollapsed ? 0 : $0.item.viewController.view.frame.width } }

    /// Only the side whose divider moved gets a new choice. The other one may be
    /// hidden for lack of room.
    private func dividerMoved() {
        view.layoutSubtreeIfNeeded()
        let now = extents
        for index in sides.indices where now[index] != beforeMove[index] {
            let item = sides[index].item
            wanted[index] = nil
            if beforeMove[index] == 0 { shownByHand = index }
            sides[index].choice.collapsed = item.isCollapsed
            if !item.isCollapsed { sides[index].choice.width = item.viewController.view.frame.width }
            save(index)
        }
        holdsDivider = false
        owner?.fitPanes()
    }

    private func save(_ index: Int) {
        guard let remember, let key = LocalStorage.panePrefixes[sides[index].role] else { return }
        storage.set(key + remember, sides[index].choice.saved)
    }

    /// For the next page in the same window.
    var choices: [String: Choice] { sides.reduce(into: [:]) { $0[$1.role] = $1.choice } }

    // MARK: What AppKit does

    /// A pane is shown or hidden by the person or for lack of room.
    private func collapses(_ index: Int, before: Bool) {
        guard let owner else { return }
        let item = sides[index].item
        if before { return owner.focusWillChange(in: item.viewController.view) }
        let asked = holdsDivider ? (.divider, splitView.bounds.width) : sides[index].asked
        note(index, asked?.cause, asked?.width ?? splitView.bounds.width)
        changed()
    }

    /// AppKit tells of a change more than once. Without a cause, AppKit made it by itself.
    private func note(_ index: Int, _ cause: Cause?, _ width: CGFloat) {
        let side = sides[index], hidden = side.item.isCollapsed
        guard hidden != side.notedHidden, let owner else { return }
        sides[index].notedHidden = hidden
        sides[index].asked = nil
        Observe.current?.log("notice", "Window \(owner.observationID): the \(side.role) \(hidden ? "went" : "came") at \(Int(width)) points: \(cause?.rawValue ?? "AppKit did it").")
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
    /// The app's own colour, over what AppKit has behind the pane.
    var fill: NSColor? { didSet { needsDisplay = true } }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { layer?.backgroundColor = fill?.cgColor }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var titleBar: NSKeyValueObservation?

    /// How much of the top is under the title bar and the toolbar. AppKit's own inset is
    /// short of this for an inspector, until AppKit corrects it without another layout.
    var covered: CGFloat {
        guard let window else { return 0 }
        return max(0, convert(bounds, to: nil).maxY - window.contentLayoutRect.maxY)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        titleBar = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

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
