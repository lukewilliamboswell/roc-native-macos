// `ui-list`: a view-based NSTableView whose rows are the element's element
// children, as the engine inserts, removes and moves them.

import AppKit

/// AppKit can recycle a row during a live scroll before its notification.
@MainActor
private final class FocusListCell: NSTableCellView {
    weak var list: ListBox?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window != nil { list?.rememberFocus(whenRemoving: self) }
        super.viewWillMove(toWindow: newWindow)
    }
}

@MainActor
final class ListTable: NSTableView {
    fileprivate weak var list: ListBox?

    var handlesEnter: Bool { list?.activationTarget(row: selectedRow) != nil }

    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if let list {
            if index < 0 || (index == selectedRow && event.modifierFlags.contains(.command)) {
                list.deselectAll()
                return
            }
            // Reselecting the highlight does not notify the delegate.
            if index == selectedRow { list.rowModel.selectionChanged() }
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76),
           let list, list.activateSelection() { return }
        super.keyDown(with: event)
    }
}

/// An AppKit presenter for the rows held by the engine's list element.
@MainActor
final class ListBox: Box, RowContainer, RowPresenter, NSTableViewDataSource, NSTableViewDelegate {
    private let listTable = ListTable()
    var table: NSTableView { listTable }
    private weak var host: Host?
    lazy var rowModel = RowModel(presenter: self, post: { [weak host] job in
        host?.post(job)
    }, isActive: { [weak self, weak host] owner in
        guard let self, let host, host.canTurn() else { return false }
        return host.byView[ObjectIdentifier(self)] === owner
    })
    private var cells: [ObjectIdentifier: (row: Node, cell: NSTableCellView)] = [:]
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

    private func rememberFocusedRow() {
        guard let ownerWindow, let view = ownerWindow.focusResponder, view !== table,
              view.isDescendant(of: table) else { return }
        let index = table.row(for: view)
        if index >= 0, let row = table.rowView(atRow: index, makeIfNecessary: false) {
            ownerWindow.focusWillChange(in: row)
            refreshFocusLoop()
        }
    }

    func reveal(_ row: Node) {
        guard let index = rowModel.index(of: row), index >= 0, index < rowCount,
              !visibleRowRange().contains(index) else { return }
        table.scrollRowToVisible(index)
        table.layoutSubtreeIfNeeded()
    }

    private var wheelInput: ObserveRunLoop.DeferredInput?
    private var dispatchingWheel = false
    private var liveWheelScroll = false
    private var reportInput: (origin: NSPoint, cause: ObserveRunLoop.DeferredInput)?
    /// A placeholder row's height: the first drawn row's.
    private var estimate = 0.0

    init(host: Host) {
        self.host = host
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.usesAutomaticRowHeights = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        table.target = self
        table.doubleAction = #selector(doubleClick)
        listTable.list = self
        documentView = table
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .bezelBorder
        let notices = NotificationCenter.default
        notices.addObserver(self, selector: #selector(willStartLiveScroll),
                            name: NSScrollView.willStartLiveScrollNotification, object: self)
        notices.addObserver(self, selector: #selector(didLiveScroll),
                            name: NSScrollView.didLiveScrollNotification, object: self)
        notices.addObserver(self, selector: #selector(didEndLiveScroll),
                            name: NSScrollView.didEndLiveScrollNotification, object: self)
    }

    required init?(coder: NSCoder) { fatal("ListBox is not archived") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            wheelInput = nil
            liveWheelScroll = false
            reportInput = nil
            rowModel.selectionChanged()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        rememberFocusedRow()
        guard rowModel.windowed, Observe.current?.recordsInput == true else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY
        if delta != 0 {
            let bounds = contentView.bounds
            let proposed = bounds.offsetBy(dx: 0, dy: table.isFlipped ? -delta : delta)
            let canScroll = contentView.constrainBoundsRect(proposed).origin.y != bounds.origin.y
            wheelInput = canScroll ? host?.deferListInput(in: self, wheel: event) : nil
        }
        let previous = dispatchingWheel
        dispatchingWheel = true
        defer { dispatchingWheel = previous }
        super.scrollWheel(with: event)
    }

    @objc private func willStartLiveScroll(_ note: Notification) {
        // The scrollbar can start live scrolling without a wheel event.
        rememberFocusedRow()
        liveWheelScroll = dispatchingWheel
        if !liveWheelScroll { wheelInput = nil }
    }

    @objc private func didLiveScroll(_ note: Notification) {
        // AppKit may apply the wheel delta after scrollWheel returns.
        // This notification comes from user scrolling, including animation.
        rememberFocusedRow()
        if let wheelInput {
            reportInput = (contentView.bounds.origin, wheelInput)
            rowModel.queueReport()
            // Some legacy wheels produce an unbracketed notification.
            if !liveWheelScroll { self.wheelInput = nil }
        }
    }

