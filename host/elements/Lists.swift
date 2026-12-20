// `ui-list`: a view-based NSTableView whose rows are the element's element
// children, as the engine inserts, removes and moves them.

import AppKit

private struct ListColumn {
    let key: String
    let identifier: NSUserInterfaceItemIdentifier

    /// Roc compares the bytes of a key. Swift Strings, including AppKit's
    /// identifiers and preference dictionary keys, have Unicode equivalence.
    /// Reserve "~" for a bijective encoding of every non-ASCII or "~" key.
    static func identifier(for key: String) -> NSUserInterfaceItemIdentifier {
        if key.utf8.first != 126 && key.utf8.allSatisfy({ $0 < 128 }) { return .init(key) }
        let digits = Array("0123456789abcdef".utf8)
        var encoded: [UInt8] = [126]
        for byte in key.utf8 {
            encoded.append(digits[Int(byte >> 4)])
            encoded.append(digits[Int(byte & 15)])
        }
        return .init(String(decoding: encoded, as: UTF8.self))
    }

    let title: String
    let width: CGFloat
    let minimum: CGFloat
    let maximum: CGFloat
    let alignment: NSTextAlignment
    let resizable: Bool
    let sortable: Bool

    init?(_ line: String) {
        let fields = line.components(separatedBy: "\t")
        guard fields.count == 8, !fields[0].isEmpty,
              fields[0].unicodeScalars.allSatisfy({ $0.value >= 32 && !(127...159).contains($0.value) }),
              let width = Self.points(fields[1]), let minimum = Self.points(fields[2]),
              minimum > 0, width >= minimum, let title = Self.unescape(fields[7]) else { return nil }
        let maximum = fields[3] == "unbounded" ? CGFloat(UInt32.max) : Self.points(fields[3])
        guard let maximum, width <= maximum else { return nil }
        switch fields[4] {
        case "leading": alignment = .left
        case "center": alignment = .center
        case "trailing": alignment = .right
        default: return nil
        }
        switch fields[5] {
        case "resizable": resizable = true
        case "locked": resizable = false
        default: return nil
        }
        switch fields[6] {
        case "sortable": sortable = true
        case "unsortable": sortable = false
        default: return nil
        }
        key = fields[0]
        identifier = Self.identifier(for: key)
        self.title = title
        self.width = width
        self.minimum = minimum
        self.maximum = maximum
    }

    private static func points(_ word: String) -> CGFloat? {
        guard word.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt32(word) else { return nil }
        return CGFloat(number)
    }

    private static func unescape(_ heading: String) -> String? {
        var escaped = false
        var bytes: [UInt8] = []
        bytes.reserveCapacity(heading.utf8.count)
        for byte in heading.utf8 {
            if escaped {
                switch byte {
                case 92: bytes.append(92)
                case 116: bytes.append(9)
                case 110: bytes.append(10)
                case 114: bytes.append(13)
                default: return nil
                }
                escaped = false
            } else if byte == 92 {
                escaped = true
            } else if byte == 13 {
                return nil
            } else {
                bytes.append(byte)
            }
        }
        return escaped ? nil : String(decoding: bytes, as: UTF8.self)
    }
}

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
        if let list {
            if (event.keyCode == 36 || event.keyCode == 76), list.activateSelection() { return }
            if list.columnKeyDown(event) { return }
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if list?.hasColumns == true { highlightedTableColumn = nil }
        return true
    }
}

/// An AppKit presenter for the rows held by the engine's list element.
@MainActor
final class ListBox: Box, RowContainer, RowPresenter, NSTableViewDataSource, NSTableViewDelegate {
    private let listTable = ListTable()
    var table: NSTableView { listTable }

    func setTableLabel(_ label: String?) {
        table.setAccessibilityLabel(label)
    }

    private weak var host: Host?
    lazy var rowModel = RowModel(presenter: self, post: { [weak host] job in
        host?.post(job)
    }, isActive: { [weak self, weak host] owner in
        guard let self, let host, host.canTurn() else { return false }
        return host.byView[ObjectIdentifier(self)] === owner
    })
    private var cells: [ObjectIdentifier: (row: Node, views: [NSTableCellView])] = [:]
    private var columns: [ListColumn] = []
    private var anchorRows: [ObjectIdentifier: Node] = [:]
    private var rowAnchors: [ObjectIdentifier: NSView] = [:]
    private var declaredIndex: [NSUserInterfaceItemIdentifier: Int] = [:]
    private var configured = false
    private var columnPreferenceKey: String?
    var hasColumns: Bool { !columns.isEmpty }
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
            if self?.hasColumns == true { ownerWindow?.syncPopovers(measure: false) }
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

