import AppKit
import HostCore

@MainActor
final class OutlineTable: NSOutlineView, RowTable {
    weak var outline: OutlineBox?
    let heights = RowHeights()
    var isTintedSidebar = false
    var lineTint: NSColor?
    var rowTint: NSColor? { outline?.rowViews.tint }

    override func layout() {
        outline?.widths.shareUnlessDragged(in: self)
        layoutRows { super.layout() }
    }

    /// Once new rows have faded in, AppKit takes away what draws the lines and the stripes below the
    /// last row, and makes it again only with the next layout.
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if !(subview is NSTableRowView) { needsLayout = true }
    }

    override func scrollRowToVisible(_ row: Int) {
        super.scrollRowToVisible(row)
        keepInSight(row)
    }

    func height(ofRow row: Int) -> CGFloat { item(atRow: row).flatMap { outline?.height(of: $0) } ?? rowHeight }
    func usualCells(ofRow row: Int) -> [NSTableCellView]? { (item(atRow: row) as? Node).flatMap { outline?.cells(of: $0) } }

    /// AppKit asks for no layout when a reload leaves the table's size as it
    /// was, and would make the rows only when it draws.
    override func reloadData() {
        super.reloadData()
        needsLayout = true
        outline?.rowViews.empty()
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), outline?.activateSelection() == true { return }
        if outline?.hasColumns == true, handleColumnArrow(event) { return }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if outline?.hasColumns == true { highlightedTableColumn = nil }
        return true
    }

    /// AppKit marks the clicked row while its menu is open.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let asked = menuDeclaration(ofRow: row(at: convert(event.locationInWindow, from: nil))) else { return nil }
        asksForMenu(asked)
        return super.menu(for: event)
    }

    func menuDeclaration(ofRow row: Int) -> Node? { menu == nil ? nil : outline?.menu(ofRow: row) }

    /// The keyboard opens the menu of the selected row, at that row.
    override func showContextMenuForSelection(_ sender: Any?) {
        guard menuDeclaration(ofRow: selectedRow) != nil else {
            nextResponder?.tryToPerform(#selector(showContextMenuForSelection(_:)), with: sender)
            return
        }
        scrollRowToVisible(selectedRow)
        super.showContextMenuForSelection(sender)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), menuDeclaration(ofRow: row(at: convert(event.locationInWindow, from: nil))) != nil { return showMenu(for: event) }
        outline?.tookPress()
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index < 0 || (index == selectedRow && event.modifierFlags.contains(.command)) {
            outline?.deselectAll()
            return
        }
        if let outline { outline.whileTracking(from: index, event) { super.mouseDown(with: event) } } else { super.mouseDown(with: event) }
    }

    override func selectAll(_ sender: Any?) {}
}

/// AppKit can detach a cell before reflecting a scroll in the clip view.
@MainActor
private final class OutlineCell: RegionCell {
    weak var outline: OutlineBox?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window != nil { outline?.rememberFocus(whenRemoving: self) }
        super.viewWillMove(toWindow: newWindow)
    }
}

@MainActor
final class OutlineBox: Box, RowPresenter, RowContainer, NSOutlineViewDataSource, NSOutlineViewDelegate {
    enum Disclosure: String {
        case leaf, collapsed, expanded
    }

    private struct Entry {
        let id: ObjectIdentifier
        let depth: Int
        let disclosure: Disclosure
    }

    let table = OutlineTable()
    private weak var host: Host?
    private weak var owner: Node?
    let rowViews = RowViewPool()
    private var columns: [ListColumn] = []
    let widths = ColumnWidths()
    private var declaredIndex: [NSUserInterfaceItemIdentifier: Int] = [:]
    private var entries: [Entry] = []
    private var indexes: [ObjectIdentifier: Int] = [:]
    private var children: [ObjectIdentifier?: [Node]] = [:]
    private var cells: [ObjectIdentifier: [NSTableCellView]] = [:]
    private var quiet = false
    private var focusSyncQueued = false
    private var focusViewport = 0..<0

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

    fileprivate func rememberFocus(whenRemoving cell: NSView) {
        guard let ownerWindow, let view = ownerWindow.focusResponder, view.isDescendant(of: cell) else { return }
        ownerWindow.focusWillChange(in: cell)
        refreshFocusLoop()
    }

    /// The page removed the outline. AppKit can keep the view a little longer, and
    /// the view keeps the items that it was given.
    func letGo() {
        ownerWindow?.focusWillChange(in: self)
        quiet = true
        rowModel.letGo()
        (entries, indexes, children, cells) = ([], [:], [:], [:])
        table.reloadData()
    }

