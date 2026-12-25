import AppKit
import HostCore
import HostObserve

/// The selection of a tile, behind its content. It reaches into the gaps around the
/// tile, which stay empty space for a click.
@MainActor
private final class TileSelection: NSView {
    weak var tiles: TilesBox?

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatal("TileSelection is not archived") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // AppKit draws no selection in a collection. As in Finder and Photos, the content keeps
    // its colours on a grey ground, and a ring shows that the grid has the keyboard.
    override func draw(_ dirtyRect: NSRect) {
        let radius = tiles?.shape.radius(in: bounds.size) ?? min(8, bounds.width / 4, bounds.height / 4)
        let isOwn = tiles.map { $0.hasGround || $0.tint != nil } ?? false
        (isOwn ? TintedRowView.quiet : .unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard let tiles, tiles.hasFocus else { return }
        let line: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 3 : 2
        let inner = max(0, radius - line / 2)
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: line / 2, dy: line / 2), xRadius: inner, yRadius: inner)
        ring.lineWidth = line
        (tiles.tint ?? .controlAccentColor).setStroke()
        ring.stroke()
    }
}

@MainActor
private final class TileView: RegionView {
    override var isFixed: Bool { true }
    weak var tile: Node?
    weak var tiles: TilesBox?
    var selected = false {
        didSet {
            if selected != oldValue {
                showSelection()
                setAccessibilitySelected(selected)
            }
        }
    }
    private let selection = TileSelection()
    /// What the app put in the tile.
    var content: NSView? { subviews.first { $0 !== selection } }

    func hold(_ view: NSView, _ item: LayoutItem, in tiles: TilesBox) {
        // What doesn't fit in the tile doesn't reach out of it.
        view.clipsToBounds = true
        hold(view, item)
        selection.tiles = tiles
        showSelection()
    }

    func showSelection() {
        guard selected, let tiles = selection.tiles else { return selection.removeFromSuperview() }
        selection.frame = bounds.insetBy(dx: -tiles.selectionRoom.width, dy: -tiles.selectionRoom.height)
        selection.needsDisplay = true
        if selection.superview !== self { addSubview(selection, positioned: .below, relativeTo: content) }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window != nil { tiles?.rememberFocus(whenRemoving: self) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func accessibilityLabel() -> String? {
        guard let title = tile?.textContent, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return title
    }

    override func isAccessibilityEnabled() -> Bool {
        guard let tile, let tiles else { return false }
        return tiles.collection.isAccessibilityEnabled() && tiles.collection.isSelectable && tiles.isSelectable(tile)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let tile, let tiles, isAccessibilityEnabled() else { return false }
        tiles.select(tile)
        return true
    }
}

@MainActor
private final class TileItem: NSCollectionViewItem {
    weak var row: Node?

    override func loadView() {
        let tile = TileView()
        // The selection reaches out of the tile.
        tile.clipsToBounds = false
        tile.setAccessibilityElement(true)
        tile.setAccessibilityRole(.cell)
        view = tile
    }

    override var isSelected: Bool {
        didSet { (view as? TileView)?.selected = isSelected }
    }
}

@MainActor
private final class TileClip: NSClipView {
    var minimumWidth: CGFloat = 2

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: max(minimumWidth, newSize.width), height: newSize.height))
    }
}

@MainActor
private final class TileCollection: NSCollectionView {
    weak var tiles: TilesBox?
    nonisolated override var isFlipped: Bool { true }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        tiles?.showFocus()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        tiles?.showFocus()
        return true
    }

    override func accessibilityChildren() -> [Any]? {
        // AppKit's own list children omit the views supplied by tile items.
        tiles?.visibleCells()
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), tiles?.activateSelection() == true { return }
        tiles?.takesKey = true
        super.keyDown(with: event)
        tiles?.takesKey = false
        tiles?.deliverRequests()
    }

    override func mouseDown(with event: NSEvent) {
        tiles?.tookPress()
        tiles?.beginPress(at: indexPathForItem(at: convert(event.locationInWindow, from: nil))?.item, event)
        super.mouseDown(with: event)
        tiles?.deliverRequests()
    }

    // AppKit selects here when the pointer slips while the button is down.
    override func mouseDragged(with event: NSEvent) {
        super.mouseDragged(with: event)
        tiles?.deliverRequests()
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        tiles?.endPress()
    }
}