    /// These properties are static in Ui, including when the list is made
    /// from a template. Read them together before the first row refresh.
    func configure(_ owner: Node) {
        guard !configured else { return }
        let previous = quiet
        quiet = true
        defer { quiet = previous }
        configured = true
        let name = "ui-list \(owner.id ?? 0)"
        let word = owner.attrs["columns"] ?? "one"
        if word != "one" {
            let lines = word.components(separatedBy: "\n")
            guard lines.first == "many", lines.count > 1 else {
                fatal("\(name): expected at least one named column")
            }
            for line in lines.dropFirst() {
                guard let spec = ListColumn(line) else { fatal("\(name): malformed column declaration") }
                let id = spec.identifier
                guard declaredIndex[id] == nil else { fatal("\(name): duplicate column key \(Host.quote(spec.key))") }
                declaredIndex[id] = columns.count
                columns.append(spec)
            }
            table.removeTableColumn(table.tableColumns[0])
            table.headerView = NSTableHeaderView()
            table.columnAutoresizingStyle = .noColumnAutoresizing
            hasHorizontalScroller = true
            for spec in columns {
                let column = NSTableColumn(identifier: spec.identifier)
                column.headerCell.title = spec.title
                column.headerCell.alignment = spec.alignment
                column.minWidth = spec.minimum
                column.maxWidth = spec.maximum
                column.width = spec.width
                column.resizingMask = spec.resizable ? .userResizingMask : []
                if spec.sortable {
                    column.sortDescriptorPrototype = NSSortDescriptor(key: spec.key, ascending: true)
                }
                table.addTableColumn(column)
            }
            table.sizeToFit()
        }
        switch owner.attrs["style"] ?? "inset" {
        case "automatic": table.style = .automatic
        case "inset": break
        case "full-width": table.style = .fullWidth
        case "plain": table.style = .plain
        case "source-list":
            table.style = .sourceList
            // Switching to Source List invalidates AppKit's row count.
            // Cache the old count now, before RowModel publishes the new
            // count and inserts the first batch of rows.
            table.noteNumberOfRowsChanged()
        default: fatal("\(name): unknown style")
        }
        switch owner.attrs["column-order"] ?? "fixed" {
        case "fixed": table.allowsColumnReordering = false
        case "reorderable": table.allowsColumnReordering = hasColumns
        default: fatal("\(name): unknown column order")
        }
        switch owner.attrs["stripes"] ?? "plain" {
        case "plain": break
        case "striped": table.usesAlternatingRowBackgroundColors = true
        default: fatal("\(name): unknown stripes")
        }
        let remember = owner.attrs["remember"] ?? "forget"
        if remember != "forget" {
            let prefix = "remember:".utf8
            let bytes = remember.utf8
            guard bytes.starts(with: prefix), bytes.count > prefix.count else {
                fatal("\(name): remember needs a nonempty name")
            }
            if hasColumns, host?.specSteps == nil {
                restoreColumnLayout(named: String(decoding: bytes.dropFirst(prefix.count), as: UTF8.self))
            }
        }
        applySort(owner)
    }

    private func restoreColumnLayout(named name: String) {
        let key = "roc-native-macos.list-columns.\(name)"
        let saved = UserDefaults.standard.dictionary(forKey: key)
        let knownWidths = saved?["widths"] as? [String: Double] ?? [:]
        let knownOrder = saved?["order"] as? [String] ?? []
        var seen = Set<String>()
        var order: [String] = []
        for item in knownOrder where declaredIndex[.init(item)] != nil {
            if seen.insert(item).inserted { order.append(item) }
        }
        for column in columns where seen.insert(column.identifier.rawValue).inserted {
            order.append(column.identifier.rawValue)
        }
        let widths = columns.map { column in
            guard let saved = knownWidths[column.identifier.rawValue], saved.isFinite else { return column.width }
            return min(column.maximum, max(column.minimum, CGFloat(saved)))
        }

        table.autosaveName = name
        table.autosaveTableColumns = true
        // Native autosave can interleave newly declared keys with surviving
        // ones. Apply the projected layout without reading its private archive.
        for (index, item) in order.enumerated() {
            let current = table.column(withIdentifier: .init(item))
            if current != index { table.moveColumn(current, toColumn: index) }
            if let declared = declaredIndex[.init(item)] { table.tableColumns[index].width = widths[declared] }
        }
        columnPreferenceKey = key
    }