    private func rememberFocusedRow() {
        guard let view = ownerWindow?.focusResponder, view !== table, view.isDescendant(of: table) else { return }
        let index = table.row(for: view)
        if index >= 0, let row = table.rowView(atRow: index, makeIfNecessary: false) {
            rememberFocus(whenRemoving: row)
        }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        rowViews.layOutSeen()
        let visible = visibleRowRange()
        if visible != focusViewport {
            focusViewport = visible
            refreshFocusLoop()
        }
        if let ownerWindow, let view = ownerWindow.focusResponder, view !== table,
           view.isDescendant(of: table), !ownerWindow.canFocus(view) {
            rememberFocusedRow()
        }
    }

    lazy var rowModel = RowModel(presenter: self, rebuildOnStructure: true, post: { [weak host] in
        host?.post($0)
    }, isActive: { [weak self] owner in
        self?.owner === owner
    })

    var hasColumns: Bool { !columns.isEmpty }
    var displayedColumnKeys: [String] { columns.map(\.key) }
    var rowCount: Int { table.numberOfRows }
    var selectedRow: Int { table.selectedRow }
    var selectedRows: IndexSet { table.selectedRowIndexes }
    let allowsMultipleSelection = false

    init(host: Host) {
        self.host = host
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.outlineTableColumn = column
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.outline = self
        documentView = table
        hasVerticalScroller = true
        autohidesScrollers = true
        showBorder(nil)
    }

    required init?(coder: NSCoder) { fatal("OutlineBox is not archived") }

    /// What the app put behind the rows, if it did.
    private var background: String?

    func showBackground(_ word: String?) {
        background = word
        showBackground(word, behind: table)
    }

    override func tile() {
        guard hasColumns else { return table.heights.keepBar(in: self, table) { super.tile() } }
        // Columns that keep their widths beside a bar leave the rows their heights.
        guard widths.sharesRoom else { return keepFirstRow { super.tile() } }
        table.heights.keepBar(in: self, table) { keepFirstRow { super.tile() } }
        table.needsLayout = true
    }

    func outlineViewColumnDidResize(_ note: Notification) { _ = widths.resized(note, in: table) }

    func configure(_ owner: Node) {
        guard self.owner == nil else { return }
        self.owner = owner
        let name = "ui-outline \(owner.id ?? 0)"
        columns = ListColumn.declarations(owner.attrs["columns"] ?? "one", owner: name)
        if hasColumns {
            let placeholder = table.tableColumns[0]
            table.headerView = NSTableHeaderView()
            table.colorHeader(over: background)
            table.columnAutoresizingStyle = .noColumnAutoresizing
            hasHorizontalScroller = true
            for (index, spec) in columns.enumerated() {
                declaredIndex[spec.identifier] = index
                table.addTableColumn(spec.makeColumn(allowSort: false))
            }
            table.outlineTableColumn = table.tableColumns[1]
            table.removeTableColumn(placeholder)
            widths.declare(columns)
            // Otherwise AppKit can change its width when a branch opens.
            if widths.sharesRoom { table.autoresizesOutlineColumn = false }
            host?.applyHeadFont(table, owner)
            table.sizeToFit()
        }
        // AppKit can ask for the row views as soon as it knows the style.
        rowViews.tint = Host.tint(owner.attrs["tint"])
        rowViews.shape = SelectionShape(word: owner.attrs["selection-shape"])
        rowViews.hasGround = owner.attrs["background"] != nil
        switch owner.attrs["style"] ?? "automatic" {
        case "automatic": table.style = .automatic
        case "inset": table.style = .inset
        case "full-width": table.style = .fullWidth
        case "plain": table.style = .plain
        case "source-list": table.style = .sourceList
        default: fatal("\(name): unknown style")
        }
        joinPane(table, showing: background)
        table.showRows(owner, name)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { joinPane(table, showing: background) }
    }

    static let rowStateAttributes: Set<String> = ["depth", "disclosure", "selected"]

    func rowAttribute(_ name: String, for row: Node) -> String? { host?.rowAttribute(name, for: row, named: "ui-outline-row") }

    /// The `ui-outline-row` in a row of the model, which has the handlers.
    private func target(of row: Node) -> Node? {
        guard let host, row.parent === owner else { return nil }
        host.materialize(row)
        return host.shownNode(row)
    }

    func menu(ofRow index: Int) -> Node? { rowModel.node(at: index).flatMap { host?.menuDeclaration(ofRow: $0) } }