@MainActor
final class TilesBox: Box, RowPresenter, RowContainer, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private static let reuseID = NSUserInterfaceItemIdentifier("tile")
    private weak var host: Host?
    private weak var owner: Node?
    private let tiles = TileCollection()
    private let clip = TileClip()
    private let flow = NSCollectionViewFlowLayout()
    var collection: NSCollectionView { tiles }
    /// Whether the app put a colour of its own behind the tiles.
    private(set) var hasGround = false { didSet { if hasGround != oldValue { showFocus() } } }
    /// The colour of the ring around the selected tile, or nil for the accent colour.
    var tint: NSColor? { didSet { showFocus() } }
    var shape = SelectionShape.automatic { didSet { showFocus() } }
    /// The most room that a selected tile has around its content.
    private static let mostRoom: CGFloat = 4
    fileprivate private(set) var selectionRoom = NSSize.zero
    lazy var rowModel = RowModel(presenter: self, rebuildOnStructure: true, post: { [weak host] job in
        host?.post(job)
    }, isActive: { [weak self, weak host] owner in
        guard let self, let host, host.canTurn() else { return false }
        return host.byView[ObjectIdentifier(self)] === owner
    })

    private var quiet = false
    private var reloadDeferred = false
    private var focusSyncQueued = false
    private var focusViewport = 0..<0

    /// What a person's gesture asks the app for.
    fileprivate enum Request {
        case deselect, select(WeakNode), activate(WeakNode)
        /// The window of rows does not hold this one yet.
        case selectUnloaded(ListPlace)
        case activateUnloaded(ListPlace)
    }
    private var requests: [(request: Request, cause: ObserveRunLoop.DeferredInput?)] = []
    /// AppKit reports what one key deselects and what it selects. Both belong
    /// to the last request until it is delivered.
    private var selecting = false

    /// A press asks the app for one thing at most, however often AppKit changes
    /// its own selection until the button goes up. It is for the tile that was
    /// under the pointer when the button went down, wherever that tile is now.
    fileprivate struct Press {
        let index: Int?
        let loaded: Bool
        weak var row: Node?
        let clicks: Int
        let toggles: Bool
        let selectable: Bool
        var asked = false
    }
    private var press: Press?
    /// A key acts for itself, also while the button is down.
    fileprivate var takesKey = false
    private var viewportWidth: CGFloat = -1
    private var viewportIsFlat = true
    private var configured = false
    private var releasing: [ObjectIdentifier: Node] = [:]
    private var releaseQueued = false
    private var hosts: [ObjectIdentifier: TileItem] = [:]
    private(set) var perLine = 1
    let allowsMultipleSelection = false

    init(host: Host) {
        self.host = host
        super.init(frame: .zero)
        self.clipsToBounds = true
        contentView = clip
        flow.itemSize = NSSize(width: 1, height: 1)
        tiles.tiles = self
        tiles.collectionViewLayout = flow
        tiles.dataSource = self
        tiles.delegate = self
        tiles.register(TileItem.self, forItemWithIdentifier: Self.reuseID)
        tiles.isSelectable = true
        tiles.allowsEmptySelection = true
        showBorder(nil)
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = tiles
    }

    required init?(coder: NSCoder) { fatal("TilesBox is not archived") }

    func configure(_ owner: Node) {
        self.owner = owner
        guard !configured else { return }
        let word = owner.attrs["tile-size"] ?? ""
        let size = word.split(separator: " ", omittingEmptySubsequences: false)
        guard size.count == 2, size.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let width = UInt32(size[0]), let height = UInt32(size[1]),
              width > 0, height > 0 else { fatal("ui-tiles: invalid tile-size \(word)") }
        let padding = Host.insets(owner.attrs["padding"] ?? "0 0 0 0")
        // The flow layout validates the clip width during frame changes.
        // Widen only the internal clip so one fixed-size item always fits.
        // The scroll view crops it at the viewport edge if necessary.
        clip.minimumWidth = CGFloat(width) + padding.left + padding.right + 1
        clip.setFrameSize(clip.frame.size)
        flow.itemSize = NSSize(width: CGFloat(width), height: CGFloat(height))
        flow.minimumInteritemSpacing = Host.points(owner.attrs["spacing"] ?? "8", "tile spacing")
        flow.minimumLineSpacing = Host.points(owner.attrs["line-spacing"] ?? "8", "tile line spacing")
        flow.sectionInset = padding
        selectionRoom = NSSize(width: min(Self.mostRoom, flow.minimumInteritemSpacing / 2, padding.left, padding.right),
                               height: min(Self.mostRoom, flow.minimumLineSpacing / 2, padding.top, padding.bottom))
        configured = true
        updateViewport()
    }

    func showBackground(_ word: String?) {
        hasGround = word != nil
        collection.backgroundColors = [word.map(Host.color) ?? .controlBackgroundColor]
        // AppKit shows the colour in its next layout, and doesn't always ask for one.
        collection.needsLayout = true
    }

    func setLabel(_ value: String?) {
        collection.setAccessibilityLabel(value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })
    }

    private func updateViewport() {
        guard configured else { return }
        let documentWidth = clip.bounds.width
        let width = min(bounds.width, documentWidth)
        let isFlat = clip.bounds.height <= 0
        // A flow layout made without any height, away from the top, shows no items at any height.
        let changed = viewportWidth != width || (viewportIsFlat && !isFlat)
        viewportWidth = width
        viewportIsFlat = isFlat
        let insets = flow.sectionInset.left + flow.sectionInset.right
        perLine = Self.columns(width: width, insets: insets, tile: flow.itemSize.width, spacing: flow.minimumInteritemSpacing)
        if collection.frame.width != documentWidth {
            collection.setFrameSize(NSSize(width: documentWidth, height: collection.frame.height))
        }
        if changed { flow.invalidateLayout() }
    }

    static func columns(width: CGFloat, insets: CGFloat, tile: CGFloat, spacing: CGFloat) -> Int {
        max(1, Int(floor((width - insets + spacing) / (tile + spacing))))
    }

    override func tile() {
        super.tile()
        updateViewport()
        rowModel.queueReport()
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        updateViewport()
        rowModel.queueReport()
        let visible = visibleRowRange()
        if visible != focusViewport {
            focusViewport = visible
            refreshFocusLoop()
        }
        if let focus = ownerWindow?.focusResponder, let cell = containingCell(of: focus),
           !tileContentIsVisible(focus) {
            rememberFocus(whenRemoving: cell)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { rowModel.endWait() }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window { center.addObserver(self, selector: #selector(windowKeyChanged), name: name, object: window) }
        }
    }

    @objc private func windowKeyChanged() { showFocus() }

    fileprivate var hasFocus: Bool { window?.isKeyWindow == true && window?.firstResponder === collection }

    fileprivate func showFocus() {
        for path in collection.selectionIndexPaths { (collection.item(at: path)?.view as? TileView)?.showSelection() }
    }

    var rowCount: Int { rowModel.total }
    var selectedRows: IndexSet { IndexSet(collection.selectionIndexPaths.map(\.item)) }
    var selectedRow: Int { selectedRows.first ?? -1 }

    func visibleRowRange() -> Range<Int> {
        guard configured, bounds.width > 0 else { return 0..<0 }
        let rect = documentVisibleRect
        guard rect.width > 0 else { return 0..<0 }
        return Self.visibleBand(y: rect.minY, height: rect.height, inset: flow.sectionInset.top,
                                tile: flow.itemSize.height, spacing: flow.minimumLineSpacing,
                                columns: perLine, total: rowCount)
    }

    static func visibleBand(y: CGFloat, height: CGFloat, inset: CGFloat, tile: CGFloat,
                            spacing: CGFloat, columns: Int, total: Int) -> Range<Int> {
        let pitch = tile + spacing
        let first = max(0, Int(floor((y - inset - tile) / pitch)) + 1)
        let end = height > 0 ? max(first, Int(ceil((y + height - inset) / pitch))) : first
        return min(first * columns, total)..<min(end * columns, total)
    }

    func rowsWithViews() -> IndexSet {
        let active = collection.indexPathsForVisibleItems().map(\.item)
        guard let first = active.min(), let last = active.max() else { return [] }
        return IndexSet(integersIn: first..<last + 1)
    }

    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool {
        guard let item = collection.item(at: path(index)) as? TileItem else { return false }
        return item.row !== expected || (expected != nil && (item.view as? TileView)?.content !== expected.flatMap { host?.shownView($0) })
    }

    private func path(_ index: Int) -> IndexPath { IndexPath(item: index, section: 0) }

    // Reloads and rebindings can remove the active editor even when its
    // node survives. Apply the latest committed grid after AppKit returns.
    private func deferReload(in view: NSView) -> Bool {
        guard host?.deferTokenDetach(in: view, { [weak self] in
            guard let self else { return }
            self.reloadDeferred = false
            guard let host = self.host, host.canTurn(), let owner = self.owner,
                  host.byView[ObjectIdentifier(self)] === owner else { return }
            self.applyRowChange(.reloadAll, selecting: self.rowModel.selectedIndexes)
        }) == true else { return false }
        reloadDeferred = true
        return true
    }

    func applyRowChange(_ change: RowBatchChange, selecting indexes: IndexSet) {
        guard !reloadDeferred else { return }
        let previous = quiet
        quiet = true
        defer { quiet = previous }
        switch change {
        case .reloadAll, .patch, .resize:
            guard !deferReload(in: collection) else { return }
            for item in Array(hosts.values) { detach(item) }
            collection.reloadData()
        case .refreshRows(let rows, let replacing):
            let changed = rows.union(replacing)
            if !changed.isEmpty, deferReload(in: collection) { return }
            for index in changed {
                if let item = collection.item(at: path(index)) as? TileItem { attach(rowModel.node(at: index), to: item) }
            }
        case .none: break
        }
        showSelection(indexes)
    }

    private func showSelection(_ indexes: IndexSet) {
        let paths = Set(indexes.map(path))
        guard collection.selectionIndexPaths != paths else { return }
        collection.selectionIndexPaths = paths
    }

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { rowCount }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        guard let item = collectionView.makeItem(withIdentifier: Self.reuseID, for: indexPath) as? TileItem else {
            fatal("ui-tiles: AppKit returned an unknown tile item")
        }
        attach(rowModel.node(at: indexPath.item), to: item)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        if let item = item as? TileItem { detach(item) }
    }

    private func detach(_ item: TileItem) {
        if let row = item.row {
            hosts.removeValue(forKey: ObjectIdentifier(row))
            if row.parent === owner { releasing[ObjectIdentifier(row)] = row }
        }
        item.row = nil
        (item.view as? TileView)?.tile = nil
        if let view = (item.view as? TileView)?.content {
            rememberFocus(whenRemoving: view)
            view.removeFromSuperview()
            refreshFocusLoop()
        }
        guard !releasing.isEmpty, !releaseQueued else { return }
        releaseQueued = true
        host?.post { [weak self] in
            guard let self, let host = self.host, let owner = self.owner else { return }
            self.releaseQueued = false
            // An edit in a tile that has scrolled away is still to be sent.
            host.hearText()
            host.drain()
            let released = self.releasing.values
            self.releasing.removeAll(keepingCapacity: true)
            for row in released where row.parent === owner { host.releaseTileViews(row) }
        }
    }

    private func attach(_ row: Node?, to item: TileItem) {
        detach(item)
        guard let row, let host else { return }
        let id = ObjectIdentifier(row)
        if let other = hosts[id] { detach(other) }
        releasing.removeValue(forKey: id)
        if host.shownView(row) == nil { host.realize(row) }
        guard let tile = host.shownNode(row), tile.name == "ui-tile", let view = tile.view, let content = tile.item else {
            fatal("ui-tiles: expected a ui-tile item")
        }
        item.row = row
        if let cell = item.view as? TileView {
            cell.tile = tile
            cell.tiles = self
        }
        hosts[id] = item
        (item.view as? TileView)?.hold(view, content, in: self)
        refreshFocusLoop()
    }

    func refreshCell(_ row: Node) {
        guard !reloadDeferred, let item = hosts[ObjectIdentifier(row)],
              host?.shownView(row) !== (item.view as? TileView)?.content, !deferReload(in: item.view) else { return }
        attach(row, to: item)
    }

    private var ownerWindow: WindowHost? { host?.window(for: window) }

    private func refreshFocusLoop() {
        guard let host, let ownerWindow else { return }
        ownerWindow.loopDirty = true
        guard !focusSyncQueued else { return }
        focusSyncQueued = true
        host.post { [weak self, weak ownerWindow] in
            self?.focusSyncQueued = false
            ownerWindow?.syncFocus()
        }
    }

    fileprivate func rememberFocus(whenRemoving view: NSView) {
        guard let ownerWindow, let focus = ownerWindow.focusResponder,
              focus === view || focus.isDescendant(of: view) else { return }
        ownerWindow.focusWillChange(in: view)
        refreshFocusLoop()
    }

    private func containingCell(of view: NSView) -> TileView? {
        var ancestor = view.superview
        while let current = ancestor, current !== collection {
            if let cell = current as? TileView, cell.tiles === self { return cell }
            ancestor = current.superview
        }
        return nil
    }

    func tileContentIsVisible(_ view: NSView) -> Bool {
        guard let cell = containingCell(of: view) else { return true }
        guard let tile = cell.tile, let index = index(of: tile) else { return false }
        return visibleRowRange().contains(index)
    }

    func cellView(for row: Node) -> NSView? { hosts[ObjectIdentifier(row)]?.view }

    func visibleCells() -> [NSView] {
        collection.indexPathsForVisibleItems().sorted { $0.item < $1.item }.compactMap { path in
            guard let item = collection.item(at: path) as? TileItem, item.row != nil else { return nil }
            return item.view
        }
    }

    func reportWindow(_ window: RowWindow?, for owner: Node) {
        guard let window else { return }
        host?.dispatch("window", at: owner, text: "\(window.start) \(window.count)", event: .passing)
    }

    func selectionWord(for row: Node) -> String? {
        guard let host, let shown = host.shownNode(row.lazy?.template.root ?? row), shown.name == "ui-tile" else { return nil }
        if let lazy = row.lazy {
            for (index, hole) in lazy.template.holes.enumerated() where hole.attr == "selected" {
                var target = lazy.template.root
                for offset in hole.path { target = target.children[offset] }
                if target === shown { return lazy.values[index] }
            }
        }
        return shown.attrs["selected"]
    }

    func isSelectable(_ row: Node) -> Bool {
        guard let tile = host?.shownNode(row.lazy?.template.root ?? row), tile.name == "ui-tile" else { return false }
        return tile.listeners["select"] != nil
    }

    func selectionTarget(for row: Node) -> Node? {
        guard isSelectable(row), let host else { return nil }
        host.materialize(row)
        return host.shownNode(row)
    }

    private var acceptsInput: Bool {
        guard let host, let owner else { return false }
        return !quiet && host.canTurn() && host.byView[ObjectIdentifier(self)] === owner
    }

    func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        indexPaths.filter { path in rowModel.node(at: path.item).map(isSelectable) ?? true }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard acceptsInput, let index = indexPaths.first?.item else { return }
        if let press, !takesKey {
            guard let pressed = press.index else { return }
            ask(press.loaded ? .select(WeakNode(press.row)) : .selectUnloaded(ListPlace(pressed, in: rowModel)))
        } else {
            propose(rowModel.node(at: index).map { .select(WeakNode($0)) } ?? .selectUnloaded(ListPlace(index, in: rowModel)))
        }
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        guard acceptsInput else { return }
        if let press, !takesKey {
            // For a press on another tile, AppKit only takes the old one out.
            let pressed = press.index.map { indexPaths.contains(IndexPath(item: $0, section: 0)) && !hasMoved(press) }
            if pressed ?? true { ask(.deselect) }
        } else if collection.selectionIndexPaths.isEmpty {
            propose(.deselect)
        }
    }

    fileprivate func tookPress() { host?.press?.reached(collection) }

    fileprivate func beginPress(at index: Int?, _ event: NSEvent) {
        let row = index.flatMap(rowModel.node(at:))
        press = Press(index: index, loaded: row != nil, row: row, clicks: event.clickCount,
                      toggles: event.modifierFlags.contains(.command), selectable: row.map(isSelectable) ?? false)
        // AppKit has nothing to deselect when the window lacks the selected tile.
        if index == nil, selectionCanBeOutside, event.modifierFlags.isDisjoint(with: [.command, .shift]) { ask(.deselect) }
    }

    fileprivate func endPress() {
        if let press, press.loaded {
            let row = press.row
            // The app changed the tile while the button was down, and AppKit
            // answered for the one that it found in its place, or for none.
            if !press.asked, press.selectable, hasMoved(press) || row.map(isSelectable) != true {
                if row.map(isSelected) != true { ask(.select(WeakNode(row))) } else if press.toggles { ask(.deselect) }
            }
            if press.clicks == 2 { request(.activate(WeakNode(row))) }
        } else if let index = press?.index, press?.clicks == 2 {
            request(.activateUnloaded(ListPlace(index, in: rowModel)))
        }
        press = nil
        deliverRequests()
        showAnswer()
    }

    /// Do this after the gestures before it, which can wait for a tile.
    private func inOrder(_ body: @escaping @MainActor @Sendable () -> Void) {
        host?.inOrder(of: self) { [self] in
            if owner == nil { ignore() } else { body() }
        }
    }

    private func ignore() { host?.ignore("select", .elementLeft, in: ownerWindow) }

    /// Whether a gesture before this one waits for its tile.
    fileprivate var waits: Bool { host?.waits(in: self) == true }

    func keepPlace(_ gesture: @escaping @MainActor @Sendable () -> Void) -> InputStep? { host?.keepPlace(of: self, gesture) }

    func release(_ step: InputStep) { host?.release(step) }

    func ignoreWaitingGesture() { host?.ignore("select", .notLoaded, in: ownerWindow) }

    private func hasMoved(_ press: Press) -> Bool {
        guard press.loaded else { return false }
        return press.row.map { $0.parent !== owner || rowModel.index(of: $0) != press.index } ?? true
    }

    private func ask(_ wanted: Request) {
        guard press?.asked == false else { return }
        press?.asked = true
        request(wanted)
    }

    /// A key or an assistive app changed AppKit's selection.
    private func propose(_ shown: Request) {
        if selecting {
            requests[requests.count - 1].request = shown
        } else {
            host?.commitDrafts()
            request(shown)
            selecting = true
        }
        // An assistive app selects without a key or a click.
        if !takesKey { host?.afterInput(at: owner) { [weak self] in self?.deliverRequests() } }
    }

    private func showAnswer() {
        let previous = quiet
        quiet = true
        showSelection(rowModel.selectedIndexes)
        quiet = previous
    }

    fileprivate func request(_ request: Request) {
        guard acceptsInput, let host else { return }
        selecting = false
        requests.append((request, host.deferInput(in: window)))
    }

    /// Send what the gestures so far asked for, in their order, and show the
    /// app's selection again until it answers.
    fileprivate func deliverRequests() {
        guard !requests.isEmpty, acceptsInput else { return }
        let asked = requests
        requests.removeAll()
        selecting = false
        showAnswer()
        for (request, cause) in asked { inOrder { [self] in deliver(request, cause) } }
    }

    private func deliver(_ request: Request, _ cause: ObserveRunLoop.DeferredInput?) {
        guard acceptsInput else { return }
        switch request {
        case .deselect: deselectAll()
        case .select(let tile):
            guard let row = tile.node, row.parent === owner else {
                host?.ignore("select", .elementLeft, in: ownerWindow)
                return
            }
            if let target = selectionTarget(for: row) {
                host?.dispatch("select", at: target, input: .deferred(cause))
            } else {
                host?.ignore("select", .cannotSelect, in: ownerWindow)
            }
        case .selectUnloaded(let place):
            guard let index = place.index(in: rowModel) else { return ignore() }
            requestSelection(at: index, cause: cause)
        case .activateUnloaded(let place):
            // The first click of the pair waited for the tile.
            guard let row = place.index(in: rowModel).flatMap(rowModel.node(at:)) else {
                host?.ignore("activate", .notLoaded, in: ownerWindow)
                return
            }
            dispatchActivation(row)
        case .activate(let tile):
            if let row = tile.node, row.parent === owner { dispatchActivation(row) } else { host?.ignore("activate", .elementLeft, in: ownerWindow) }
        }
    }

    private func requestSelection(at index: Int, cause: ObserveRunLoop.DeferredInput? = nil) {
        if let row = rowModel.node(at: index) {
            if let target = selectionTarget(for: row) { host?.dispatch("select", at: target, input: .deferred(cause)) }
        } else {
            rowModel.selectPlaceholder(index) { [weak self] target in
                guard let self, self.acceptsInput else { return }
                self.host?.dispatch("select", at: target, input: .deferred(cause))
            }
        }
    }

    func select(row index: Int, gesture: RowSelectionGesture) {
        guard acceptsInput, (0..<rowCount).contains(index) else { return }
        let place = ListPlace(index, in: rowModel)
        if waits || gesture != .command || selectedRow != index { reveal(index) }
        inOrder { [self] in
            guard let index = place.index(in: rowModel) else { return ignore() }
            if gesture == .command && selectedRow == index { deselectAll() } else { requestSelection(at: index) }
        }
    }

    func select(_ row: Node, gesture: RowSelectionGesture) {
        if let index = index(of: row) { select(row: index, gesture: gesture) }
    }

    /// The app can have selected a tile that the window of rows lacks.
    fileprivate var selectionCanBeOutside: Bool { selectedRow < 0 && rowModel.windowed }

    func deselectAll() {
        guard acceptsInput else { return }
        inOrder { [self] in clearSelection() }
    }

    private func clearSelection() {
        if let owner, selectedRow >= 0 || selectionCanBeOutside, owner.listeners["deselect"] != nil { host?.dispatch("deselect", at: owner) }
    }

    func requestSelectAll() {}

    func isRealized(_ row: Node) -> Bool { host?.shownView(row) != nil }

    func isSelected(_ row: Node) -> Bool { index(of: row).map(selectedRows.contains) ?? false }

    private func index(of node: Node) -> Int? {
        var row = node
        while let parent = row.parent, parent !== owner { row = parent }
        guard row.parent === owner, row === node || host?.shownNode(row) === node else { return nil }
        return rowModel.index(of: row)
    }

    @discardableResult
    private func dispatchActivation(_ row: Node) -> Bool {
        guard acceptsInput, row.parent === owner, let host else { return false }
        host.materialize(row)
        guard let tile = host.shownNode(row), tile.listeners["activate"] != nil else { return false }
        host.dispatch("activate", at: tile)
        return true
    }

    fileprivate func activateSelection() -> Bool {
        rowModel.node(at: selectedRow).map(dispatchActivation) ?? false
    }

    func activate(row index: Int) {
        let place = ListPlace(index, in: rowModel)
        inOrder { [self] in
            guard let index = place.index(in: rowModel) else { return ignore() }
            if let row = rowModel.node(at: index) { dispatchActivation(row) }
        }
    }
    func activate(_ row: Node) { if let index = index(of: row) { activate(row: index) } }

    func scroll(toRow index: Int) {
        guard (0..<rowCount).contains(index) else { return }
        let pitch = flow.itemSize.height + flow.minimumLineSpacing
        let y = flow.sectionInset.top + CGFloat(index / perLine) * pitch
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }

    func reveal(_ row: Node) { if let index = index(of: row) { reveal(index) } }

    private func reveal(_ index: Int) {
        guard !visibleRowRange().contains(index) else { return }
        scroll(toRow: index)
        layoutSubtreeIfNeeded()
    }
}