    private func saveColumnLayout() {
        guard let key = columnPreferenceKey, table.autosaveTableColumns else { return }
        var widths: [String: Double] = [:]
        for column in table.tableColumns { widths[column.identifier.rawValue] = Double(column.width) }
        let order = table.tableColumns.map { $0.identifier.rawValue }
        UserDefaults.standard.set(["order": order, "widths": widths], forKey: key)
    }

    func columnIndex(for key: String) -> Int {
        table.column(withIdentifier: ListColumn.identifier(for: key))
    }

    var displayedSort: (key: String, direction: String)? {
        guard let first = table.sortDescriptors.first, let key = first.key else { return nil }
        return (key, first.ascending ? "ascending" : "descending")
    }

    func applySort(_ owner: Node) {
        let word = owner.attrs["sort"] ?? "none"
        guard configured else {
            if word != "none" { host?.markChildren(owner) }
            return
        }
        // AppKit restores the arrow from sortDescriptors but leaves its
        // accessibility direction unknown, even on a sortable column.
        // Synchronize the heading on restores and refused requests too.
        defer { updateAccessibleSort() }
        var descriptors: [NSSortDescriptor] = []
        if word != "none" {
            let parts = word.utf8.split(separator: 58, maxSplits: 1, omittingEmptySubsequences: false)
            let name = "ui-list \(owner.id ?? 0)"
            guard parts.count == 2 else { fatal("\(name): malformed sort state \(Host.quote(word))") }
            let direction = String(decoding: parts[0], as: UTF8.self)
            guard direction == "ascending" || direction == "descending" else {
                fatal("\(name): malformed sort state \(Host.quote(word))")
            }
            let key = String(decoding: parts[1], as: UTF8.self)
            guard let index = declaredIndex[ListColumn.identifier(for: key)], columns[index].sortable else {
                fatal("\(name): cannot sort by column \(Host.quote(key))")
            }
            let ascending = direction == "ascending"
            let shown = table.sortDescriptors
            if shown.count == 1, let first = shown[0].key,
               first.utf8.elementsEqual(key.utf8), shown[0].ascending == ascending { return }
            descriptors = [NSSortDescriptor(key: key, ascending: ascending)]
        } else if table.sortDescriptors.isEmpty {
            return
        }
        let previous = quiet
        quiet = true
        defer { quiet = previous }
        table.sortDescriptors = descriptors
    }

    private func updateAccessibleSort() {
        let descriptor = table.sortDescriptors.first
        let sorted = descriptor?.key.map(ListColumn.identifier(for:))
        for column in table.tableColumns where column.sortDescriptorPrototype != nil {
            let direction: NSAccessibilitySortDirection
            if column.identifier == sorted, let descriptor {
                direction = descriptor.ascending ? .ascending : .descending
            } else {
                direction = .unknown
            }
            if column.headerCell.accessibilitySortDirection() != direction {
                column.headerCell.setAccessibilitySortDirection(direction)
            }
        }
    }

    // Spec playback makes the same AppKit descriptor change as a header press.
    func pressColumn(at index: Int) {
        guard let prototype = table.tableColumns[index].sortDescriptorPrototype,
              let key = prototype.key else { return }
        let current = table.sortDescriptors.first
        let sameKey = current?.key?.utf8.elementsEqual(key.utf8) == true
        let next = sameKey && current?.ascending == true
            ? NSSortDescriptor(key: key, ascending: false) : prototype
        table.sortDescriptors = [next]
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !quiet, let host, let owner = host.byView[ObjectIdentifier(self)] else { return }
        let requested = displayedSort
        // Restore first because dispatch can synchronously apply the new order.
        applySort(owner)
        guard !host.turnQueue.applying, owner.listeners["sort"] != nil, let requested,
              let index = declaredIndex[ListColumn.identifier(for: requested.key)], columns[index].sortable else { return }
        host.dispatch("sort", at: owner, text: "\(requested.direction) \(requested.key)")
    }

    var displayedColumnKeys: [String] {
        table.tableColumns.map { column in
            guard let index = declaredIndex[column.identifier] else { return column.identifier.rawValue }
            return columns[index].key
        }
    }

    func displayedChildren(of row: Node) -> [Node] {
        let children = row.children.filter { $0.layoutName != nil }
        return table.tableColumns.compactMap { column in
            guard let index = declaredIndex[column.identifier], children.indices.contains(index) else { return nil }
            return children[index]
        }
    }