    @objc private func didEndLiveScroll(_ note: Notification) {
        liveWheelScroll = false
        if !dispatchingWheel { wheelInput = nil }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        let visible = visibleRowRange()
        if visible != focusViewport {
            focusViewport = visible
            refreshFocusLoop()
        }
        if let ownerWindow, let view = ownerWindow.focusResponder, view !== table,
           view.isDescendant(of: table), !ownerWindow.canFocus(view) {
            rememberFocusedRow()
        }
        rowModel.queueReport()
    }

    // MARK: Row presenter

    var rowCount: Int { table.numberOfRows }
    var selectedRow: Int { table.selectedRow }

    func visibleRowRange() -> Range<Int> {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0, visible.location >= 0, visible.location < rowCount else { return 0..<0 }
        return visible.location..<min(visible.location + visible.length, rowCount)
    }

    func visibleCells() -> [NSView] {
        var views: [NSView] = []
        for index in visibleRowRange() {
            if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) { views.append(cell) }
        }
        return views
    }

    func preparedRowRange() -> Range<Int> {
        let visible = visibleRowRange()
        guard !visible.isEmpty else { return 0..<0 }
        let extra = visible.count + 4
        return max(visible.lowerBound - extra, 0)..<min(visible.upperBound + extra, rowCount)
    }

    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool {
        guard let shown = table.view(atColumn: 0, row: index, makeIfNecessary: false) else { return false }
        if let expected { return shown !== cells[ObjectIdentifier(expected)]?.cell }
        return shown.identifier != Self.placeholderID
    }

    func applyRowChange(_ change: RowBatchChange, selecting index: Int?) {
        quiet = true
        defer { quiet = false }
        let owner = host?.byView[ObjectIdentifier(self)]
        let workWindow = owner.flatMap { host?.window(of: $0) }
        // Keep only the cells that still belong to this collection. The
        // explicit loop keeps the linker imports stable across Swift pins.
        if let owner {
            var gone: [ObjectIdentifier] = []
            for (key, entry) in cells where entry.row.parent !== owner { gone.append(key) }
            for key in gone { cells.removeValue(forKey: key) }
        }
        switch change {
        case .reloadAll:
            rememberFocusedRow()
            refreshFocusLoop()
            wheelInput = nil
            reportInput = nil
            workWindow?.work.listReload += 1
            table.reloadData()
        case .patch(let patches):
            rememberFocusedRow()
            refreshFocusLoop()
            table.beginUpdates()
            for patch in patches {
                switch patch {
                case .insert(let at): table.insertRows(at: IndexSet(integer: at), withAnimation: [])
                case .remove(let at): table.removeRows(at: IndexSet(integer: at), withAnimation: [])
                case .move(let from, let to): table.moveRow(at: from, to: to)
                }
            }
            table.endUpdates()
        case .refreshRows(let indices) where !indices.isEmpty:
            rememberFocusedRow()
            refreshFocusLoop()
            for index in indices {
                workWindow?.work.listRowReload += 1
                table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integer: 0))
            }
        case .refreshRows, .none:
            break
        }
        showSelection(index)
    }

    private func showSelection(_ index: Int?) {
        guard selectedRow != (index ?? -1) else { return }
        if let index { table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        else { table.deselectAll(nil) }
    }

    func reportWindow(_ window: RowWindow?, for owner: Node) {
        let input = reportInput
        reportInput = nil
        guard let window else { return }
        let origin = contentView.bounds.origin
        let cause = input.flatMap { $0.origin.x == origin.x && $0.origin.y == origin.y ? $0.cause : nil }
        host?.dispatch("window", at: owner, text: "\(window.start) \(window.count)", input: .deferred(cause))
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rowModel.total }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let n = rowModel.node(at: row) else { return placeholder() }
        refreshFocusLoop()
        let key = ObjectIdentifier(n)
        if let held = cells[key] { return held.cell }
        if host?.shownView(n) == nil { host?.realize(n) }
        let cell = FocusListCell()
        cell.list = self
        cells[key] = (n, cell)
        setContent(in: cell, row: n)
        return cell
    }

    /// Keep the table's row and cell identity when a viewless row wrapper
    /// loses or replaces the child it presents.
    func refreshCell(_ row: Node) {
        guard let held = cells[ObjectIdentifier(row)] else { return }
        setContent(in: held.cell, row: row)
    }

    private func setContent(in cell: NSTableCellView, row: Node) {
        let content = host?.shownView(row)
        guard cell.subviews.first !== content else { return }
        for old in cell.subviews {
            ownerWindow?.focusWillChange(in: old)
            old.removeFromSuperview()
        }
        if let view = content {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
                view.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4),
                view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            ])
        }
        if rowModel.windowed, estimate == 0, content != nil {
            // Placeholders and rows not yet measured take the first drawn
            // row's height, so the scroller is sized for rows like it.
            host?.window(of: row).work.fittingSize += 1
            let fitting = Double(cell.fittingSize.height)
            estimate = fitting > 16 ? fitting : 16
            table.rowHeight = CGFloat(estimate)
        }
    }

    func selectionTarget(for row: Node) -> Node? {
        host?.materialize(row)
        return host?.shownNode(row)
    }

    func selectionWord(for row: Node) -> String? {
        guard let host else { return nil }
        guard let lazy = row.lazy else {
            guard let shown = host.shownNode(row), shown.name == "ui-row" else { return nil }
            return shown.attrs["selected"]
        }
        guard let shown = host.shownNode(lazy.template.root), shown.name == "ui-row" else { return nil }
        for (index, hole) in lazy.template.holes.enumerated() where hole.attr == "selected" {
            var target = lazy.template.root
            for offset in hole.path { target = target.children[offset] }
            if target === shown { return lazy.values[index] }
        }
        return shown.attrs["selected"]
    }

    func tableViewSelectionDidChange(_ note: Notification) {
        guard !quiet, let host, !host.turnQueue.applying else { return }
        let at = selectedRow
        rowModel.selectionChanged()

        // The turn is synchronous. Restore the current selection first;
        // a batch returned by the handler can then display its answer.
        quiet = true
        showSelection(rowModel.selectedIndex)
        quiet = false

        if at < 0 {
            if let owner = host.byView[ObjectIdentifier(self)] { host.dispatch("deselect", at: owner) }
        } else if let row = rowModel.node(at: at) {
            if let target = selectionTarget(for: row) { host.dispatch("select", at: target) }
        } else {
            let cause = host.deferListInput(in: table)
            rowModel.selectPlaceholder(at) { [weak host] target in
                host?.dispatch("select", at: target, input: .deferred(cause))
            }
        }
    }

    @objc private func doubleClick() { activate(row: table.clickedRow) }

    @discardableResult
    fileprivate func activateSelection() -> Bool { dispatchActivation(row: selectedRow) }

    fileprivate func activationTarget(row index: Int) -> Node? {
        guard let host, !host.turnQueue.applying, let row = rowModel.node(at: index),
              let target = selectionTarget(for: row), target.listeners["activate"] != nil else { return nil }
        return target
    }

    @discardableResult
    private func dispatchActivation(row index: Int) -> Bool {
        guard let host, let target = activationTarget(row: index) else { return false }
        host.dispatch("activate", at: target)
        return true
    }

    func activate(row: Int) { dispatchActivation(row: row) }

    func deselectAll() {
        if selectedRow < 0 { rowModel.selectionChanged() }
        else { table.deselectAll(nil) }
    }

    static let placeholderID = NSUserInterfaceItemIdentifier("placeholder")

    /// A row outside the window, until the window reaches it: an empty
    /// cell as high as the rows drawn.
    private func placeholder() -> NSView {
        let cell = NSTableCellView()
        cell.identifier = ListBox.placeholderID
        cell.heightAnchor.constraint(equalToConstant: CGFloat(estimate > 0 ? estimate : 24)).isActive = true
        return cell
    }

    /// Scroll so that row `k` is at the top of the visible rows.
    func scroll(toRow k: Int) {
        guard k >= 0, k < rowCount else { return }
        rememberFocusedRow()
        wheelInput = nil
        reportInput = nil
        let y = table.rect(ofRow: k).origin.y
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }

    /// Select table row `at` as the user would.
    func select(row at: Int) {
        guard at >= 0, at < rowCount else { return }
        if at == selectedRow { rowModel.selectionChanged() }
        rememberFocusedRow()
        wheelInput = nil
        reportInput = nil
        table.scrollRowToVisible(at)
        table.selectRowIndexes(IndexSet(integer: at), byExtendingSelection: false)
    }

    func select(_ node: Node) {
        if let index = rowIndex(of: node) { select(row: index) }
    }

    func activate(_ node: Node) {
        if let index = rowIndex(of: node) { activate(row: index) }
    }

    func isSelected(_ node: Node) -> Bool {
        rowIndex(of: node) == selectedRow
    }

    private func rowIndex(of node: Node) -> Int? {
        var row = node
        while let parent = row.parent {
            if parent.view === self {
                guard row === node || host?.shownNode(row) === node else { return nil }
                return rowModel.index(of: row)
            }
            row = parent
        }
        return nil
    }
}

extension Host {
    func makeListView() -> NSView {
        let box = ListBox(host: self)
        box.setContentHuggingPriority(.init(1), for: .vertical)
        return box
    }
}