    private func invalidRow(_ index: Int, _ detail: String) -> Never {
        fatal("ui-outline \(owner?.id ?? 0): row \(index) \(detail)")
    }

    private func indexRows() -> Bool {
        var next: [Entry] = []
        var nextIndexes: [ObjectIdentifier: Int] = [:]
        var nextChildren: [ObjectIdentifier?: [Node]] = [:]
        var ancestors: [Entry] = []
        var changed = entries.count != rowModel.rows.count
        for (index, row) in rowModel.rows.enumerated() {
            guard host?.shownNode(row.lazy?.template.root ?? row)?.name == "ui-outline-row" else { invalidRow(index, "must be an outline row") }
            let word = rowAttribute("depth", for: row) ?? ""
            guard !word.isEmpty, word.utf8.allSatisfy({ (48...57).contains($0) }),
                  let depth = UInt32(word).map(Int.init), depth <= ancestors.count else {
                invalidRow(index, "has invalid depth \(Host.quote(word))")
            }
            guard let word = rowAttribute("disclosure", for: row), let disclosure = Disclosure(rawValue: word) else {
                invalidRow(index, "must have disclosure leaf, collapsed or expanded")
            }
            while ancestors.count > depth { ancestors.removeLast() }
            if let parent = ancestors.last, parent.disclosure != .expanded {
                invalidRow(index, "has a parent whose disclosure is not expanded")
            }
            let entry = Entry(id: ObjectIdentifier(row), depth: depth, disclosure: disclosure)
            next.append(entry)
            nextIndexes[entry.id] = index
            nextChildren[ancestors.last?.id, default: []].append(row)
            ancestors.append(entry)
            if !changed {
                let old = entries[index]
                changed = old.id != entry.id || old.depth != depth
            }
        }
        let previous = entries
        entries = next
        indexes = nextIndexes
        children = nextChildren
        if !changed {
            for (index, entry) in entries.enumerated()
                where (entry.disclosure == .leaf) != (previous[index].disclosure == .leaf) {
                table.reloadItem(rowModel.rows[index])
            }
        }
        return changed
    }

    func applyRowChange(_ change: RowBatchChange, selecting selection: IndexSet) {
        quiet = true
        defer { quiet = false }
        if indexRows() {
            press?.rowsChanged = true
            rememberFocusedRow()
            refreshFocusLoop()
            cells = cells.filter { indexes[$0.key] != nil }
            table.reloadData()
        }
        // Parents precede children, so every child to be opened is visible
        // by the time AppKit sees its item. Empty expanded folders also open.
        for (row, entry) in zip(rowModel.rows, entries) {
            let expanded = entry.disclosure == .expanded
            guard expanded != table.isItemExpanded(row) else { continue }
            if expanded { table.expandItem(row) }
            else { table.collapseItem(row) }
        }
        showSelection(selection)
    }

    private func showSelection(_ selection: IndexSet) {
        guard selectedRows != selection else { return }
        if selection.isEmpty { table.deselectAll(nil) }
        else { table.selectRowIndexes(selection, byExtendingSelection: false) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        let id = (item as? Node).map(ObjectIdentifier.init)
        return children[id]?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let id = (item as? Node).map(ObjectIdentifier.init)
        guard let siblings = children[id], siblings.indices.contains(index) else {
            fatal("ui-outline: AppKit requested an unknown child")
        }
        return siblings[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let row = item as? Node, let index = indexes[ObjectIdentifier(row)] else { return false }
        return entries[index].disclosure != .leaf
    }

    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        shouldDisclose(item, expand: true)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        shouldDisclose(item, expand: false)
    }

    private func shouldDisclose(_ item: Any, expand: Bool) -> Bool {
        if quiet { return true }
        // AppKit is still deciding whether to mutate its tree. Let it
        // finish the gesture before a page turn can update that tree.
        if let row = item as? Node { requestDisclosure(row, expand: expand, order: .nextTurn) }
        return false
    }

    /// A click means the row that was pressed. When rows change before the release,
    /// AppKit forgets that row and reports nothing, or the row that is there now.
    private var press: Press?
    private struct Press {
        let row: Node?, selected: Int?
        var rowsChanged = false, isReported = false, isOpened = false
    }

    fileprivate func whileTracking(from index: Int, _ event: NSEvent, _ track: () -> Void) {
        let row = rowModel.node(at: index)
        press = Press(row: row, selected: rowModel.selectedIndexes.first)
        track()
        let press = press
        self.press = nil
        guard let press, let row, !quiet, let host else { return }
        let index = indexes[ObjectIdentifier(row)], opens = event.clickCount == 2 && press.rowsChanged && !press.isOpened
        // The app can also have selected another row since.
        let isSelected = index.map(rowModel.selectedIndexes.contains) ?? false
        let selects = !press.isReported && !isSelected && (press.rowsChanged || press.selected != rowModel.selectedIndexes.first)
        guard index != nil else {
            if selects || opens { host.ignore(selects ? "select" : "activate", .elementLeft, in: ownerWindow) }
            return
        }
        if selects { select(row, gesture: .plain) }
        if opens { activate(row) }
    }

    fileprivate func tookPress() { host?.press?.reached(table) }

    func requestDisclosure(_ row: Node, expand: Bool, order: Host.EventOrder = .immediate) {
        guard !quiet, let host, let index = indexes[ObjectIdentifier(row)],
              let target = target(of: row), target.listeners["disclose"] != nil else { return }
        if entries[index].disclosure == (expand ? .collapsed : .expanded) {
            host.dispatch("disclose", at: target, text: expand ? "expand" : "collapse", order: order)
        }
    }

    func isExpanded(_ row: Node) -> Bool { table.isItemExpanded(row) }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        rowViews.take(selected: outlineView.selectedRowIndexes.contains(outlineView.row(forItem: item)))
    }

