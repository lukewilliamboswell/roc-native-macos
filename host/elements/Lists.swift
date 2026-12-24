// `ui-list`: a view-based NSTableView whose rows are the element's element
// children, as the engine inserts, removes and moves them.

import AppKit
import HostCore
import HostObserve
import RocABI

struct ListColumn {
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

    @MainActor
    static func declarations(_ word: String, owner: String) -> [Self] {
        if word == "one" { return [] }
        let lines = word.components(separatedBy: "\n")
        guard lines.first == "many", lines.count > 1 else {
            fatal("\(owner): expected at least one named column")
        }
        var identifiers = Set<NSUserInterfaceItemIdentifier>()
        return lines.dropFirst().map { line in
            guard let spec = Self(line) else { fatal("\(owner): malformed column declaration") }
            guard identifiers.insert(spec.identifier).inserted else {
                fatal("\(owner): duplicate column key \(Host.quote(spec.key))")
            }
            return spec
        }
    }

    @MainActor
    func makeColumn(allowSort: Bool) -> NSTableColumn {
        let column = NSTableColumn(identifier: identifier)
        column.headerCell.title = title
        column.headerCell.alignment = alignment
        column.minWidth = minimum
        column.maxWidth = maximum
        column.width = width
        column.resizingMask = resizable ? .userResizingMask : []
        if allowSort && sortable {
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
        }
        return column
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

extension NSTableView {
    /// The column highlight and resize shortcuts work in both tables and outlines.
    func handleColumnArrow(_ event: NSEvent) -> Bool {
        guard numberOfColumns > 0 else { return false }
        let modifiers = event.modifierFlags.intersection([.option, .control, .shift, .command])
        let current = highlightedTableColumn.map { column(withIdentifier: $0.identifier) }.flatMap { $0 >= 0 ? $0 : nil }
        guard event.keyCode == 123 || event.keyCode == 124 else { return false }
        guard modifiers == .option || modifiers == [.option, .shift] || modifiers == [.option, .command] else { return false }
        let direction = event.keyCode == 123 ? -1 : 1
        let last = numberOfColumns - 1
        let first = direction > 0 ? 0 : last
        let index = current ?? first
        switch modifiers {
        case .option:
            let next = current.map { min(last, max(0, $0 + direction)) } ?? first
            highlightedTableColumn = tableColumns[next]
            scrollColumnToVisible(next)
        case [.option, .shift] where allowsColumnReordering:
            let next = min(last, max(0, index + direction))
            highlightedTableColumn = tableColumns[index]
            if next != index { moveColumn(index, toColumn: next) }
            scrollColumnToVisible(next)
        case [.option, .command]:
            let column = tableColumns[index]
            guard column.resizingMask.contains(.userResizingMask) else { return true }
            highlightedTableColumn = column
            column.width = min(column.maxWidth, max(column.minWidth, column.width + CGFloat(direction * 8)))
            scrollColumnToVisible(index)
        default:
            return false
        }
        return true
    }
}

/// AppKit can recycle a row during a live scroll before its notification.
@MainActor
private final class FocusListCell: RegionCell {
    weak var list: ListBox?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window != nil {
            list?.cellWillLeaveWindow(self)
            list?.rememberFocus(whenRemoving: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// A row that the user acted on: where it was, and which it was if the list
/// held it.
@MainActor
struct ListPlace {
    let index: Int
    let node: Node?
    /// A row that was not held is known by its place alone.
    private let revision: Int
    /// The number by which a paged list's app knows the row, also when the list
    /// doesn't hold it any more.
    let number: String?

    init(_ index: Int, in rows: RowModel) {
        self.index = index
        node = rows.node(at: index)
        number = node.flatMap(rows.number(of:)).flatMap { $0.isEmpty ? nil : $0 }
        revision = rows.placesRevision
    }

    /// Where the row is now, or nil if it left or nothing can tell.
    func index(in rows: RowModel) -> Int? {
        if let node { return rows.index(of: node) }
        return revision == rows.placesRevision ? index : nil
    }

    /// A row that left the held rows of a longer list still has its place there.
    func keepsPlace(in rows: RowModel) -> Bool { revision == rows.placesRevision }
}

@MainActor
final class ListTable: NSTableView, RowTable {
    fileprivate weak var list: ListBox?
    let heights = RowHeights()

    override func layout() {
        super.layout()
        settleHeights { super.layout() }
    }

    override func scrollRowToVisible(_ row: Int) {
        super.scrollRowToVisible(row)
        keepInSight(row)
    }

    func height(ofRow row: Int) -> CGFloat { list?.height(ofRow: row) ?? rowHeight }
    func measured() { list?.measured() }

    /// AppKit asks for no layout when a reload leaves the table's size as it
    /// was, and would make the rows only when it draws.
    override func reloadData() {
        super.reloadData()
        needsLayout = true
        list?.rowViews.empty()
    }

    override func mouseDown(with event: NSEvent) {
        list?.tookPress()
        let hit = row(at: convert(event.locationInWindow, from: nil))
        var moved = false
        if let list {
            // An open edit ends first, and its turn can move the clicked row.
            guard let index = list.position(of: hit) else { return list.ignoreClick() }
            // It can move the table too, and leave another row at the pointer.
            moved = index != hit || row(at: convert(event.locationInWindow, from: nil)) != index
            list.noteEditorClick(event, row: index)
            if list.sendsGestures {
                if !list.press(event, at: index, moved: moved) { list.whileTracking(from: hit) { super.mouseDown(with: event) } }
                return
            }
            let command = event.modifierFlags.contains(.command)
            // AppKit reports a click only if it changes what is highlighted,
            // and an earlier gesture still waits to change that.
            if index >= 0, !list.allowsMultipleSelection, list.waits {
                window?.makeFirstResponder(self)
                list.select(row: index, gesture: command ? .command : .plain)
                if event.clickCount == 2 { list.activate(row: index) }
                return
            }
            if index < 0 || (!list.allowsMultipleSelection && index == selectedRow && command) {
                list.deselectAll()
                return
            }
            if list.allowsMultipleSelection, event.modifierFlags.contains(.shift) || command {
                window?.makeFirstResponder(self)
                // With both keys AppKit toggles the row.
                list.selectGesture(at: index, gesture: command ? .command : .shift)
                return
            }
            // Selection is synchronous. It can move or delete the row
            // before the second click activates it.
            let clicked = event.clickCount == 2 ? list.rowModel.node(at: index) : nil
            let selectedDoubleClick = clicked != nil && selectedRowIndexes.contains(index)
                && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            if selectedDoubleClick {
                window?.makeFirstResponder(self)
                // The second click of a pair selects the row again first.
                if list.allowsMultipleSelection { list.selectForOpening(at: index) }
                if let clicked { list.activate(clicked) }
                return
            }
            if moved {
                window?.makeFirstResponder(self)
                list.select(row: index, gesture: .plain)
                if let clicked { list.activate(clicked) }
                return
            }
        }
        // AppKit follows the drag in here and extends it from its own selection.
        if let list { list.whileTracking(from: hit) { super.mouseDown(with: event) } } else { super.mouseDown(with: event) }
    }

    override func selectAll(_ sender: Any?) { list?.selectAllFromResponder() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.selectAll(_:)) { return list?.handlesSelectAll == true }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if let list {
            if event.keyCode == 36 || event.keyCode == 76 {
                if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                   list.editSelection() { return }
                if list.sendsGestures { return list.send("activate") }
                if list.activateSelection() { return }
            }
            if list.selectionKeyDown(event) || list.columnKeyDown(event) { return }
            list.whileTyping { super.keyDown(with: event) }
            return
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
    fileprivate let rowViews = RowViewPool()
    private var cells: [ObjectIdentifier: (row: Node, section: Bool, views: [NSTableCellView])] = [:]
    private var columns: [ListColumn] = []
    // What decides which rows are shown, and whether to start again at the top.
    private var filter = ""
    private var returnsToTop = false
    /// How often AppKit asked for a row's view, for the test of long lists.
    private(set) var rowViewRequests = 0
    private var anchorRows: [ObjectIdentifier: Node] = [:]
    private var rowAnchors: [ObjectIdentifier: NSView] = [:]
    private var declaredIndex: [NSUserInterfaceItemIdentifier: Int] = [:]
    private var configured = false
    /// Where the person's column layout is kept, if the list remembers it.
    var savedColumnsKey: String?
    var hasColumns: Bool { !columns.isEmpty }
    private var quiet = false
    // The user holds the mouse on the rows. A turn can run meanwhile, and
    // showing the app's selection then would lose where the drag began.
    private var tracksMouse = false
    /// Where the press that AppKit follows began, while the row stays there.
    private var pressedRow: Press?
    private struct Press {
        let place: ListPlace, order: String?
    }
    /// Whether that row could be selected when it was pressed.
    private var pressSelects = false
    /// The row that starts with what the user types.
    private var typedRow: Int?
    private var reloadsAfterTracking = false
    /// Whether the user can select rows at all.
    private var selectable = true
    // Each gesture has a number, which the engine's answer names.
    private var gestures = 0
    /// The app has yet to decide the last gesture, which can take a worker's
    /// answer. The later input of the window waits behind it.
    private(set) var isUndecided = false
    private weak var undecided: InputStep?
    /// Where the last step went to. The app can decide the next one at once if it
    /// has that row, and asks a worker for every step if it hasn't.
    private var arriving: ListPlace?
    private var undecidedUntil: UInt64 = 0
    private var isStep = false
    private var undecidedTimer: Timer?
    /// Tells the wait of one gesture from those before it.
    private var decision = 0
    /// What the list waited for in vain. Until it comes, no gesture waits for that
    /// again: the window would be deaf for as long once more for each.
    private var overdue: Overdue?
    private enum Overdue {
        case answer, row(ListPlace)
    }
    /// A person thinks that a window is broken when it hears nothing for so long,
    /// and a worker that is well has read a list many times over.
    private static let longestDecision: UInt64 = 5_000_000_000
    private var answeredRow: Int?
    private var focusSyncQueued = false
    private var focusViewport = 0..<0
    private weak var editedField: EditableLabel?
    private weak var editedRow: Node?
    private var clickRevision = 0

    fileprivate func noteEditorClick(_ event: NSEvent, row index: Int) {
        clickRevision += 1
        guard event.clickCount == 1, index >= 0, selectedRows.contains(index),
              event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
              let row = rowModel.node(at: index), !isSectionHeader(row) else { return }
        let point = table.convert(event.locationInWindow, from: nil)
        let column = table.column(at: point)
        guard column >= 0, let view = table.view(atColumn: column, row: index, makeIfNecessary: false),
              let field = labels(in: view).first(where: { field in
                  canEdit(field) && (field.bounds.contains(field.convert(point, from: table))
                      || (field.superview === view && field.value.isEmpty))
              }) else { return }
        let revision = clickRevision
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) { [weak self, weak field, weak row] in
            guard let self, let field, let row, self.clickRevision == revision,
                  self.table.window?.firstResponder === self.table,
                  let index = self.rowModel.index(of: row), self.selectedRows.contains(index),
                  self.visibleRowRange().contains(index) else { return }
            _ = self.beginEdit(field)
        }
    }

    private func labels(in view: NSView) -> [EditableLabel] {
        if let field = view as? EditableLabel { return [field] }
        // A list nested inside an arbitrary cell owns its own editing.
        if view is ListBox { return [] }
        return view.subviews.flatMap(labels)
    }

    private func canEdit(_ field: EditableLabel) -> Bool {
        !field.locked && field.isEnabled && !field.isHiddenOrHasHiddenAncestor
    }

    fileprivate func editSelection() -> Bool {
        let index = selectedRow
        guard let row = rowModel.node(at: index), !isSectionHeader(row) else { return false }
        for column in 0..<table.numberOfColumns {
            if let cell = cellForEditing(row: index, column: column),
               let field = labels(in: cell).first(where: canEdit) {
                _ = beginEdit(field, row: index, column: column)
                return true
            }
        }
        return false
    }

    private func cellForEditing(row: Int, column: Int) -> NSView? {
        table.view(atColumn: column, row: row, makeIfNecessary: true)
            ?? tableView(table, viewFor: table.tableColumns[column], row: row)
    }

    func beginEdit(_ field: EditableLabel, row: Int? = nil, column: Int? = nil) -> Bool {
        let index = row ?? table.row(for: field)
        let displayedColumn = column ?? table.column(for: field)
        guard !field.locked, displayedColumn >= 0, let row = rowModel.node(at: index), !isSectionHeader(row),
              table.window != nil else { return false }
        clickRevision += 1
        if editedField === field, field.editor != nil { return true }
        editedField?.end()
        table.scrollColumnToVisible(displayedColumn)
        table.layoutSubtreeIfNeeded()
        attachEditorCell(field)
        if !field.begin(in: self, opening: {
            self.table.editColumn(displayedColumn, row: index, with: nil, select: true)
        }) {
            return false
        }
        editedField = field
        editedRow = row
        return true
    }

    private func attachEditorCell(_ field: EditableLabel) {
        guard field.window == nil, table.window != nil else { return }
        // AppKit can retain a detached row after interleaved row and
        // column moves. Invalidate the row cache before requesting its editor.
        editedField?.end()
        let wasQuiet = quiet
        quiet = true
        defer { quiet = wasQuiet }
        ownerWindow?.work.listReload += 1
        table.reloadData()
        showSelection(rowModel.selectedIndexes)
        table.layoutSubtreeIfNeeded()
    }

    func beginEdit(_ target: Node, in row: Node) -> Bool {
        guard let index = rowModel.index(of: row), let column = displayedColumn(containing: target, in: row) else {
            return false
        }
        guard let field = target.view as? EditableLabel else { return false }
        return beginEdit(field, row: index, column: column)
    }

    func endedEdit(_ field: EditableLabel) {
        guard editedField === field else { return }
        editedField = nil
        editedRow = nil
    }

    fileprivate func cellWillLeaveWindow(_ cell: NSView) {
        if !quiet, let editedField, editedField.isDescendant(of: cell) { editedField.end() }
    }

    func tabAfterEdit(_ field: EditableLabel, direction: Int) -> (@MainActor @Sendable () -> Void)? {
        guard let row = editedRow, let index = rowModel.index(of: row), let owner = ownerWindow,
              let cell = table.tableColumns.indices.first(where: { column in
                  guard let view = table.view(atColumn: column, row: index, makeIfNecessary: false) else { return false }
                  return field.isDescendant(of: view)
              }) else { return nil }
        let column = table.tableColumns[cell].identifier
        let focusRevision = owner.keyFocus.focusRevision
        // Keep the order until the commit returns. The row array shares
        // its storage until a structural edit, even in a large list.
        let rows = rowModel.rows
        let offset = index - rowModel.start
        let view = table.view(atColumn: cell, row: index, makeIfNecessary: false)
        var order = view.map { labels(in: $0) } ?? []
        if direction < 0 { order.reverse() }
        let following = order.drop(while: { $0 !== field }).dropFirst()
        return { [weak self, weak field] in
            guard let self, self.editedField == nil,
                  self.table.window?.firstResponder === self.table,
                  self.ownerWindow?.keyFocus.focusRevision == focusRevision else { return }
            if let current = self.rowModel.index(of: row) {
                self.advanceEdit(from: current, column: self.table.column(withIdentifier: column),
                                 field: field, following: following, direction: direction)
                return
            }
            // A filter can remove the source, either neighbor, and rows
            // ahead of them. Detached rows no longer have this parent.
            var next = offset + direction
            while rows.indices.contains(next) {
                let candidate = rows[next]
                if candidate.parent?.view === self, let current = self.rowModel.index(of: candidate) {
                    self.advanceEdit(from: current, column: nil, field: nil, following: [], direction: direction)
                    return
                }
                next += direction
            }
        }
    }

    private func advanceEdit(from index: Int, column: Int?, field: EditableLabel?,
                             following: ArraySlice<EditableLabel>, direction: Int) {
        let firstColumn = direction > 0 ? 0 : table.numberOfColumns - 1
        var row = index
        var col = column ?? firstColumn
        while let item = rowModel.node(at: row) {
            if !isSectionHeader(item) {
                while (0..<table.numberOfColumns).contains(col) {
                    if let cell = cellForEditing(row: row, column: col) {
                        var fields = labels(in: cell)
                        if direction < 0 { fields.reverse() }
                        if row == index, col == column {
                            // The commit can lock the source. Find its position
                            // before filtering for a destination that can edit.
                            if let current = fields.firstIndex(where: { $0 === field }) {
                                fields.removeFirst(current + 1)
                            } else {
                                // The source label itself was removed, but
                                // another editor in the same cell can survive.
                                let remaining = Set(following.map { ObjectIdentifier($0) })
                                fields.removeAll { !remaining.contains(ObjectIdentifier($0)) }
                            }
                        }
                        if let next = fields.first(where: canEdit) {
                            reveal(item)
                            if beginEdit(next, row: row, column: col) { return }
                        }
                    }
                    col += direction
                }
            }
            row += direction
            col = firstColumn
        }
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
            if self?.hasColumns == true { ownerWindow?.syncPopovers(measure: false) }
        }
    }

    fileprivate func rememberFocus(whenRemoving cell: NSView) {
        guard let ownerWindow, let view = ownerWindow.focusResponder, view !== editedField,
              view.isDescendant(of: cell) else { return }
        ownerWindow.focusWillChange(in: cell)
        refreshFocusLoop()
    }

    private func rememberFocusedRow() {
        guard let ownerWindow, let view = ownerWindow.focusResponder, view !== table, view !== editedField,
              view.isDescendant(of: table) else { return }
        let index = table.row(for: view)
        if index >= 0, let row = table.rowView(atRow: index, makeIfNecessary: false) {
            ownerWindow.focusWillChange(in: row)
            refreshFocusLoop()
        }
    }

    private func displayedColumn(containing target: Node, in row: Node) -> Int? {
        guard !isSectionHeader(row) else { return nil }
        guard hasColumns else { return 0 }
        guard let item = host?.shownNode(row) else { return nil }
        var child = target
        while let parent = child.parent, parent !== item { child = parent }
        guard let index = item.children.filter({ $0.layoutName != nil }).firstIndex(where: { $0 === child }),
              columns.indices.contains(index) else { return nil }
        return table.column(withIdentifier: columns[index].identifier)
    }

    func reveal(_ row: Node, containing target: Node? = nil) {
        guard let index = rowModel.index(of: row), index >= 0, index < rowCount else { return }
        let needsRow = !visibleRowRange().contains(index)
        if needsRow { table.scrollRowToVisible(index) }
        if let target, let column = displayedColumn(containing: target, in: row) {
            table.scrollColumnToVisible(column)
            _ = cellForEditing(row: index, column: column)
        } else if !needsRow {
            return
        }
        table.layoutSubtreeIfNeeded()
        if let field = target?.view as? EditableLabel { attachEditorCell(field) }
    }

    private var wheelInput: ObserveRunLoop.DeferredInput?
    private var dispatchingWheel = false
    private var liveWheelScroll = false
    private var reportInput: (origin: NSPoint, cause: ObserveRunLoop.DeferredInput)?
    /// A placeholder row's height: the first drawn row's.
    private var estimate: CGFloat = 0

    init(host: Host) {
        self.host = host
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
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
        columns = ListColumn.declarations(owner.attrs["columns"] ?? "one", owner: name)
        if hasColumns {
            table.removeTableColumn(table.tableColumns[0])
            table.headerView = NSTableHeaderView()
            table.columnAutoresizingStyle = .noColumnAutoresizing
            hasHorizontalScroller = true
            for (index, spec) in columns.enumerated() {
                declaredIndex[spec.identifier] = index
                table.addTableColumn(spec.makeColumn(allowSort: true))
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
            // A new style makes AppKit ask for the row count again. Answer
            // now, because `insertRows` adds to the count AppKit holds, and
            // RowModel publishes the first rows before it inserts them.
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
            if hasColumns {
                restoreColumnLayout(named: String(decoding: bytes.dropFirst(prefix.count), as: UTF8.self))
            }
        }
        switch owner.attrs["section-headers"] ?? "auto" {
        case "auto": table.floatsGroupRows = !rowModel.windowed
        case "floating": table.floatsGroupRows = true
        case "scrolling": table.floatsGroupRows = false
        default: fatal("\(name): unknown section-headers policy")
        }
        applySort(owner)
    }

    private func restoreColumnLayout(named name: String) {
        let key = LocalStorage.listColumnsPrefix + name
        // A line for each column in the order shown: its identifier, which
        // holds no tab or line break, and its width. Other text is ignored.
        var knownWidths: [String: Double] = [:]
        var knownOrder: [String] = []
        for line in (LocalStorage.current.get(key) ?? "").split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2, let width = Double(String(fields[1])), width.isFinite, width > 0 else { continue }
            let item = String(fields[0])
            knownOrder.append(item)
            knownWidths[item] = width
        }
        var seen = Set<String>()
        var order: [String] = []
        for item in knownOrder where declaredIndex[.init(item)] != nil {
            if seen.insert(item).inserted { order.append(item) }
        }
        for column in columns where seen.insert(column.identifier.rawValue).inserted {
            order.append(column.identifier.rawValue)
        }
        let widths = columns.map { column in
            guard let saved = knownWidths[column.identifier.rawValue] else { return column.width }
            return min(column.maximum, max(column.minimum, CGFloat(saved)))
        }

        // AppKit's own autosave can put a newly declared column between ones
        // that were saved, and restores a sort that Roc decides.
        for (index, item) in order.enumerated() {
            let current = table.column(withIdentifier: .init(item))
            if current != index { table.moveColumn(current, toColumn: index) }
            if let declared = declaredIndex[.init(item)] { table.tableColumns[index].width = widths[declared] }
        }
        savedColumnsKey = key
    }

    private func saveColumnLayout() {
        guard let key = savedColumnsKey else { return }
        let lines = table.tableColumns.map { "\($0.identifier.rawValue)\t\(Double($0.width))" }
        LocalStorage.current.set(key, lines.joined(separator: "\n"))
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
        // TODO(appkit-sort-direction)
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
        if isSectionHeader(row) { return children }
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
            rowModel.endWait()
            decide()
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
            wheelInput = canScroll ? host?.deferInput(in: window, wheel: event) : nil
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

    override func tile() {
        // Columns keep their widths beside a bar, so the rows keep their heights.
        if hasColumns { super.tile() } else { listTable.heights.keepBar(in: self, table) { super.tile() } }
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        let visible = visibleRowRange()
        if !quiet, !listTable.heights.isMoving, let field = editedField, let row = editedRow,
           let index = rowModel.index(of: row), !visible.contains(index) {
            field.end()
        }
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
    var selectedRows: IndexSet { table.selectedRowIndexes }
    var allowsMultipleSelection: Bool { table.allowsMultipleSelection }
    /// Whether the list itself works out what a gesture on several rows does.
    var ranges: Bool { allowsMultipleSelection && !sendsGestures }

    func configureSelection(_ mode: String) {
        let many: Bool
        switch mode {
        case "none", "one": many = false
        case "many": many = true
        default: fatal("ui-list: selection must be none, one or many, got \(mode)")
        }
        selectable = mode != "none"
        guard many != allowsMultipleSelection else { return }
        quiet = true
        defer { quiet = false }
        rowModel.endWait()
        rowModel.setAnchor(nil)
        table.allowsMultipleSelection = many
    }

    private func reloadRows() {
        let top = topRow()
        table.reloadData()
        if let top { scrollToTop(row: top.row, below: top.offset) }
    }

    /// The first row in sight, and how far its top is above the list's.
    private func topRow() -> (row: Int, offset: CGFloat)? {
        guard let row = visibleRowRange().first else { return nil }
        return (row, contentView.bounds.minY - table.rect(ofRow: row).minY)
    }

    /// A reload forgets the heights AppKit measured, so the rows above can
    /// change height. Keep the same row at the top.
    private func scrollToTop(row: Int, below offset: CGFloat) {
        guard row < rowCount else { return }
        var bounds = contentView.bounds
        let y = table.rect(ofRow: row).minY + offset
        guard y != bounds.minY else { return }
        bounds.origin.y = y
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
    }

    func visibleRowRange() -> Range<Int> {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0, visible.location >= 0, visible.location < rowCount else { return 0..<0 }
        return visible.location..<min(visible.location + visible.length, rowCount)
    }

    func visibleCells() -> [NSView] {
        var views: [NSView] = []
        let visible = visibleRowRange()
        if let floating = floatingSectionIndex, !visible.contains(floating),
           let row = rowModel.node(at: floating), let cell = cells[ObjectIdentifier(row)]?.views.first {
            views.append(cell)
        }
        for index in visible {
            if let row = rowModel.node(at: index), isSectionHeader(row) {
                if let cell = cells[ObjectIdentifier(row)]?.views.first { views.append(cell) }
            } else {
                for column in 0..<table.numberOfColumns {
                    if let cell = table.view(atColumn: column, row: index, makeIfNecessary: false) {
                        views.append(cell)
                    }
                }
            }
        }
        return views
    }

    var floatingSectionIndex: Int? {
        guard table.floatsGroupRows else { return nil }
        var floating: Int?
        table.enumerateAvailableRowViews { view, index in
            if view.isFloating && self.tableView(self.table, isGroupRow: index) { floating = index }
        }
        return floating
    }

    func preparedRowRange() -> Range<Int> {
        let visible = visibleRowRange()
        guard !visible.isEmpty else { return 0..<0 }
        let extra = visible.count + 4
        return max(visible.lowerBound - extra, 0)..<min(visible.upperBound + extra, rowCount)
    }

    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool {
        guard let shownRow = table.rowView(atRow: index, makeIfNecessary: false) else { return false }
        let section = expected.map(isSectionHeader) ?? false
        if shownRow.isGroupRowStyle != section { return true }
        let held = expected.flatMap { cells[ObjectIdentifier($0)]?.views }
        if section {
            return (shownRow.view(atColumn: 0) as? NSView) !== held?.first
        }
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

    func applyRowChange(_ change: RowBatchChange, selecting indexes: IndexSet) {
        let previous = quiet
        quiet = true
        defer { quiet = previous }
        let owner = host?.byView[ObjectIdentifier(self)]
        let workWindow = owner.flatMap { host?.window(of: $0) }
        let movingField: EditableLabel?
        let movingDraft: EditableLabel.DraftSnapshot?
        if let field = editedField, let row = editedRow, let index = rowModel.index(of: row),
           !isSectionHeader(row), movesEditor(field, to: index, in: change) {
            movingField = field
            movingDraft = field.beforeMoving()
        } else {
            movingField = nil
            movingDraft = nil
            if let field = editedField, let row = editedRow {
                if case .reloadAll = change { field.end() }
                else if rowModel.index(of: row) == nil || isSectionHeader(row) { field.end() }
            }
        }
        defer {
            if let movingField, let movingDraft, let row = editedRow {
                reveal(row)
                movingField.afterMoving(movingDraft)
            }
        }
        // Keep only the cells that still belong to this collection. The
        // explicit loop keeps the linker imports stable across Swift pins.
        if let owner {
            var gone: [ObjectIdentifier] = []
            for (key, entry) in cells where entry.row.parent !== owner { gone.append(key) }
            for key in gone { cells.removeValue(forKey: key) }
        }
        var refresh = IndexSet()
        var replace = IndexSet()
        switch change {
        case .reloadAll:
            rememberFocusedRow()
            refreshFocusLoop()
            wheelInput = nil
            reportInput = nil
            if tracksMouse {
                // A reload makes AppKit forget the drag. Show the rows in
                // place, and reload once the mouse is up.
                reloadsAfterTracking = true
                table.noteNumberOfRowsChanged()
                refresh = IndexSet(integersIn: preparedRowRange().clamped(to: 0..<rowCount))
            } else {
                workWindow?.work.listReload += 1
                reloadRows()
            }
        case .patch(let patches, let replacing):
            replace = replacing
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
        case .refreshRows(let indices, let replacing):
            refresh = indices
            replace = replacing
        case .none:
            break
        }
        if tracksMouse, !replace.isEmpty {
            // AppKit forgets a drag when the row under the press is taken out.
            reloadsAfterTracking = true
            refresh = refresh.union(replace)
            replace = []
        }
        if !replace.isEmpty || !refresh.isEmpty {
            rememberFocusedRow()
            refreshFocusLoop()
            if !replace.isEmpty {
                // A column reload does not ask AppKit to reevaluate group style
                // or retire a floating row. Reinsert the affected rows at the
                // same indexes so AppKit refreshes their native row roles.
                workWindow?.work.listRowReload += Int64(replace.count)
                table.beginUpdates()
                table.removeRows(at: replace, withAnimation: [])
                table.insertRows(at: replace, withAnimation: [])
                table.endUpdates()
            }
            for index in refresh {
                workWindow?.work.listRowReload += 1
                table.reloadData(forRowIndexes: IndexSet(integer: index), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
        }
        showSelection(indexes)
        showDrag()
        if returnsToTop {
            returnsToTop = false
            if rowModel.total > 0 { table.scrollRowToVisible(0) }
        }
    }

    /// A new filter starts its rows at the first one. The rows of the same
    /// batch are in place before the list scrolls. Only the scroll position
    /// changes: the user can still be typing in a search field.
    func showFilter(_ text: String) {
        guard filter != text else { return }
        filter = text
        // A list that is new with a filter shows no row yet.
        returnsToTop = table.numberOfRows > 0
        rowModel.positionsChanged()
    }

    private func movesEditor(_ field: EditableLabel, to index: Int, in change: RowBatchChange) -> Bool {
        switch change {
        case .patch(let patches, _):
            return patches.contains { patch in
                if case .move = patch { return true }
                return false
            }
        case .refreshRows(let indexes, let replacing):
            let previous = table.row(for: field)
            return previous >= 0 && (indexes.contains(previous) || replacing.contains(previous)
                || indexes.contains(index) || replacing.contains(index))
        default:
            return false
        }
    }

    fileprivate func tookPress() { host?.press?.reached(table) }

    /// Let AppKit follow a press until the mouse is up.
    ///
    /// AppKit waits after a click on a row it has highlighted, in case a second
    /// click comes, and reports no drag that ends with the rows it began with.
    /// Where several rows can be selected, take its highlights away first, so
    /// that it answers every press at once. Nothing is drawn in between.
    func whileTracking(from pressed: Int, _ track: () -> Void) {
        pressSelects = acceptsSelection && canSelect(pressed)
        if pressSelects {
            beginGesture()
            if allowsMultipleSelection || sendsGestures {
                quiet = true
                table.deselectAll(nil)
                quiet = false
            }
        }
        pressedRow = Press(place: ListPlace(pressed, in: rowModel), order: selectionOwner?.attrs["view-order"])
        tracksMouse = true
        track()
        tracksMouse = false
        pressedRow = nil
        let previous = quiet
        quiet = true
        defer { quiet = previous }
        if reloadsAfterTracking {
            reloadsAfterTracking = false
            ownerWindow?.work.listReload += 1
            reloadRows()
        }
        showSelection(rowModel.selectedIndexes)
    }

    fileprivate func whileTyping(_ type: () -> Void) {
        typedRow = nil
        type()
        // AppKit reports no change when it had highlighted the row already,
        // but the rows selected outside the window still have to go.
        if let row = typedRow, acceptsSelection {
            if sendsGestures { send("only", at: ListPlace(row, in: rowModel)) }
            else if allowsMultipleSelection { press(at: row) }
        }
        typedRow = nil
    }

    /// Type to select looks through the rows the list holds. AppKit's own
    /// search asks for a view of every row in the table, for up to a second.
    func tableView(_ tableView: NSTableView, nextTypeSelectMatchFromRow start: Int, toRow end: Int, for typed: String) -> Int {
        guard rowCount > 0 else { return -1 }
        let held = rowModel.start..<(rowModel.start + rowModel.rows.count)
        let first = held.contains(start) ? start : held.lowerBound
        for offset in 0..<held.count {
            let index = held.lowerBound + (first - held.lowerBound + offset) % held.count
            guard let row = rowModel.node(at: index), isSelectable(row), let text = row.firstText,
                  (text as NSString).range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]).location == 0
            else { continue }
            typedRow = index
            return index
        }
        return -1
    }

    func tableViewSelectionIsChanging(_ note: Notification) { showDrag() }

    /// AppKit can hold a heading in the range of a drag: the row that was pressed,
    /// or one that a turn made a heading. Highlight only what the drag sends.
    private func showDrag() {
        guard tracksMouse else { return }
        let held = table.selectedRowIndexes
        table.enumerateAvailableRowViews { [self] view, index in
            let shown = held.contains(index) && canSelect(index)
            if view.isSelected != shown { view.isSelected = shown }
        }
    }

    private func showSelection(_ indexes: IndexSet) {
        guard !tracksMouse, selectedRows != indexes else { return }
        if indexes.isEmpty { table.deselectAll(nil) }
        else { table.selectRowIndexes(indexes, byExtendingSelection: false) }
    }

    func reportWindow(_ window: RowWindow?, for owner: Node) {
        let input = reportInput
        reportInput = nil
        guard let window else { return }
        let origin = contentView.bounds.origin
        let cause = input.flatMap { $0.origin.x == origin.x && $0.origin.y == origin.y ? $0.cause : nil }
        host?.dispatch("window", at: owner, text: "\(window.start) \(window.count)", input: .deferred(cause), event: .passing)
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rowModel.total }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow index: Int) {
        if hasColumns { bindAnchor(rowView, to: rowModel.node(at: index)) }
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow index: Int) {
        if hasColumns { bindAnchor(rowView, to: nil) }
        rowViews.giveBack(rowView)
    }

    /// Look up an existing AppKit row without creating or retaining one.
    func rowAnchor(for row: Node, visible: Bool) -> NSView? {
        guard let anchor = rowAnchors[ObjectIdentifier(row)] else { return nil }
        if visible, !visibleRowRange().contains(table.row(for: anchor)),
           (anchor as? NSTableRowView)?.isFloating != true { return nil }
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

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        rowViews.take(selected: tableView.selectedRowIndexes.contains(row))
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        rowViewRequests += 1
        let rowNode = rowModel.node(at: row)
        let section = rowNode.map(isSectionHeader) ?? false
        let index: Int
        if hasColumns && !section {
            guard let tableColumn, let declared = declaredIndex[tableColumn.identifier] else { return nil }
            index = declared
        } else {
            index = 0
        }
        if hasColumns, let anchor = table.rowView(atRow: row, makeIfNecessary: false) {
            bindAnchor(anchor, to: rowNode)
        }
        // A row that became a heading during a drag is shown column by column
        // until AppKit can give it the whole row.
        if section, let tableColumn, tableColumn !== tableView.tableColumns.first(where: { !$0.isHidden }) { return nil }
        guard let node = rowNode else { return placeholder() }
        refreshFocusLoop()
        let key = ObjectIdentifier(node)
        if let held = cells[key], held.section == section {
            if let cell = held.views[index] as? RegionCell { listTable.heights.arrive(cell, in: table) }
            return held.views[index]
        }

        if host?.shownView(node) == nil { host?.realize(node) }
        var views: [NSTableCellView] = []
        for _ in 0..<(section ? 1 : max(columns.count, 1)) {
            let cell = FocusListCell()
            cell.list = self
            cell.onHeight = { [weak self, weak cell] in
                if let self, let cell { listTable.heights.check(cell, in: table) }
            }
            cell.onContent = { [weak self] in self?.listTable.heights.contentChanged() }
            listTable.heights.arrive(cell, in: table)
            views.append(cell)
        }
        cells[key] = (node, section, views)
        refreshCell(node)
        return views[index]
    }

    /// Keep native cell identity when the engine edits or replaces a child.
    func refreshCell(_ row: Node) {
        guard let host, let held = cells[ObjectIdentifier(row)],
              held.section == isSectionHeader(row) else { return }
        let contents: [(view: NSView, item: LayoutItem)?]
        if hasColumns {
            if let node = host.shownNode(row) {
                let children = node.name == "ui-row" ? node.children.filter { $0.layoutName != nil } : []
                let expected = held.section ? 1 : columns.count
                guard children.count == expected else {
                    let list = host.byView[ObjectIdentifier(self)]?.id ?? 0
                    if held.section {
                        fatal("ui-list \(list): expected 1 element child in its section header, got \(children.count)")
                    }
                    fatal("ui-list \(list): expected \(expected) element children in its row, got \(children.count)")
                }
                contents = children.map(host.layoutChild)
            } else {
                contents = Array(repeating: nil, count: held.views.count)
            }
            refreshRowTooltips(row)
        } else {
            contents = [host.layoutChild(row)]
        }
        // Remove all changed children first. A moved child may be leaving
        // one cell and joining another in the same engine batch.
        for (cell, content) in zip(held.views, contents) where cell.subviews.first !== content?.view {
            for old in cell.subviews {
                ownerWindow?.focusWillChange(in: old)
            }
            (cell as? RegionCell)?.release()
            cell.textField = nil
        }
        for (index, cell) in held.views.enumerated() {
            if let content = contents[index], content.view.superview !== cell, let cell = cell as? RegionCell {
                let own = hasColumns && !held.section
                let column = own ? table.tableColumn(withIdentifier: columns[index].identifier) : nil
                cell.hold(content.view, content.item, alignment: own ? columns[index].alignment : .natural,
                          width: column?.width ?? table.bounds.width)
                cell.textField = content.view as? EditableLabel
            }
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        ownerWindow?.work.rowHeight += 1
        return height(ofRow: row)
    }

    fileprivate func height(ofRow row: Int) -> CGFloat {
        let held = rowModel.node(at: row).flatMap { cells[ObjectIdentifier($0)] }
        return held.flatMap { listTable.tallest(of: $0.views) } ?? (estimate > 0 ? estimate : table.rowHeight)
    }

    /// The first row that is drawn gives the height of those not loaded.
    fileprivate func measured() {
        guard rowModel.windowed, estimate == 0 else { return }
        for row in visibleRowRange() {
            guard let node = rowModel.node(at: row), let held = cells[ObjectIdentifier(node)],
                  let height = listTable.tallest(of: held.views) else { continue }
            estimate = height
            table.rowHeight = height
            return listTable.heights.checkOthers()
        }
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
        return table.handleColumnArrow(event)
    }

    func tableViewColumnDidMove(_ note: Notification) {
        saveColumnLayout()
        refreshFocusLoop()
    }

    func tableViewColumnDidResize(_ note: Notification) { saveColumnLayout() }

    static let rowStateAttributes: Set<String> = ["selected", "kind"]

    static func isSectionWord(_ word: String?) -> Bool {
        switch word {
        case "section": return true
        case "item", nil: return false
        case let other?: fatal("ui-row: kind must be item or section, got \(other)")
        }
    }

    func isSectionHeader(_ row: Node) -> Bool {
        Self.isSectionWord(rowAttribute("kind", for: row))
    }

    func tableView(_ tableView: NSTableView, isGroupRow index: Int) -> Bool {
        isSectionHeader(at: index)
    }

    func isSectionHeader(at index: Int) -> Bool { rowModel.node(at: index).map(isSectionHeader) ?? false }

    /// A drag selects from the row that was pressed. AppKit forgets where the drag
    /// began when that row can't be selected any more, so it says until the release
    /// that a pressed row can, also when a turn makes it a heading. `sendDrag`
    /// leaves it out.
    private func startsDrag(at index: Int) -> Bool {
        guard tracksMouse, pressSelects, let node = pressedRow?.place.node else { return false }
        return rowModel.node(at: index) === node
    }

    func selectionTarget(for row: Node) -> Node? {
        guard isSelectable(row) else { return nil }
        host?.materialize(row)
        return host?.shownNode(row)
    }

    func selectionWord(for row: Node) -> String? {
        rowAttribute("selected", for: row)
    }

    func number(of row: Node) -> String? { rowAttribute("row-number", for: row) }

    /// Read a row signal without materializing a deferred view.
    private func rowAttribute(_ name: String, for row: Node) -> String? {
        guard let host else { return nil }
        guard let lazy = row.lazy else {
            guard let shown = host.shownNode(row), shown.name == "ui-row" else { return nil }
            return shown.attrs[name]
        }
        guard let shown = host.shownNode(lazy.template.root), shown.name == "ui-row" else { return nil }
        for (index, hole) in lazy.template.holes.enumerated() where hole.attr == name {
            var target = lazy.template.root
            for offset in hole.path { target = target.children[offset] }
            if target === shown { return lazy.values[index] }
        }
        return shown.attrs[name]
    }

    private func selectableTarget(for row: Node) -> Node? {
        guard !isSectionHeader(row), let target = host?.shownNode(row.lazy?.template.root ?? row),
              target.name == "ui-row", target.listeners["select"] != nil else { return nil }
        return target
    }

    /// The engine knows which rows of a list with gestures can be selected.
    func isSelectable(_ row: Node) -> Bool {
        sendsGestures ? !isSectionHeader(row) : selectableTarget(for: row) != nil
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool {
        selectable && (canSelect(index) || startsDrag(at: index))
    }

    /// A row that is not loaded can turn out to be one.
    private func canSelect(_ index: Int) -> Bool { rowModel.node(at: index).map(isSelectable) ?? true }

    private var acceptsSelection: Bool {
        selectable && !quiet && host?.turnQueue.applying == false
    }

    private var selectionOwner: Node? { host?.byView[ObjectIdentifier(self)] }

    /// AppKit's highlights changed. A press or a key means these rows and no
    /// others. An accessibility client can add rows to those it reads or take
    /// some out. While one of those stays, so do the rows outside the window.
    /// Otherwise it names a new selection, and no row that nothing announced
    /// may stay in it.
    func tableViewSelectionDidChange(_ note: Notification) {
        guard acceptsSelection else { return }
        var next = selectedRows
        let pressing = tracksMouse, press = pressedRow, typed = typedRow != nil
        // A turn during a drag can give the row another place.
        let pressedNode = pressedRow.map(\.place).flatMap { rowModel.node(at: $0.index) === $0.node ? $0 : nil }
        let replaces = tracksMouse || typedRow != nil || !allowsMultipleSelection
        typedRow = nil
        // The drag is over. A handler's own answer can show again.
        tracksMouse = false
        let shown = rowModel.selectedIndexes
        // Restore the app's answer before running any selection handlers.
        quiet = true
        showSelection(shown)
        quiet = false
        if pressing, !sendsGestures, !next.isEmpty {
            var kept = IndexSet()
            for index in next where canSelect(index) { kept.insert(index) }
            next = kept
            // The person pressed only a row that means nothing now.
            if next.isEmpty { return }
        }
        if sendsGestures {
            if pressing || typed { sendDrag(over: next, from: press) } else { sendChange(from: shown, to: next) }
            return
        }
        let removed = shown.subtracting(next)
        let renews = removed.count == shown.count
        let places = positions(of: next, next.subtracting(shown), removed)
        inOrder { [self] in
            let (next, added, removed) = places()
            change(to: next, added: added, removed: removed, renews: renews, replaces: replaces, pressing: pressing, from: pressedNode)
        }
    }

    private func change(to next: IndexSet, added: IndexSet, removed: IndexSet, renews: Bool, replaces: Bool, pressing: Bool,
                        from pressedNode: ListPlace?) {
        beginGesture()
        if !replaces {
            if next.isEmpty, handlesDeselect {
                clearSelection()
            } else if renews {
                send(.replaced(next), anchor: rowModel.selection.firstOfLastBlock(next))
            } else {
                let change = SelectionAsk.changed(added: added, removed: removed)
                var after = rowModel.selection
                after.apply(change)
                send(change, anchor: rowModel.selection.firstOfLastBlock(added) ?? after.heldAnchor)
            }
        } else if next.isEmpty {
            // The rows can go while the mouse is down. The user asked for
            // nothing then.
            if !pressing { clearSelection() }
        } else {
            let rows = next.subtracting(rowModel.selection.blocked)
            guard !rows.isEmpty else { return }
            let pressed = pressedNode.flatMap { position(of: $0.node, from: $0.index) }
            let anchor = pressed.flatMap { rows.contains($0) ? $0 : nil } ?? rows.first
            send(.replaced(rows), anchor: anchor)
        }
    }

    /// AppKit extends and moves its own highlights, which lack the rows
    /// outside the window, so the list answers every arrow itself.
    fileprivate func selectionKeyDown(_ event: NSEvent) -> Bool {
        if sendsGestures { return acceptsSelection && sendKey(event) }
        guard allowsMultipleSelection, acceptsSelection else { return false }
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        switch event.keyCode {
        case 125, 126:
            let down = event.keyCode == 125
            inOrder { [self] in
                beginGesture()
                moveSelection(down ? 1 : -1, extends: modifiers.contains(.shift), toEnd: modifiers.contains(.option))
            }
            return true
        case 49 where modifiers == .shift:
            guard !event.isARepeat else { return true }
            inOrder { [self] in
                beginGesture()
                guard let move = rowModel.selection.toggleLead(from: rowModel.anchorRow) else { return }
                table.scrollRowToVisible(move.shows)
                send(move.ask, anchor: move.anchor,
                     takingOut: rowModel.selection.selected.contains(move.shows) ? move.shows : nil)
            }
            return true
        default:
            return false
        }
    }

    /// A gesture that reads the ends of a block starts again when the app changes
    /// the rows or the selection. All input of the window waits behind it, so it
    /// gives up on a list that changes faster than it reads.
    private func startsAgain(since start: Int) -> Bool { rowModel.selection.forgotten - start < 3 }

    private func moveSelection(_ direction: Int, extends: Bool, toEnd: Bool, since: Int? = nil) {
        let start = since ?? rowModel.selection.forgotten
        let anchor = rowModel.anchorRow
        let step = !extends ? rowModel.selection.move(from: anchor, direction, toEnd: toEnd)
            : toEnd ? rowModel.selection.extendToEnd(from: anchor, direction)
            : rowModel.selection.extend(from: anchor, direction)
        let missing: Int, reads: Bool
        switch step {
        case .none: return
        case .anchored(let row):
            rowModel.setAnchor(row)
            return
        case .move(let move):
            table.scrollRowToVisible(move.shows)
            guard case .replaced(let rows) = move.ask, rows.count == 1, rowModel.node(at: move.shows) == nil else {
                return send(move.ask, anchor: move.anchor)
            }
            (missing, reads) = (move.shows, false)
        case .reads(let row): (missing, reads) = (row, true)
        case .needs(let row):
            table.scrollRowToVisible(row)
            (missing, reads) = (row, false)
        }
        guard startsAgain(since: start) else { return ignoreWaitingGesture() }
        arrival(of: missing, readsOn: reads && since != nil, isKey: true) { [weak self] in
            guard let self, self.acceptsSelection else { return }
            self.beginGesture()
            self.moveSelection(direction, extends: extends, toEnd: toEnd, since: start)
        }
    }

    /// Start a gesture on the rows as they are once an open edit has had its
    /// turn. A row found before this needs `position(of:)`.
    private func beginGesture() {
        host?.finishEdit()
        rowModel.beginGesture()
    }

    /// Where the row at `index` is once an open edit has had its turn, or nil
    /// if that turn took it away. A row that has not loaded keeps its place.
    fileprivate func position(of index: Int) -> Int? {
        let row = rowModel.node(at: index)
        host?.finishEdit()
        return position(of: row, from: index)
    }

    /// Do this after the gestures before it, which can wait for a row.
    private func inOrder(_ body: @escaping @MainActor @Sendable () -> Void) {
        host?.inOrder(of: self) { [self] in
            if selectionOwner == nil { ignoreClick() } else { body() }
        }
    }

    /// Whether a gesture before this one waits for its row.
    fileprivate var waits: Bool { host?.waits(in: self) == true }

    func keepPlace(_ gesture: @escaping @MainActor @Sendable () -> Void) -> InputStep? { host?.keepPlace(of: self, gesture) }

    func release(_ step: InputStep) { host?.release(step) }

    func ignoreWaitingGesture() { host?.ignore("select", .notLoaded, in: ownerWindow) }

    fileprivate func ignoreClick() { host?.ignore("select", .elementLeft, in: ownerWindow) }

    private func position(of row: Node?, from index: Int) -> Int? {
        guard let row else { return index }
        return rowModel.index(of: row)
    }

    /// Where these rows are once the input before this gesture has had its turn.
    private func positions(of first: IndexSet, _ second: IndexSet, _ third: IndexSet) -> () -> (IndexSet, IndexSet, IndexSet) {
        guard let host, host.typing else { return { (first, second, third) } }
        let sets = [first, second, third].map { rows in rows.map { ListPlace($0, in: rowModel) } }
        return { [rowModel] in
            let places = sets.map { rows in IndexSet(rows.compactMap { $0.index(in: rowModel) }.filter { $0 < rowModel.total }) }
            return (places[0], places[1], places[2])
        }
    }

    private func extendSelection(to index: Int, since: Int? = nil) {
        let start = since ?? rowModel.selection.forgotten
        guard let anchor = rowModel.selection.anchorForRange(rowModel.anchorRow) else { return press(at: index) }
        switch rowModel.selection.extend(from: anchor, to: index) {
        case .move(let move): send(move.ask, anchor: move.anchor)
        case .reads(let row):
            guard startsAgain(since: start) else { return ignoreWaitingGesture() }
            let clicked = rowModel.node(at: index), places = rowModel.placesRevision
            arrival(of: row, readsOn: since != nil) { [weak self] in
                guard let self, self.acceptsSelection else { return }
                self.beginGesture()
                // The clicked row can leave the window when the end of a block is far from it.
                let held = self.position(of: clicked, from: index)
                guard let index = held ?? (places == self.rowModel.placesRevision ? index : nil) else { return self.ignoreClick() }
                guard self.tableView(self.table, shouldSelectRow: index) else { return }
                self.extendSelection(to: index, since: start)
            }
        case .none, .needs, .anchored: press(at: index)
        }
    }

    /// Go on with a gesture once the list holds a row. A screenful around it
    /// is enough, and keeps the rows in sight if it is next to them. A gesture that
    /// reads on asks only for rows that the list doesn't know.
    private func arrival(of row: Int, readsOn: Bool = false, isKey: Bool = false, _ perform: @escaping @MainActor @Sendable () -> Void) {
        let near = visibleRowRange().count + RowModel.overscan
        let rows = readsOn ? rowModel.selection.unknownRows(from: row, count: 2 * near) : max(row - near, 0)...min(row + near, rowCount - 1)
        rowModel.requestRange(rows, isKey: isKey, deliver: perform)
    }

    private func press(at index: Int) {
        beginGesture()
        guard !rowModel.selection.blocked.contains(index) else { return }
        send(.replaced(IndexSet(integer: index)), anchor: index)
    }

    fileprivate func selectGesture(at index: Int, gesture: RowSelectionGesture) {
        guard acceptsSelection, tableView(table, shouldSelectRow: index) else { return }
        let place = ListPlace(index, in: rowModel)
        if sendsGestures { return send(verb(for: gesture), at: place) }
        inOrder { [self] in
            guard let index = place.index(in: rowModel) else { return ignoreClick() }
            select(at: index, gesture: gesture)
        }
    }

    /// The second click of a pair selects a row that is not the only one
    /// selected again. Several rows open together.
    fileprivate func selectForOpening(at index: Int) {
        let place = ListPlace(index, in: rowModel)
        inOrder { [self] in
            guard let index = place.index(in: rowModel) else { return ignoreClick() }
            if !selectedRows.contains(index) || selectedRows.count == 1 { select(at: index, gesture: .plain) }
        }
    }

    private func select(at index: Int, gesture: RowSelectionGesture) {
        guard acceptsSelection, tableView(table, shouldSelectRow: index) else { return }
        beginGesture()
        switch gesture {
        case .shift: extendSelection(to: index)
        case .command:
            guard rowModel.node(at: index) != nil else {
                rowModel.setAnchor(nil)
                selectPlaceholder(at: index, toggling: true)
                return
            }
            let move = rowModel.selection.toggle(index)
            send(move.ask, anchor: move.anchor)
        case .plain:
            press(at: index)
        }
    }

    // MARK: Gestures
    //
    // The engine keeps the selection of a `table_list`. The list sends what the
    // user did, one event for each click and key press, and shows the rows that
    // the engine then says are selected.

    fileprivate var sendsGestures: Bool { selectionOwner?.listeners["gesture"] != nil }

    private func verb(for gesture: RowSelectionGesture) -> String {
        switch gesture {
        case .plain: "only"
        case .shift: allowsMultipleSelection ? "extend" : "only"
        case .command: allowsMultipleSelection ? "toggle" : "toggle-alone"
        }
    }

    /// Send a gesture on the row that the user saw at a place. An open edit and
    /// the input that waits have their turns first, and can move the row.
    /// A paged list's app is told which row it was, or that nobody can know that.
    fileprivate func send(_ verb: String, at place: ListPlace? = nil, by steps: Int64? = nil) {
        host?.inOrder(of: self) { [self] in
            guard let host, let owner = selectionOwner else { return ignoreClick() }
            var order = owner.attrs["view-order"] ?? "0", at: Int?, number: String?
            if let place {
                at = place.index(in: rowModel)
                if at == nil, owner.attrs["view-order"] == nil {
                    at = place.index
                    if !place.keepsPlace(in: rowModel) { (order, number) = ("1", place.number) }
                }
                guard let at, at >= 0, order == "1" || at < rowModel.total else { return ignoreClick() }
            }
            gestures += 1
            var hopes = true
            if case .answer? = overdue { hopes = false }
            isUndecided = owner.attrs["view-order"] == nil && hopes
            isStep = steps != nil
            let words = [String(gestures), order, verb] + [at.map(String.init), steps.map(String.init), number].compactMap { $0 }
            host.dispatch("gesture", at: owner, text: words.joined(separator: " "))
            if isUndecided { waitForDecision() }
        }
    }

    private func waitForDecision() {
        decision += 1
        // The host also ends the wait, when nothing is left that can answer.
        undecided = host?.keepPlace(of: self) { [weak self, decision] in
            guard let self, self.decision == decision else { return }
            undecided = nil
            decide()
        }
        guard undecided != nil else { return isUndecided = false }
        undecidedUntil = zl_clock() + Self.longestDecision
        endDecision(after: Self.longestDecision)
    }

    private func endDecision(after time: UInt64) {
        undecidedTimer?.invalidate()
        let timer = Timer(timeInterval: HostClock.seconds(time), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endOverdueDecision() }
        }
        RunLoop.main.add(timer, forMode: .common)
        undecidedTimer = timer
    }

    /// The input behind the last gesture goes on.
    private func decide() {
        isUndecided = false
        arriving = nil
        undecidedTimer?.invalidate()
        undecidedTimer = nil
        guard let step = undecided else { return }
        undecided = nil
        host?.release(step)
    }

    /// A job that never ends must not leave the window deaf. A command behind the
    /// gesture then finds that the selection still waits.
    func endOverdueDecision() {
        guard undecided != nil, let host else { return }
        let now = zl_clock()
        // The timer and this clock don't have to agree.
        guard now >= undecidedUntil else { return endDecision(after: undecidedUntil - now) }
        (ownerWindow ?? host.primaryWindow).work.gestureOverdue += 1
        if !isUndecided, let arriving {
            overdue = .row(arriving)
            Observe.current?.log("notice", "The app did not load the row that a key went to within 5 seconds, so the input behind it went on.")
        } else {
            overdue = .answer
            Observe.current?.log("notice", "The app did not decide a gesture on a list within 5 seconds, so the input behind it went on.")
        }
        decide()
    }

    private func isMissing(_ place: ListPlace) -> Bool {
        place.keepsPlace(in: rowModel) && place.index < rowModel.total && rowModel.node(at: place.index) == nil
    }

    /// A click that needs no drag. AppKit follows any other, unless the row has
    /// `moved` away from the pointer.
    fileprivate func press(_ event: NSEvent, at index: Int, moved: Bool) -> Bool {
        guard acceptsSelection else { return false }
        guard index >= 0 else {
            send("nothing")
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let gesture: RowSelectionGesture = modifiers.contains(.command) ? .command
            : modifiers.contains(.shift) && allowsMultipleSelection ? .shift : .plain
        let opens = event.clickCount == 2 && modifiers.isEmpty
        guard gesture != .plain || opens || moved else { return false }
        let place = ListPlace(index, in: rowModel)
        table.window?.makeFirstResponder(table)
        send(opens ? "activate" : verb(for: gesture), at: place)
        return true
    }

    private func sendKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let extends = allowsMultipleSelection && modifiers.contains(.shift)
        switch event.keyCode {
        case 125, 126:
            // The app can use an arrow with Command or Control for itself.
            guard modifiers.isDisjoint(with: [.command, .control]) else { return true }
            let down = event.keyCode == 125
            // The engine counts rows that can be selected, and stops at the ends.
            let steps: Int64 = modifiers.contains(.option) ? .max : 1
            send(extends ? "extend-step" : "step", by: down ? steps : -steps)
            return true
        case 49 where modifiers == .shift && allowsMultipleSelection:
            if !event.isARepeat { send("toggle") }
            return true
        default:
            return false
        }
    }

    /// The rows that AppKit highlighted at the release, a click included. A turn
    /// during the drag can have moved or taken away the row under the press.
    private func sendDrag(over highlighted: IndexSet, from press: Press?) {
        let rows = highlighted as NSIndexSet
        // A row that the drag scrolled out of the held rows kept its place in the
        // same order. It can be held again by now, as another node.
        let pressed = press.flatMap { press -> Int? in
            press.place.index(in: rowModel) ?? (press.order.map { $0 == selectionOwner?.attrs["view-order"] } ?? press.place.keepsPlace(in: rowModel)
                ? press.place.index : nil)
        }
        // A click means its row, wherever that is now. The app of a paged list can
        // know where that is when the list doesn't hold it any more.
        if let press, press.order == nil, pressed == nil {
            send("only", at: press.place)
            let end = rows.firstIndex < press.place.index ? rows.firstIndex : rows.lastIndex
            if allowsMultipleSelection, end != NSNotFound, end != press.place.index { send("extend", at: ListPlace(end, in: rowModel)) }
            return
        }
        if let press, highlighted.count == 1, highlighted.first == press.place.index {
            guard let pressed, !isSectionHeader(at: pressed) else { return ignoreClick() }
            return send("only", at: ListPlace(pressed, in: rowModel))
        }
        // Only the two ends count, so look for a row from each.
        let goesUp = pressed == rows.lastIndex
        let refused = { (row: Int) in row != NSNotFound && (row >= self.rowModel.total || self.isSectionHeader(at: row)) }
        var first = rows.firstIndex, last = rows.lastIndex
        while refused(first) { first = rows.indexGreaterThanIndex(first) }
        guard first != NSNotFound else { return ignoreClick() }
        while refused(last) { last = rows.indexLessThanIndex(last) }
        // The next range starts where the user pressed, at one end of this one.
        let start = ListPlace(goesUp ? last : first, in: rowModel)
        let end = ListPlace(goesUp ? first : last, in: rowModel)
        send("only", at: start)
        if allowsMultipleSelection, first < last { send("extend", at: end) }
    }

    /// An assistive app sets the rows that it wants selected among those that
    /// it reads. While one of the selected rows stays, so do the rows that are
    /// not loaded.
    private func sendChange(from shown: IndexSet, to next: IndexSet) {
        let removed = shown.subtracting(next)
        guard let first = next.first else { return send("nothing") }
        let last = (next as NSIndexSet).lastIndex
        let places = { [rowModel] (rows: IndexSet) in rows.map { ListPlace($0, in: rowModel) } }
        guard allowsMultipleSelection else { return send("only", at: ListPlace(first, in: rowModel)) }
        if removed.count == shown.count {
            let rest = places(next.subtracting(IndexSet(integer: first)))
            let end = ListPlace(last, in: rowModel)
            send("only", at: ListPlace(first, in: rowModel))
            if next.count == last - first + 1 {
                if last > first { send("extend", at: end) }
            } else {
                for place in rest { send("toggle", at: place) }
            }
        } else {
            for place in places(removed) + places(next.subtracting(shown)) { send("toggle", at: place) }
        }
    }

    /// The engine's answer to a gesture: its number, and the place of the row
    /// that it went to. Only a gesture is answered, so a sort or a search
    /// never scrolls the list.
    func answer(_ text: String) {
        let words = text.split(separator: " ")
        guard words.count == 1 || words.count == 2, let number = Int(words[0]) else {
            fatal("ui-list: \(Host.quote(text)) answers no gesture")
        }
        // A view made again for the same list has sent none of the old ones.
        answeredRow = number == gestures && words.count == 2 ? Int(words[1]) : nil
        if number == gestures { isUndecided = false }
        if case .answer? = overdue { overdue = nil }
    }

    /// Show the row that a gesture went to, once the batch's rows are in place.
    func showAnswer() {
        if case .row(let row)? = overdue, !isMissing(row) { overdue = nil }
        if let row = answeredRow {
            answeredRow = nil
            if row < rowCount { table.scrollRowToVisible(row) }
            if isStep, undecided != nil, overdue == nil { arriving = ListPlace(row, in: rowModel) }
        }
        guard !isUndecided, undecided != nil, arriving.map(isMissing) != true else { return }
        decide()
    }

    private var handlesDeselect: Bool { selectionOwner?.listeners["deselect"] != nil }

    private func clearSelection() {
        guard handlesDeselect, let owner = selectionOwner else { return }
        rowModel.setAnchor(nil)
        if allowsMultipleSelection { rowModel.selection.apply(.replaced(IndexSet())) }
        host?.dispatch("deselect", at: owner)
        rowModel.gestureEnded()
    }

    /// Ask the app for one change of its selection. A single held row answers
    /// for itself, and several rows go to the list as one event. The app keeps
    /// rows the list doesn't hold, so only the change can say what happens to
    /// them.
    ///
    /// The positions describe the rows of the last batch. `beginGesture` has
    /// ended an open edit and run what waited, so no turn runs between reading
    /// them and the turn that receives them. The engine checks that against the
    /// order the batch named, if it named one.
    private func send(_ ask: SelectionAsk, anchor: Int?, takingOut lead: Int? = nil) {
        guard let host, let owner = selectionOwner else { return }
        if case .replaced(let rows) = ask, rows.count == 1, let row = rows.first, rowModel.node(at: row) == nil {
            // Ask once the row arrives and turns out not to be a heading.
            rowModel.setAnchor(nil)
            selectPlaceholder(at: row, toggling: false)
            return
        }
        rowModel.setAnchor(allowsMultipleSelection ? anchor : nil)
        if allowsMultipleSelection { rowModel.selection.apply(ask, takingOut: lead) }
        defer { rowModel.gestureEnded() }
        var lines = owner.attrs["view-order"].map { ["order \($0)"] } ?? []
        let single: (row: Int, change: SelectionChange)?
        switch ask {
        case .replaced(let rows):
            single = rows.count == 1 ? rows.first.map { ($0, .replaced) } : nil
            lines.append("replaced \(rowModel.total)")
            appendRuns(of: rows, "", to: &lines)
        case .changed(let added, let removed):
            let count = added.count + removed.count
            guard count > 0 else { return }
            single = count > 1 ? nil : added.first.map { ($0, .added) } ?? removed.first.map { ($0, .removed) }
            lines.append("changed \(rowModel.total)")
            appendRuns(of: added, "added ", to: &lines)
            appendRuns(of: removed, "removed ", to: &lines)
        }
        if let single, let event = selectionEvent(at: single.row, single.change) {
            host.send(event.node, event.handler, event.payload, sheetID: event.sheetID)
            return
        }
        guard owner.listeners["select-range"] != nil else {
            fatal("ui-list: a list that selects many rows needs a select-range handler")
        }
        host.dispatch("select-range", at: owner, text: lines.joined(separator: "\n"))
    }

    /// Step from run to run, however many rows they hold.
    private func appendRuns(of rows: IndexSet, _ verb: String, to lines: inout [String]) {
        let set = rows as NSIndexSet
        let gaps = IndexSet(integersIn: 0..<rowModel.total).subtracting(rows) as NSIndexSet
        var first = set.firstIndex
        while first != NSNotFound {
            let gap = gaps.indexGreaterThanIndex(first)
            let end = gap == NSNotFound ? rowModel.total : gap
            lines.append("\(verb)\(first) \(end - first)")
            first = set.indexGreaterThanOrEqual(to: end)
        }
    }

    private func selectionEvent(at index: Int, _ change: SelectionChange) -> QueuedEvent? {
        guard let host, let row = rowModel.node(at: index), let target = selectableTarget(for: row),
              let handler = target.listeners["select"]?.handler,
              let id = host.route(row.lazy == nil ? target : row) else { return nil }
        return QueuedEvent(node: id, handler: handler, payload: Array(change.rawValue.utf8),
                           sheetID: host.controlWindow(of: row).sheetID)
    }

    private func selectPlaceholder(at index: Int, toggling: Bool) {
        rowModel.selectPlaceholder(index) { [weak host, weak self] target in
            guard let self, self.acceptsSelection, target.listeners["select"] != nil else { return }
            self.beginGesture()
            guard let arrived = self.rowIndex(of: target) else { return }
            // The row may have moved while loading. Toggle the selection
            // the app sent with it, just as for a click on a held row.
            let change: SelectionChange = !toggling ? .replaced
                : self.rowModel.selection.selected.contains(arrived) ? .removed : .added
            if self.allowsMultipleSelection {
                let move = toggling ? self.rowModel.selection.toggle(arrived)
                    : ListSelection.Move(ask: .replaced(IndexSet(integer: arrived)), anchor: arrived, shows: arrived)
                self.rowModel.setAnchor(move.anchor)
                self.rowModel.selection.apply(move.ask)
            }
            host?.dispatch("select", at: target, text: change.rawValue)
            rowModel.gestureEnded()
        }
    }

    func requestSelectAll() { table.selectAll(nil) }

    fileprivate var handlesSelectAll: Bool {
        allowsMultipleSelection && (sendsGestures || selectionOwner?.listeners["select-all"] != nil)
    }

    fileprivate func selectAllFromResponder() {
        guard acceptsSelection, handlesSelectAll, let owner = selectionOwner else { return }
        if sendsGestures { return send("everything") }
        inOrder { [self] in
            beginGesture()
            rowModel.selection.applySelectAll()
            host?.dispatch("select-all", at: owner)
            rowModel.gestureEnded()
        }
    }

    @objc private func doubleClick() { activate(row: table.clickedRow) }

    @discardableResult
    fileprivate func activateSelection() -> Bool { dispatchActivation(row: selectedRow) }

    fileprivate func activationTarget(row index: Int) -> Node? {
        guard let host, !host.turnQueue.applying, let row = rowModel.node(at: index),
              !isSectionHeader(row) else { return nil }
        host.materialize(row)
        guard let target = host.shownNode(row), target.listeners["activate"] != nil else { return nil }
        return target
    }

    @discardableResult
    private func dispatchActivation(row index: Int) -> Bool {
        if index >= 0, rowModel.node(at: index) == nil { host?.ignore("activate", .notLoaded, in: ownerWindow) }
        guard let host, let target = activationTarget(row: index) else { return false }
        host.dispatch("activate", at: target)
        return true
    }

    func activate(row: Int) {
        let place = ListPlace(row, in: rowModel)
        if sendsGestures {
            if acceptsSelection { send("activate", at: place) }
            return
        }
        inOrder { [self] in
            guard let row = place.index(in: rowModel) else { return ignoreClick() }
            dispatchActivation(row: row)
        }
    }

    func deselectAll() {
        guard acceptsSelection else { return }
        if sendsGestures { return send("nothing") }
        inOrder { [self] in
            beginGesture()
            // The selected row can be outside the window, so always tell the app.
            clearSelection()
        }
    }

    static let placeholderID = NSUserInterfaceItemIdentifier("placeholder")

    /// A row outside the window, until the window reaches it: an empty cell.
    private func placeholder() -> NSView {
        let cell = NSTableCellView()
        cell.identifier = ListBox.placeholderID
        // VoiceOver reads the row's position. Say why it has no text.
        cell.setAccessibilityLabel("Loading")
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
    func select(row index: Int, gesture: RowSelectionGesture) {
        guard acceptsSelection, let at = position(of: index), at >= 0, at < rowCount,
              tableView(table, shouldSelectRow: at) else { return }
        rememberFocusedRow()
        wheelInput = nil
        reportInput = nil
        table.scrollRowToVisible(at)
        if waits, !sendsGestures {
            let place = ListPlace(at, in: rowModel)
            return inOrder { [self] in
                guard let at = place.index(in: rowModel) else { return ignoreClick() }
                select(row: at, gesture: gesture)
            }
        }
        if sendsGestures, gesture == .command || (allowsMultipleSelection && gesture == .shift) {
            selectGesture(at: at, gesture: gesture)
        } else if !allowsMultipleSelection, gesture == .command, at == selectedRow {
            deselectAll()
        } else if allowsMultipleSelection && gesture != .plain {
            selectGesture(at: at, gesture: gesture)
        } else {
            whileTracking(from: at) {
                table.selectRowIndexes(IndexSet(integer: at), byExtendingSelection: false)
            }
        }
    }

    func select(_ node: Node, gesture: RowSelectionGesture) {
        if let index = rowIndex(of: node) { select(row: index, gesture: gesture) }
    }

    func activate(_ node: Node) {
        if let index = rowIndex(of: node) { activate(row: index) }
    }

    func isSelected(_ node: Node) -> Bool {
        guard let index = rowIndex(of: node) else { return false }
        return selectedRows.contains(index)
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
        return box
    }
}