    func isRealized(_ row: Node) -> Bool { cells[ObjectIdentifier(row)] != nil }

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
        for row in visibleRowRange() {
            for column in 0..<table.numberOfColumns {
                if let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) { views.append(cell) }
            }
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
        let held = expected.flatMap { cells[ObjectIdentifier($0)]?.views }
        for (displayed, column) in table.tableColumns.enumerated() {
            guard let shown = table.view(atColumn: displayed, row: index, makeIfNecessary: false) else { continue }
            if expected == nil {
                if shown.identifier != Self.placeholderID { return true }
            } else if shown !== held?[declaredIndex[column.identifier] ?? 0] {
                return true
            }
        }
        return false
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
                table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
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

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow index: Int) {
        if hasColumns { bindAnchor(rowView, to: rowModel.node(at: index)) }
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow index: Int) {
        if hasColumns { bindAnchor(rowView, to: nil) }
    }

    /// Look up an existing AppKit row without creating or retaining one.
    func rowAnchor(for row: Node, visible: Bool) -> NSView? {
        guard let anchor = rowAnchors[ObjectIdentifier(row)],
              !visible || visibleRowRange().contains(table.row(for: anchor)) else { return nil }
        return anchor
    }

    func anchoredNode(at view: NSView, pointer: NSPoint?) -> Node? {
        if let row = anchorRows[ObjectIdentifier(view)] { return host?.shownNode(row) }
        // NSTableView can return itself from hit-testing the row background.
        guard hasColumns, view === table, let pointer else { return nil }
        let index = table.row(at: table.convert(pointer, from: nil))
        guard index >= 0, let anchor = table.rowView(atRow: index, makeIfNecessary: false),
              let row = anchorRows[ObjectIdentifier(anchor)] else { return nil }
        return host?.shownNode(row)
    }

    private func bindAnchor(_ anchor: NSView, to row: Node?) {
        let id = ObjectIdentifier(anchor)
        let previous = anchorRows[id]
        guard previous !== row else { return }
        anchorRows[id] = row
        if let previous {
            rowAnchors.removeValue(forKey: ObjectIdentifier(previous))
            refreshRowTooltips(previous)
        }
        if let row {
            if let replaced = rowAnchors.updateValue(anchor, forKey: ObjectIdentifier(row)) {
                anchorRows.removeValue(forKey: ObjectIdentifier(replaced))
            }
            refreshRowTooltips(row)
        }
        refreshFocusLoop()
    }

    private func refreshRowTooltips(_ row: Node) {
        guard let host else { return }
        var cursor: Node? = row
        while let node = cursor {
            switch node.name {
            case "ui-tooltip":
                host.refreshTooltip(node)
                cursor = node.children.first { $0.layoutName != nil }
            case "ui-hover", "ui-popover-anchor":
                cursor = node.children.first { $0.layoutName != nil }
            case "ui-popover":
                cursor = node.popoverAnchor
            default: return
            }
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let index: Int
        if hasColumns {
            guard let tableColumn, let declared = declaredIndex[tableColumn.identifier] else { return nil }
            index = declared
        } else {
            index = 0
        }
        let rowNode = rowModel.node(at: row)
        if hasColumns, let anchor = table.rowView(atRow: row, makeIfNecessary: false) {
            bindAnchor(anchor, to: rowNode)
        }
        guard let node = rowNode else { return placeholder() }
        refreshFocusLoop()
        let key = ObjectIdentifier(node)
        if let held = cells[key] { return held.views[index] }

        if host?.shownView(node) == nil { host?.realize(node) }
        var views: [NSTableCellView] = []
        for _ in 0..<max(columns.count, 1) {
            let cell = FocusListCell()
            cell.list = self
            views.append(cell)
        }
        cells[key] = (node, views)
        refreshCell(node)
        return views[index]
    }

    /// Keep native cell identity when the engine edits or replaces a child.
    func refreshCell(_ row: Node) {
        guard let host, let held = cells[ObjectIdentifier(row)] else { return }
        let contents: [NSView?]
        if hasColumns {
            if let node = host.shownNode(row) {
                let children = node.name == "ui-row" ? node.children.filter { $0.layoutName != nil } : []
                guard children.count == columns.count else {
                    let list = host.byView[ObjectIdentifier(self)]?.id ?? 0
                    fatal("ui-list \(list): expected \(columns.count) element children in its row, got \(children.count)")
                }
                contents = children.map(host.shownView)
            } else {
                contents = Array(repeating: nil, count: columns.count)
            }
            refreshRowTooltips(row)
        } else {
            contents = [host.shownView(row)]
        }
        // Remove all changed children first. A moved child may be leaving
        // one cell and joining another in the same engine batch.
        for (cell, content) in zip(held.views, contents) where cell.subviews.first !== content {
            for old in cell.subviews {
                ownerWindow?.focusWillChange(in: old)
                old.removeFromSuperview()
            }
        }
        for (index, cell) in held.views.enumerated() {
            if let view = contents[index], view.superview !== cell { place(view, in: cell, at: index) }
        }
        if rowModel.windowed, estimate == 0, contents.contains(where: { $0 != nil }) {
            var height = 16.0
            for cell in held.views where !cell.subviews.isEmpty {
                host.window(of: row).work.fittingSize += 1
                height = max(height, Double(cell.fittingSize.height))
            }
            estimate = height
            table.rowHeight = CGFloat(height)
        }
    }

    private func place(_ view: NSView, in cell: NSTableCellView, at index: Int) {
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        let leading = view.leadingAnchor
        let trailing = view.trailingAnchor
        let left = cell.leadingAnchor
        let right = cell.trailingAnchor
        let horizontal: [NSLayoutConstraint]
        switch hasColumns ? columns[index].alignment : .natural {
        case .left:
            horizontal = [leading.constraint(equalTo: left, constant: 4),
                          trailing.constraint(lessThanOrEqualTo: right, constant: -4)]
        case .center:
            horizontal = [view.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                          leading.constraint(greaterThanOrEqualTo: left, constant: 4),
                          trailing.constraint(lessThanOrEqualTo: right, constant: -4)]
        case .right:
            horizontal = [leading.constraint(greaterThanOrEqualTo: left, constant: 4),
                          trailing.constraint(equalTo: right, constant: -4)]
        default:
            horizontal = [leading.constraint(equalTo: left, constant: 4),
                          trailing.constraint(equalTo: right, constant: -4)]
        }
        NSLayoutConstraint.activate(horizontal + [
            view.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
            view.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -4),
        ])
    }

    /// Keyboard access to the native column header operations.
    fileprivate func columnKeyDown(_ event: NSEvent) -> Bool {
        guard hasColumns else { return false }
        let modifiers = event.modifierFlags.intersection([.option, .control, .shift, .command])
        let selected = table.highlightedTableColumn
        let current = selected.map { table.column(withIdentifier: $0.identifier) }
        if event.keyCode == 49, modifiers == .option,
           let current, current >= 0, selected?.sortDescriptorPrototype != nil {
            if !event.isARepeat { pressColumn(at: current) }
            return true
        }
        guard event.keyCode == 123 || event.keyCode == 124 else { return false }
        guard modifiers == .option || modifiers == [.option, .shift] || modifiers == [.option, .command] else { return false }
        let direction = event.keyCode == 123 ? -1 : 1
        let last = table.numberOfColumns - 1
        let first = direction > 0 ? 0 : last
        let index = current ?? first
        switch modifiers {
        case .option:
            let next = current.map { min(last, max(0, $0 + direction)) } ?? first
            table.highlightedTableColumn = table.tableColumns[next]
            table.scrollColumnToVisible(next)
        case [.option, .shift] where table.allowsColumnReordering:
            let next = min(last, max(0, index + direction))
            table.highlightedTableColumn = table.tableColumns[index]
            if next != index { table.moveColumn(index, toColumn: next) }
            table.scrollColumnToVisible(next)
        case [.option, .command]:
            let column = table.tableColumns[index]
            guard column.resizingMask.contains(.userResizingMask) else { return true }
            table.highlightedTableColumn = column
            column.width = min(column.maxWidth, max(column.minWidth, column.width + CGFloat(direction * 8)))
            table.scrollColumnToVisible(index)
        default:
            return false
        }
        return true
    }

    func tableViewColumnDidMove(_ note: Notification) {
        saveColumnLayout()
        refreshFocusLoop()
    }

    func tableViewColumnDidResize(_ note: Notification) { saveColumnLayout() }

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
    /// Identify the row's root and table through any viewless row wrappers.
    func columnList(of row: Node) -> (ListBox, Node)? {
        guard row.name == "ui-row" else { return nil }
        var root = row
        while let parent = root.parent {
            if let list = parent.view as? ListBox, let word = parent.attrs["columns"], word != "one" {
                return (list, root)
            }
            switch parent.name {
            case "ui-hover", "ui-tooltip", "ui-popover-anchor": root = parent
            case "ui-popover" where parent.popoverAnchor === root: root = parent
            default: return nil
            }
        }
        return nil
    }

    func makeListView() -> NSView {
        let box = ListBox(host: self)
        box.setContentHuggingPriority(.init(1), for: .vertical)
        return box
    }
}