    func outlineView(_ outlineView: NSOutlineView, didRemove rowView: NSTableRowView, forRow row: Int) {
        rowViews.giveBack(rowView)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? Node, let tableColumn else { return nil }
        let index = hasColumns ? declaredIndex[tableColumn.identifier] : 0
        guard let index else { return nil }
        refreshFocusLoop()
        if let held = cells[ObjectIdentifier(row)] {
            if let cell = held[index] as? RegionCell { table.heights.arrive(cell, in: table) }
            return held[index]
        }
        return cells(of: row)?[index]
    }

    /// The cells of a row, made if it has none yet.
    fileprivate func cells(of row: Node) -> [NSTableCellView]? {
        let id = ObjectIdentifier(row)
        if let held = cells[id] { return held }
        guard let host else { return nil }
        // Column rows have no wrapper view of their own.
        host.realize(row)
        cells[id] = (0..<max(columns.count, 1)).map { _ in
            let cell = OutlineCell()
            cell.outline = self
            if hasColumns { cell.leastRow = table.heights.leastOfCell }
            cell.hasLine = !hasColumns && table.hasRowLines
            cell.onHeight = { [weak self, weak cell] in
                if let self, let cell { table.heights.check(cell, in: table) }
            }
            cell.onContent = { [weak self] in self?.table.heights.contentChanged() }
            table.heights.arrive(cell, in: table)
            return cell
        }
        refreshCell(row)
        return cells[id]
    }

    func isRealized(_ row: Node) -> Bool { cells[ObjectIdentifier(row)] != nil }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        ownerWindow?.work.rowHeight += 1
        return height(of: item) ?? table.rowHeight
    }

    fileprivate func height(of item: Any) -> CGFloat? {
        guard let row = item as? Node, let held = cells[ObjectIdentifier(row)] else { return nil }
        return table.tallest(of: held)
    }

    func refreshCell(_ row: Node) {
        guard let host, let held = cells[ObjectIdentifier(row)] else { return }
        let contents: [(view: NSView, item: LayoutItem)?]
        if hasColumns {
            let children = host.shownNode(row)?.children.filter { $0.layoutName != nil } ?? []
            guard children.count == columns.count else {
                let id = owner?.id ?? 0
                fatal("ui-outline \(id): expected \(columns.count) element children in its row, got \(children.count)")
            }
            contents = children.map(host.layoutChild)
        } else {
            let shown = host.shownNode(row)
            contents = [shown?.view.flatMap { view in shown?.item.map { (view, $0) } }]
        }
        for (cell, content) in zip(held, contents) where cell.subviews.first !== content?.view {
            for view in cell.subviews {
                host.controlWindow(of: row).focusWillChange(in: view)
            }
            (cell as? RegionCell)?.release()
        }
        for (index, cell) in held.enumerated() {
            if let content = contents[index], content.view.superview !== cell, let cell = cell as? RegionCell {
                let column = hasColumns ? table.tableColumn(withIdentifier: columns[index].identifier) : table.tableColumns.first
                cell.hold(content.view, content.item, alignment: hasColumns ? columns[index].alignment : .natural,
                          width: column?.width ?? table.bounds.width)
            }
        }
    }

    func visibleRowRange() -> Range<Int> {
        let shown = table.rows(in: table.visibleRect)
        guard shown.location != NSNotFound else { return 0..<0 }
        return shown.location..<(shown.location + shown.length)
    }

    func rowsWithViews() -> IndexSet { IndexSet(integersIn: visibleRowRange()) }
    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool { false }
    // Every row of an outline is loaded.
    func keepPlace(_ gesture: @escaping @MainActor @Sendable () -> Void) -> InputStep? { nil }
    func release(_ step: InputStep) {}
    func ignoreWaitingGesture() {}

    func reportWindow(_ window: RowWindow?, for owner: Node) {}

    func isSelectable(_ row: Node) -> Bool { target(of: row)?.listeners["select"] != nil }
    func selectionWord(for row: Node) -> String? { rowAttribute("selected", for: row) }
    func selectionTarget(for row: Node) -> Node? { isSelectable(row) ? target(of: row) : nil }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Node).map(isSelectable) ?? false
    }

    func outlineViewSelectionDidChange(_ note: Notification) {
        guard !quiet, let host, !host.turnQueue.applying else { return }
        let picked = selectedRow >= 0 ? table.item(atRow: selectedRow) as? Node : nil
        let isTheClicks = selectedRows != rowModel.selectedIndexes
        quiet = true
        showSelection(rowModel.selectedIndexes)
        quiet = false
        if press?.rowsChanged == true { return }
        // AppKit reports at the release what the app selected while the mouse was down.
        if !isTheClicks, let press, press.row != nil, press.selected != rowModel.selectedIndexes.first { return }
        // The turn of this click can change the rows, and must not make it a second one.
        press?.isReported = true
        if let picked, isSelectable(picked), let target = target(of: picked) { host.dispatch("select", at: target) }
        else if let owner, owner.listeners["deselect"] != nil { host.dispatch("deselect", at: owner) }
    }

    func select(row index: Int, gesture: RowSelectionGesture) {
        guard let row = rowModel.node(at: index) else { return }
        table.scrollRowToVisible(index)
        select(row, gesture: gesture)
    }

    func select(_ row: Node, gesture: RowSelectionGesture) {
        let row = host?.rowOutline(of: row)?.1 ?? row
        guard let host, !quiet, !host.turnQueue.applying, isSelectable(row), let target = target(of: row) else { return }
        if gesture == .command && isSelected(row) { deselectAll() }
        else { host.dispatch("select", at: target) }
    }

    @objc private func doubleClick() {
        if press?.rowsChanged == true { return }
        press?.isOpened = true
        activate(row: table.clickedRow)
    }

    @discardableResult
    private func dispatchActivation(_ row: Node) -> Bool {
        let row = host?.rowOutline(of: row)?.1 ?? row
        guard let host, !quiet, !host.turnQueue.applying,
              let target = target(of: row), target.listeners["activate"] != nil else { return false }
        host.dispatch("activate", at: target)
        return true
    }

    func activateSelection() -> Bool {
        guard let row = rowModel.node(at: selectedRow) else { return false }
        return dispatchActivation(row)
    }

    func activate(row index: Int) {
        if let row = rowModel.node(at: index) { activate(row) }
    }

    func activate(_ row: Node) { dispatchActivation(row) }

    func requestSelectAll() {}

    func deselectAll() {
        guard !quiet, let host, !host.turnQueue.applying, let owner, selectedRow >= 0,
              owner.listeners["deselect"] != nil else { return }
        host.dispatch("deselect", at: owner)
    }

    func isSelected(_ row: Node) -> Bool {
        guard let index = indexes[ObjectIdentifier(host?.rowOutline(of: row)?.1 ?? row)] else { return false }
        return selectedRows.contains(index)
    }

    func scroll(toRow index: Int) {
        guard (0..<rowCount).contains(index) else { return }
        contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: index).minY))
        reflectScrolledClipView(contentView)
    }

    func rowView(for row: Node, visible: Bool = false) -> NSView? {
        guard let index = indexes[ObjectIdentifier(row)] else { return nil }
        if visible && !visibleRowRange().contains(index) { return nil }
        return table.rowView(atRow: index, makeIfNecessary: false)
    }

    func visibleCells() -> [NSView] {
        visibleRowRange().flatMap { index in
            table.tableColumns.indices.compactMap { table.view(atColumn: $0, row: index, makeIfNecessary: false) }
        }
    }

    func reveal(_ row: Node) {
        guard let index = indexes[ObjectIdentifier(row)], !visibleRowRange().contains(index) else { return }
        table.scrollRowToVisible(index)
        table.layoutSubtreeIfNeeded()
    }
}
