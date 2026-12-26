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
    /// The width that the app gave the column, or nil for one that takes the room that is left.
    let points: CGFloat?
    let minimum: CGFloat
    let maximum: CGFloat
    let alignment: NSTextAlignment
    let resizable: Bool
    let sortable: Bool

    init?(_ line: String) {
        let fields = line.components(separatedBy: "\t")
        guard fields.count == 8, !fields[0].isEmpty,
              fields[0].unicodeScalars.allSatisfy({ $0.value >= 32 && !(127...159).contains($0.value) }),
              let minimum = Self.points(fields[2]), minimum > 0, let title = Self.unescape(fields[7]) else { return nil }
        let maximum = fields[3] == "unbounded" ? CGFloat(UInt32.max) : Self.points(fields[3])
        guard let maximum, minimum <= maximum else { return nil }
        points = fields[1] == "fill" ? nil : Self.points(fields[1])
        guard fields[1] == "fill" || points.map({ (minimum...maximum).contains($0) }) == true else { return nil }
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
        column.width = points ?? minimum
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
    weak var row: Node?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, window != nil {
            list?.cellWillLeaveWindow(self)
            list?.rememberFocus(whenRemoving: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// The rows in sight before a change, with how far each is below the list's top.
private struct RowsInSight {
    let rows: [(node: Node?, y: CGFloat)]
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
    /// What tells where the gap above the row is, if this is the gap and not the row.
    private let gap: Gap?
    private struct Gap {
        /// No row was below it.
        let isLast: Bool
        /// The rows that the list held below the row, if it held that one.
        let rows: [Node]
        /// They were all that the list had.
        let endsList: Bool
    }

    /// `aboveRow` is a gap: when the row leaves, the next one that is left names it.
    init(_ index: Int, in rows: RowModel, aboveRow: Bool = false) {
        self.index = index
        node = rows.node(at: index)
        if aboveRow {
            let end = rows.start + rows.rows.count
            gap = Gap(isLast: index >= rows.total, rows: node == nil ? [] : (index + 1..<end).compactMap(rows.node(at:)),
                      endsList: node != nil && end >= rows.total)
        } else { gap = nil }
        number = node.flatMap(rows.number(of:)).flatMap { $0.isEmpty ? nil : $0 }
        revision = rows.placesRevision
    }

    /// Where the row is now, or nil if it left or nothing can tell.
    /// The gap below the last row is one more than its index.
    func index(in rows: RowModel) -> Int? {
        if let node, let index = rows.index(of: node) { return index }
        guard let gap else { return node == nil && keepsPlace(in: rows) ? index : nil }
        if gap.isLast { return rows.total }
        // The list only let go of the row, which is where it was.
        if keepsPlace(in: rows) { return index }
        // Rows that the list doesn't hold can have left it or not. The row of the gap can be
        // one of them if the next one is the first that the list holds.
        for row in gap.rows { if let index = rows.index(of: row) { return index > rows.start || index == 0 ? index : nil } }
        return gap.endsList && rows.start + rows.rows.count >= rows.total ? rows.total : nil
    }

    /// A row that left the held rows of a longer list still has its place there.
    func keepsPlace(in rows: RowModel) -> Bool { revision == rows.placesRevision }

    /// Where the row is, also when the list doesn't hold it now.
    func lastIndex(in rows: RowModel) -> Int? { index(in: rows) ?? (keepsPlace(in: rows) ? self.index : nil) }
}

@MainActor
final class ListTable: NSTableView, RowTable {
    weak var list: ListBox?
    let heights = RowHeights()
    var isTintedSidebar = false
    var lineTint: NSColor?
    var rowTint: NSColor? { list?.rowViews.tint }

    override func layout() {
        list?.widths.shareUnlessDragged(in: self)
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

    func height(ofRow row: Int) -> CGFloat { list?.height(ofRow: row) ?? rowHeight }
    func usualCells(ofRow row: Int) -> [NSTableCellView]? { list?.usualCells(ofRow: row) }

    /// AppKit asks for no layout when a reload leaves the table's size as it
    /// was, and would make the rows only when it draws.
    override func reloadData() {
        super.reloadData()
        needsLayout = true
        list?.rowViews.empty()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), opensRowMenu(event, { showMenu(for: event) }) { return }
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
            if index >= 0, list.waits {
                window?.makeFirstResponder(self)
                list.select(row: index, gesture: command ? .command : .plain)
                if event.clickCount == 2 { list.activate(row: index) }
                return
            }
            if index < 0 || (index == selectedRow && command) {
                list.deselectAll()
                return
            }
            // Selection is synchronous. It can move or delete the row
            // before the second click activates it.
            let clicked = event.clickCount == 2 ? list.rowModel.node(at: index) : nil
            let opens = clicked != nil && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            if opens || moved {
                window?.makeFirstResponder(self)
                if moved || !selectedRowIndexes.contains(index) { list.select(row: index, gesture: .plain) }
                if let clicked { list.activate(clicked) }
                return
            }
        }
        // AppKit follows the drag in here and extends it from its own selection.
        if let list { list.whileTracking(from: hit) { super.mouseDown(with: event) } } else { super.mouseDown(with: event) }
    }

    /// AppKit marks the clicked row while its menu is open. Where no row has a menu,
    /// what is around the list can have one.
    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard let list, list.canOpenMenu(ofRow: index), let asked = menuDeclaration(ofRow: index) else { return nil }
        // The rows can move before the choice, so the clicked row is asked for only here.
        asksForMenu(asked)
        return super.menu(for: event)
    }

    func menuDeclaration(ofRow row: Int) -> Node? { list?.menu(ofRow: row) }

    /// The one place that decides about a secondary click or a Control-click on a row,
    /// whatever part of the row it hits. A click on a row with a menu ends here, also
    /// when its menu opens later.
    private func opensRowMenu(_ event: NSEvent, _ body: () -> Void) -> Bool {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard let list, list.hasMenu(ofRow: index) else { return false }
        list.openingMenu(ofRow: index, body)
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        if !opensRowMenu(event, { super.rightMouseDown(with: event) }) { super.rightMouseDown(with: event) }
    }

    /// Whether a menu of a row opens later.
    var waitsForMenu: Bool { list?.waitsForMenu == true }

    /// Without a row the menu of what is around the list opens.
    fileprivate func showMenuAround() {
        nextResponder?.tryToPerform(#selector(showContextMenuForSelection(_:)), with: nil)
    }

    /// The keyboard opens the menu of the selected row, at that row.
    override func showContextMenuForSelection(_ sender: Any?) {
        if let list, list.lacksSelection, menu != nil { return list.openMenuOfSelection() }
        guard list?.hasMenu(ofRow: selectedRow) == true else { return showMenuAround() }
        scrollRowToVisible(selectedRow)
        list?.openingMenu(ofRow: selectedRow) { super.showContextMenuForSelection(sender) }
    }

    override func selectAll(_ sender: Any?) { list?.selectAllFromResponder() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.selectAll(_:)) { return list?.handlesSelectAll == true }
        return super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        if let list {
            if event.keyCode == 36 || event.keyCode == 76 {
                let isPlain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                if isPlain, list.editSelection() { return }
                if isPlain, list.lacksSelection { return list.openSelection() }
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

    weak var host: Host?
    /// Set while a menu that waited opens. Its rows are known.
    private var isOpeningMenu = false
    /// The menu that waits for its row, or for the app to say which rows it is for.
    private var menuRequest: MenuRequest?
    @MainActor
    private final class MenuRequest {
        var place: ListPlace
        /// The last input when it was asked for.
        var input: UInt64
        let wasKey: Bool
        /// Whether AppKit waits for the answer, and whether it has come.
        var isAsking = false, isKnown = false
        /// Whether the app's job was asked again.
        var isUndecided = false
        /// No row is selected, so it is the menu of what is around the list.
        var isAround = false

        init(place: ListPlace, input: UInt64, wasKey: Bool) { (self.place, self.input, self.wasKey) = (place, input, wasKey) }
    }
    lazy var rowModel = RowModel(presenter: self, post: { [weak host] job in
        host?.post(job)
    }, isActive: { [weak self, weak host] owner in
        guard let self, let host, host.canTurn() else { return false }
        return host.byView[ObjectIdentifier(self)] === owner
    })
    let rowViews = RowViewPool()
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
    let widths = ColumnWidths()
    var hasColumns: Bool { !columns.isEmpty }
    private var quiet = false
    // The user holds the mouse on the rows. A turn can run meanwhile, and
    // showing the app's selection then would lose where the drag began.
    private var tracksMouse = false
    /// Where the press that AppKit follows began, while the row stays there.
    private var pressedRow: Press?
    var pressedPlace: ListPlace? { pressedRow?.place }
    private struct Press {
        let place: ListPlace, order: String?
        /// Where the drag begins and ends now. If a row goes, the next one that is
        /// left takes its place.
        var from: Int, to: Int
        /// AppKit can lose where a drag began when rows come or go, so from then on
        /// the list says itself which rows the drag is over.
        var rowsMoved = false
        /// Where the mouse was dragged to last, in the window.
        var mouse: NSPoint?

        /// Whether the mouse is on the pressed row, or let go there.
        func isClick(over highlighted: IndexSet) -> Bool {
            rowsMoved ? from == to : highlighted.count == 1 && highlighted.first == place.index
        }

        /// Each end after a change of the rows. A click stays on the pressed row.
        @MainActor mutating func move(in rows: RowModel, _ change: (Int) -> Int) {
            let last = max(rows.total - 1, 0), isClick = from == to
            from = place.node.flatMap(rows.index(of:)) ?? min(change(from), last)
            to = isClick ? from : min(change(to), last)
            rowsMoved = true
        }
    }
    /// Whether that row could be selected when it was pressed.
    private var pressSelects = false
    /// The row of a press that became a drag.
    var liftedRow: ListPlace?
    /// The number of the drag that began last, and of the last one that the app was told
    /// of. The app keeps the rows of one that was given up, so it must not hear of a drop
    /// that isn't theirs.
    private(set) var drags = 0, liftedDrag = 0
    /// The number of the gesture that `liftedDrag` was sent as.
    private(set) var liftedGesture = 0
    /// What a file of the dragged rows is called, if the user can drag them out.
    var fileName: String?
    /// Whether AppKit said at the release which rows are highlighted.
    private var pressReported = false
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
    /// What the app said to the last `show`: where the row is, or that there is none.
    private var shown = Shown.unanswered
    private enum Shown {
        case unanswered, noRow, row(ListPlace)
    }
    private var isShow = false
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
    private static var longestDecisionText: String {
        let seconds = longestDecision / 1_000_000_000
        return longestDecision % 1_000_000_000 == 0
            ? "\(seconds) \(seconds == 1 ? "second" : "seconds")"
            : "\(HostClock.seconds(longestDecision)) seconds"
    }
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

    /// A press opens the title that it is on only when nothing else comes of it.
    func pressBecameDrag() { clickRevision += 1 }

    fileprivate func editSelection(at row: Int? = nil) -> Bool {
        let index = row ?? selectedRow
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
        if !field.begin(in: self, opening: {
            self.table.editColumn(displayedColumn, row: index, with: nil, select: true)
        }) {
            return false
        }
        editedField = field
        editedRow = row
        return true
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
    }

    private var wheelInput: ObserveRunLoop.DeferredInput?
    private var dispatchingWheel = false
    private var liveWheelScroll = false
    private var reportInput: (origin: NSPoint, cause: ObserveRunLoop.DeferredInput)?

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
        showBorder(nil)
        let notices = NotificationCenter.default
        notices.addObserver(self, selector: #selector(willStartLiveScroll),
                            name: NSScrollView.willStartLiveScrollNotification, object: self)
        notices.addObserver(self, selector: #selector(didLiveScroll),
                            name: NSScrollView.didLiveScrollNotification, object: self)
        notices.addObserver(self, selector: #selector(didEndLiveScroll),
                            name: NSScrollView.didEndLiveScrollNotification, object: self)
    }

    required init?(coder: NSCoder) { fatal("ListBox is not archived") }

    /// The page removed the list. AppKit can keep the view a little longer, and
    /// the view keeps the rows and callbacks that it was given.
    func letGo() {
        ownerWindow?.focusWillChange(in: self)
        quiet = true
        NotificationCenter.default.removeObserver(self)
        menuRequest = nil
        decision += 1
        decide()
        editedField?.end(cancelled: true)
        editedField = nil
        editedRow = nil
        rowModel.letGo()
        rowViews.empty()
        (cells, columns, anchorRows, rowAnchors, declaredIndex) = ([:], [], [:], [:], [:])
        table.dataSource = nil
        table.delegate = nil
        table.target = nil
        table.doubleAction = nil
        table.reloadData()
    }

    /// What the app put behind the rows, if it did.
    private var background: String?

    func showBackground(_ word: String?) {
        background = word
        showBackground(word, behind: listTable)
    }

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
            listTable.colorHeader(over: background)
            table.columnAutoresizingStyle = .noColumnAutoresizing
            hasHorizontalScroller = true
            for (index, spec) in columns.enumerated() {
                declaredIndex[spec.identifier] = index
                table.addTableColumn(spec.makeColumn(allowSort: true))
            }
            widths.declare(columns)
            host?.applyHeadFont(table, owner)
            table.sizeToFit()
        }
        // AppKit can ask for the row views as soon as it knows the style.
        rowViews.tint = Host.tint(owner.attrs["tint"])
        rowViews.shape = SelectionShape(word: owner.attrs["selection-shape"])
        rowViews.hasGround = owner.attrs["background"] != nil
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
        joinPane(listTable, showing: background)
        switch owner.attrs["column-order"] ?? "fixed" {
        case "fixed": table.allowsColumnReordering = false
        case "reorderable": table.allowsColumnReordering = hasColumns
        default: fatal("\(name): unknown column order")
        }
        listTable.showRows(owner, name)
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
        // holds no tab or line break, and its width if a person chose one. Other text is ignored.
        var knownWidths: [String: Double] = [:]
        var knownOrder: [String] = []
        for line in (LocalStorage.current.get(key) ?? "").split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2 else { continue }
            let item = String(fields[0]), width = Double(String(fields[1]))
            guard fields[1] == Self.unchosen || width.map({ $0.isFinite && $0 > 0 }) == true else { continue }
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
        // AppKit's own autosave can put a newly declared column between ones
        // that were saved, and restores a sort that Roc decides.
        for (index, item) in order.enumerated() {
            let current = table.column(withIdentifier: .init(item))
            if current != index { table.moveColumn(current, toColumn: index) }
            if let saved = knownWidths[item] {
                let column = table.tableColumns[index]
                column.width = min(column.maxWidth, max(column.minWidth, CGFloat(saved)))
                widths.choose(column.identifier)
            }
        }
        savedColumnsKey = key
    }

    /// Stands for the width of a column that nobody gave another one than the app did.
    private static let unchosen = "unchosen"

    private func saveColumnLayout() {
        guard let key = savedColumnsKey else { return }
        let lines = table.tableColumns.map { "\($0.identifier.rawValue)\t\(widths.chosenWidth(of: $0).map { String(Double($0)) } ?? Self.unchosen)" }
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
        defer {
            updateAccessibleSort()
            host?.applyHeadFont(table, owner)
        }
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
        } else {
            joinPane(listTable, showing: background)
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
        guard hasColumns else { return listTable.heights.keepBar(in: self, table) { super.tile() } }
        // Columns that keep their widths beside a bar leave the rows their heights.
        guard widths.sharesRoom else { return keepFirstRow { super.tile() } }
        listTable.heights.keepBar(in: self, table) { keepFirstRow { super.tile() } }
        table.needsLayout = true
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        rowViews.layOutSeen()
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
        // A sum can differ from its place by less than can be seen. A scroll there
        // could end the momentum of the user's own.
        guard abs(y - bounds.minY) > 0.1 else { return }
        bounds.origin.y = y
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
    }

    /// The rows in sight, unless the list is at its top. New rows are seen there.
    private func rowsInSight() -> RowsInSight? {
        let clip = contentView
        let top = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: -.greatestFiniteMagnitude), size: clip.bounds.size)).minY
        guard clip.bounds.minY > top else { return nil }
        let rows = visibleRowRange().map { index in
            (node: (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? FocusListCell)?.row,
             y: table.rect(ofRow: index).minY - clip.bounds.minY)
        }
        return RowsInSight(rows: rows)
    }

    /// Rows came, went or moved. The first row in sight stays where it is, or the
    /// next one that is left takes its place. In another order there is none.
    private func keepInPlace(_ before: RowsInSight) {
        let now = rowModel.indexes(of: before.rows.map(\.node))
        let left = now.enumerated().compactMap { at, index in index.map { (at: at, index: $0) } }
        let stay = RowOrder.rising(left.map(\.index))
        guard let first = stay.first, 2 * stay.count >= left.count else { return }
        let row = left[first], top = before.rows[0]
        let y = top.node == nil ? before.rows[row.at].y : top.y
        scrollToTop(row: row.index, below: -y)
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

    /// AppKit makes the rows around those in sight. Farther off it keeps the row
    /// whose text was edited last, and shows it as it is when it comes back.
    func rowsWithViews() -> IndexSet {
        var rows = IndexSet(integersIn: preparedRowRange())
        table.enumerateAvailableRowViews { [rowCount] _, index in
            if index >= 0, index < rowCount { rows.insert(index) }
        }
        return rows
    }

    private func preparedRowRange() -> Range<Int> {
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
        let place = change.movesRows && !returnsToTop ? rowsInSight() : nil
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
            // AppKit can keep the view of a row that went, and say only later that
            // it is gone.
            var left: [(view: ObjectIdentifier, row: ObjectIdentifier)] = []
            for (view, row) in anchorRows where row.parent !== owner { left.append((view, ObjectIdentifier(row))) }
            for anchor in left {
                anchorRows.removeValue(forKey: anchor.view)
                rowAnchors.removeValue(forKey: anchor.row)
            }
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
                pressedRow?.move(in: rowModel) { $0 }
                refresh = rowsWithViews()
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
            pressedRow?.move(in: rowModel) { RowOrder.place($0, after: patches) }
        case .refreshRows(let indices, let replacing):
            refresh = indices
            replace = replacing
        case .resize(let edits, let replacing):
            rememberFocusedRow()
            refreshFocusLoop()
            wheelInput = nil
            reportInput = nil
            table.beginUpdates()
            for edit in edits.reversed() {
                if edit.removed > 0 { table.removeRows(at: IndexSet(integersIn: edit.at..<edit.at + edit.removed), withAnimation: []) }
                if edit.inserted > 0 { table.insertRows(at: IndexSet(integersIn: edit.at..<edit.at + edit.inserted), withAnimation: []) }
            }
            table.endUpdates()
            table.noteNumberOfRowsChanged()
            pressedRow?.move(in: rowModel) { RowOrder.nearest($0, after: edits) }
            replace = replacing
            for index in rowsWithViews() where !replacing.contains(index) && isDisplayedRowStale(at: index, expected: rowModel.node(at: index)) {
                refresh.insert(index)
            }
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
        if let place { keepInPlace(place) }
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
        case .resize(let edits, let replacing):
            let previous = table.row(for: field)
            return previous >= 0 && (replacing.contains(index) || RowOrder.place(previous, after: edits) != index)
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
    /// Where presses are gestures, take its highlights away first, so
    /// that it answers every press at once. Nothing is drawn in between.
    func whileTracking(from pressed: Int, _ track: () -> Void) {
        pressSelects = acceptsSelection && canSelect(pressed)
        if pressSelects {
            host?.finishEdit()
            if sendsGestures {
                quiet = true
                table.deselectAll(nil)
                quiet = false
            }
        }
        pressedRow = Press(place: ListPlace(pressed, in: rowModel), order: selectionOwner?.attrs["view-order"], from: pressed, to: pressed)
        tracksMouse = true
        pressReported = false
        liftedRow = nil
        track()
        tracksMouse = false
        let press = pressedRow
        pressedRow = nil
        let previous = quiet
        quiet = true
        if reloadsAfterTracking {
            reloadsAfterTracking = false
            ownerWindow?.work.listReload += 1
            reloadRows()
        }
        showSelection(rowModel.selectedIndexes)
        quiet = previous
        // AppKit forgets a row that is taken out, also when it is put in elsewhere, and
        // then reports nothing at the release.
        if let press, press.rowsMoved, !pressReported, liftedRow == nil, pressSelects, acceptsSelection { released(press, over: table.selectedRowIndexes) }
    }

    /// The mouse was let go.
    private func released(_ press: Press, over highlighted: IndexSet) {
        let rows = rowsOfDrag(press) ?? highlighted
        if sendsGestures { return sendDrag(over: rows, from: press) }
        let place = press.isClick(over: rows) ? press.place : rows.first.map { ListPlace($0, in: rowModel) }
        guard let place else { return }
        inOrder { [self] in
            guard let row = place.index(in: rowModel) else { return ignoreClick() }
            if canSelect(row), rowModel.selectedIndexes != IndexSet(integer: row) { select(at: row) }
        }
    }

    fileprivate func whileTyping(_ type: () -> Void) {
        typedRow = nil
        type()
        // AppKit reports no change when it had highlighted the row already,
        // but the rows selected outside the window still have to go.
        if let row = typedRow, acceptsSelection, sendsGestures { send("only", at: ListPlace(row, in: rowModel)) }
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

    func tableViewSelectionIsChanging(_ note: Notification) {
        if let row = rowUnderDrag() { pressedRow?.to = row }
        showDrag()
    }

    /// The row in sight that the mouse is over or nearest to, or nil below the last row.
    private func rowUnderDrag() -> Int? {
        guard tracksMouse, let event = NSApp.currentEvent else { return nil }
        if event.type == .leftMouseDragged { pressedRow?.mouse = event.locationInWindow }
        // While the mouse rests beyond the edge, the list scrolls and there is no drag event.
        guard let place = pressedRow?.mouse, event.type != .leftMouseUp else { return nil }
        let point = table.convert(place, from: nil), sight = table.visibleRect
        let row = table.row(at: NSPoint(x: sight.midX, y: min(max(point.y, sight.minY), sight.maxY - 1)))
        return row >= 0 ? row : nil
    }

    /// The rows of the drag, if the list has to say it itself. A click on a row that
    /// has gone is on none.
    private func rowsOfDrag(_ press: Press?) -> IndexSet? {
        guard let press, press.rowsMoved else { return nil }
        if rowCount == 0 || (press.from == press.to && press.place.node != nil && press.place.index(in: rowModel) == nil) { return IndexSet() }
        guard allowsMultipleSelection else { return IndexSet(integer: press.to) }
        return IndexSet(integersIn: min(press.from, press.to)..<max(press.from, press.to) + 1)
    }

    /// AppKit can hold a heading in the range of a drag: the row that was pressed,
    /// or one that a turn made a heading. Highlight only what the drag sends.
    private func showDrag() {
        guard tracksMouse else { return }
        let held = rowsOfDrag(pressedRow) ?? table.selectedRowIndexes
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
            if node.name == "ui-tooltip" { host.refreshTooltip(node) }
            cursor = node.rowWrapperChild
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
        return makeCells(node, section: section)[index]
    }

    fileprivate func usualCells(ofRow row: Int) -> [NSTableCellView]? {
        guard let node = rowModel.node(at: row), !isSectionHeader(node) else { return nil }
        if let held = cells[ObjectIdentifier(node)], !held.section { return held.views }
        return makeCells(node, section: false)
    }

    private func makeCells(_ node: Node, section: Bool) -> [NSTableCellView] {
        if host?.shownView(node) == nil { host?.realize(node) }
        var views: [NSTableCellView] = []
        for _ in 0..<(section ? 1 : max(columns.count, 1)) {
            let cell = FocusListCell()
            cell.list = self
            cell.row = node
            if hasColumns, !section { cell.leastRow = listTable.heights.leastOfCell }
            cell.hasLine = !hasColumns && listTable.hasRowLines
            cell.onHeight = { [weak self, weak cell] in
                if let self, let cell { listTable.heights.check(cell, in: table) }
            }
            cell.onContent = { [weak self] in self?.listTable.heights.contentChanged() }
            listTable.heights.arrive(cell, in: table)
            views.append(cell)
        }
        cells[ObjectIdentifier(node)] = (node, section, views)
        refreshCell(node)
        return views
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
                let column = own ? table.tableColumn(withIdentifier: columns[index].identifier) : hasColumns ? nil : table.tableColumns.first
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
        return held.flatMap { listTable.tallest(of: $0.views, isHeading: $0.section) } ?? table.rowHeight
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

    func tableViewColumnDidResize(_ note: Notification) {
        if !quiet, widths.resized(note, in: table) { saveColumnLayout() }
    }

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

    // MARK: Menus

    /// The innermost `ui-menu` around the row itself, or that of the list.
    func menu(ofRow index: Int) -> Node? {
        guard table.menu != nil, let host, index >= 0, index < rowModel.total else { return nil }
        guard let row = rowModel.node(at: index) else { return rowsMenu }
        return host.menuDeclaration(ofRow: row) ?? (isSectionHeader(row) ? nil : rowsMenu)
    }

    /// A row that has not loaded can turn out to have one.
    fileprivate func hasMenu(ofRow index: Int) -> Bool {
        guard table.menu != nil, index >= 0, index < rowModel.total else { return false }
        return rowModel.node(at: index) == nil || menu(ofRow: index) != nil
    }

    /// The menu for the selected rows. It stands before the rows.
    private var rowsMenu: Node? {
        selectionOwner?.children.first { $0.name != nil }.flatMap { $0.name == "ui-menu" && !$0.children.isEmpty ? $0 : nil }
    }

    func offersRowsMenu() { if rowsMenu != nil, let host { host.offerRowMenus(on: table) } }

    /// Whether the menu of a row can open now. The menu of the list asks the app
    /// first which rows it is for. That has its place in the order of the input, and
    /// a row that has not loaded comes first, as for a click. The menu then opens
    /// by itself.
    fileprivate func canOpenMenu(ofRow index: Int) -> Bool {
        guard let host, hasMenu(ofRow: index) else { return false }
        if host.menuMirror.openLocal === table.menu || isOpeningMenu { return true }
        let isKnown = rowModel.node(at: index) != nil || (rowsMenu != nil && selectionOwner?.attrs["view-order"] != nil)
        if isKnown, menu(ofRow: index) !== rowsMenu { return true }
        if let menuRequest, menuRequest.place.lastIndex(in: rowModel) == index, host.mustWait(in: self) {
            // The same menu, asked for once more.
            menuRequest.input = host.lastInput
            return false
        }
        let request = MenuRequest(place: ListPlace(index, in: rowModel), input: host.lastInput, wasKey: table.window?.isKeyWindow == true)
        menuRequest = request
        // Until the app has answered, the menu has no rows, not those of the last time.
        (table.menu as? LocalMenu)?.asked = nil
        request.isAsking = isKnown && !host.mustWait(in: self) && position(of: index) == index
        if request.isAsking { askForRows(request) } else { waitForMenu(request) }
        request.isAsking = false
        request.input = host.lastInput
        if request.isKnown { menuRequest = nil }
        return request.isKnown
    }

    /// While AppKit opens the menu it asks for it, and the rows are known by then.
    fileprivate func openingMenu(ofRow index: Int, _ body: () -> Void) {
        guard canOpenMenu(ofRow: index) else { return }
        openingRows(body)
    }

    fileprivate var waitsForMenu: Bool { menuRequest != nil }

    private func waitForMenu(_ request: MenuRequest) {
        inOrder { [self] in
            guard request === menuRequest else { return }
            guard let index = request.place.lastIndex(in: rowModel) else { return endMenuRequest() }
            guard rowModel.node(at: index) == nil, selectionOwner?.attrs["view-order"] == nil else { return askAndOpen(request) }
            rowModel.selectPlaceholder(index) { [weak self] target in
                guard let self, request === menuRequest else { return }
                guard let index = rowIndex(of: target) else { return endMenuRequest() }
                request.place = ListPlace(index, in: rowModel)
                askAndOpen(request)
            }
        }
    }

    private func askAndOpen(_ request: MenuRequest) {
        guard let index = request.place.lastIndex(in: rowModel), let menu = menu(ofRow: index) else { return endMenuRequest() }
        if menu === rowsMenu { askForRows(request) } else { openLater(request) }
    }

    /// Ask the app for the rows that the menu is for.
    private func askForRows(_ request: MenuRequest) {
        guard let host, let owner = selectionOwner, let menu = rowsMenu, let index = request.place.lastIndex(in: rowModel) else { return endMenuRequest() }
        let before = menu.attrs["asked"], isPaged = owner.attrs["view-order"] == nil
        if !isPaged {
            send("menu", at: request.place)
        } else if let number = rowModel.node(at: index).flatMap(number(of:)), !number.isEmpty {
            host.dispatch("menu", at: menu, text: number)
        }
        inOrder { [weak self] in
            guard let self, request === menuRequest else { return }
            if menu.attrs["asked"] != before {
                if request.isAsking { request.isKnown = true } else { openLater(request) }
            } else if isPaged, !request.isUndecided {
                // The app doesn't know which rows are selected, though the wait for it is
                // over. So ask its job again, as a click does.
                request.isUndecided = true
                send("menu", at: request.place)
            } else { endMenuRequest() }
        }
    }

    /// The app has decided which rows are selected.
    private func askAgain() {
        guard let request = menuRequest, request.isUndecided else { return }
        host?.post { [weak self] in
            guard let self, request === menuRequest, let host else { return }
            let isLast = host.lastInput == request.input
            askAndOpen(request)
            if isLast { request.input = host.lastInput }
        }
    }

    /// The menu of this request doesn't open, because its rows are not known.
    private func endMenuRequest() {
        menuRequest = nil
        host?.ignore("menu", .unavailable, in: ownerWindow)
    }

    /// AppKit follows the open menu. Posted work goes on meanwhile only if this is not
    /// posted work itself, so a timer opens it.
    private func openLater(_ request: MenuRequest) {
        host?.post { [weak self] in
            guard let self, let host else { return }
            guard host.menuMirror.shows != nil else { return openMenu(request) }
            let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.openMenu(request) }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// The person can have gone on. The menu then stays closed, as when they click
    /// outside an open one.
    private func openMenu(_ request: MenuRequest) {
        guard request === menuRequest else { return }
        menuRequest = nil
        guard let host, host.menuMirror.openLocal == nil, host.lastInput == request.input,
              let window = table.window, !request.wasKey || window.isKeyWindow, ownerWindow?.hasAttachedSheet != true else { return }
        if request.isAround { return listTable.showMenuAround() }
        guard let index = request.place.lastIndex(in: rowModel), !table.visibleRect.intersection(table.rect(ofRow: index)).isEmpty else { return }
        openingRows {
            guard let event = listTable.menuClick(onRow: index), let menu = table.menu(for: event) else { return }
            host.menuMirror.popUp(menu, with: event, for: table)
        }
    }

    private func openingRows(_ body: () -> Void) {
        isOpeningMenu = true
        defer { isOpeningMenu = false }
        body()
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

    private func rowAttribute(_ name: String, for row: Node) -> String? { host?.rowAttribute(name, for: row, named: "ui-row") }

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
    func canSelect(_ index: Int) -> Bool { rowModel.node(at: index).map(isSelectable) ?? true }

    var acceptsSelection: Bool {
        selectable && !quiet && host?.turnQueue.applying == false
    }

    var selectionOwner: Node? { host?.byView[ObjectIdentifier(self)] }

    /// AppKit's highlights changed, by a press, a key or an accessibility client.
    func tableViewSelectionDidChange(_ note: Notification) {
        guard acceptsSelection else { return }
        let next = selectedRows
        let pressing = tracksMouse, press = pressedRow, typed = typedRow != nil
        if pressing { pressReported = true }
        typedRow = nil
        // The drag is over. A handler's own answer can show again.
        tracksMouse = false
        let shown = rowModel.selectedIndexes
        // Restore the app's answer before running any selection handlers.
        quiet = true
        showSelection(shown)
        quiet = false
        if pressing, let press, press.rowsMoved { return released(press, over: next) }
        if sendsGestures {
            if pressing || typed { sendDrag(over: next, from: press) } else { sendChange(from: shown, to: next) }
            return
        }
        guard let row = next.first else {
            // The rows can go while the mouse is down. The user asked for
            // nothing then.
            if !pressing { deselectAll() }
            return
        }
        guard canSelect(row) else { return }
        let place = ListPlace(row, in: rowModel)
        inOrder { [self] in
            guard let row = place.index(in: rowModel) else { return ignoreClick() }
            select(at: row)
        }
    }

    /// The engine or a `RowSet` decides what a key does to several rows. AppKit
    /// moves the one highlight of any other list.
    fileprivate func selectionKeyDown(_ event: NSEvent) -> Bool { sendsGestures && acceptsSelection && sendKey(event) }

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

    func ignoreClick() { host?.ignore("select", .elementLeft, in: ownerWindow) }

    private func position(of row: Node?, from index: Int) -> Int? {
        guard let row else { return index }
        return rowModel.index(of: row)
    }

    /// Ask the app to select a row, once it has loaded.
    private func select(at index: Int) {
        guard acceptsSelection else { return }
        guard !allowsMultipleSelection else { fatal("ui-list: a list that selects many rows needs a gesture handler") }
        guard let index = position(of: index) else { return ignoreClick() }
        guard let host, let row = rowModel.node(at: index) else {
            return rowModel.selectPlaceholder(index) { [weak self] target in self?.selectArrived(target) }
        }
        // A row that nobody has scrolled to needs no views for this.
        guard let target = selectableTarget(for: row), let handler = target.listeners["select"]?.handler,
              let id = host.route(row.lazy == nil ? target : row) else { return }
        host.send(id, handler, [], sheetID: host.controlWindow(of: row).sheetID)
    }

    private func selectArrived(_ target: Node) {
        guard acceptsSelection, target.listeners["select"] != nil else { return }
        host?.finishEdit()
        if rowIndex(of: target) != nil { host?.dispatch("select", at: target) }
    }

    // MARK: A selected row that the list doesn't hold

    /// No row that the list holds is selected. One that it doesn't hold can be.
    fileprivate var lacksSelection: Bool { sendsGestures && acceptsSelection && rowModel.selectedIndexes.isEmpty }

    /// Ask where the row is that Return opens, scroll there and wait for it. The input
    /// after it stays behind `body`.
    private func reachSelection(_ body: @escaping @MainActor @Sendable (Shown) -> Void) {
        send("show")
        inOrder { [self] in body(shown) }
    }

    /// Return on a row that has to come first: an edit in it, or else what the app does.
    fileprivate func openSelection() {
        reachSelection { [weak self] shown in
            guard let self else { return }
            if case .row(let place) = shown, let row = place.lastIndex(in: rowModel), editSelection(at: row) { return }
            send("activate")
        }
    }

    /// The menu key does the same for the row's menu.
    fileprivate func openMenuOfSelection() {
        guard let host else { return }
        let request = MenuRequest(place: ListPlace(-1, in: rowModel), input: host.lastInput, wasKey: table.window?.isKeyWindow == true)
        menuRequest = request
        request.isAsking = true
        reachSelection { [weak self] shown in
            guard let self, request === menuRequest else { return }
            let isKeyEvent = request.isAsking
            request.isAsking = false
            switch shown {
            case .unanswered: return endMenuRequest()
            case .noRow: break
            case .row(let place):
                guard let row = place.lastIndex(in: rowModel) else { return endMenuRequest() }
                if hasMenu(ofRow: row) {
                    request.place = ListPlace(row, in: rowModel)
                    return waitForMenu(request)
                }
            }
            request.isAround = true
            guard isKeyEvent else { return openLater(request) }
            menuRequest = nil
            listTable.showMenuAround()
        }
        request.isAsking = false
        request.input = host.lastInput
    }

    // MARK: Gestures
    //
    // The engine keeps the selection of a `table_list`, and the app's `RowSet` that
    // of a `paged_list`. The list sends what the user did, one event for each click and key press, and shows the rows that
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
    /// `passed` is the order of rows that the place is in, if that is not the order now.
    func send(_ verb: String, at place: ListPlace? = nil, by steps: Int64? = nil) {
        if verb == "lift" { drags += 1 }
        let drag = drags
        host?.inOrder(of: self) { [self] in
            guard let host, let owner = selectionOwner else { return ignoreClick() }
            var order = owner.attrs["view-order"] ?? "0", at: Int?, number: String?
            if let place {
                at = place.index(in: rowModel)
                if at == nil, owner.attrs["view-order"] == nil {
                    at = place.index
                    if !place.keepsPlace(in: rowModel) { (order, number) = ("1", place.number) }
                }
                if verb == "drop", at == rowModel.total { at = nil } else {
                    guard let at, at >= 0, order == "1" || at < rowModel.total else { return ignoreClick() }
                }
            }
            gestures += 1
            var hopes = true
            if case .answer? = overdue { hopes = false }
            isShow = verb == "show"
            isUndecided = (isShow || owner.attrs["view-order"] == nil) && hopes
            isStep = steps != nil
            (arriving, shown) = (nil, .unanswered)
            let words = [String(gestures), order, verb] + [at.map(String.init), steps.map(String.init), number].compactMap { $0 }
            if verb == "lift" { (liftedDrag, liftedGesture) = (drag, gestures) }
            host.dispatch("gesture", at: owner, text: words.joined(separator: " "))
            if isUndecided || (isShow && arriving.map(isMissing) == true) { waitForDecision() }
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
        undecidedUntil = jobClock() + Self.longestDecision
        endDecision(after: Self.longestDecision)
    }

    /// The clock of the jobs that answer gestures, which a spec moves.
    private func jobClock() -> UInt64 { host?.serviceTable[8]?.clock() ?? HostClock.now() }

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
        // Nobody answers the job that was asked again for a menu.
        if isUndecided, menuRequest?.isUndecided == true { endMenuRequest() }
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
        let now = jobClock()
        // The timer and this clock don't have to agree.
        guard now >= undecidedUntil else { return endDecision(after: undecidedUntil - now) }
        (ownerWindow ?? host.primaryWindow).work.gestureOverdue += 1
        if !isUndecided, let arriving {
            overdue = .row(arriving)
            Observe.current?.log("notice", "The app did not load the row that a key went to within \(Self.longestDecisionText), so the input behind it went on.")
        } else {
            overdue = .answer
            Observe.current?.log("notice", "The app did not decide a gesture on a list within \(Self.longestDecisionText), so the input behind it went on.")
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
        // The app of a paged list can know where the pressed row is when the list
        // doesn't hold it any more.
        if let press, press.order == nil, pressed == nil {
            send("only", at: press.place)
            let end = rows.firstIndex < press.from ? rows.firstIndex : rows.lastIndex
            if allowsMultipleSelection, !press.isClick(over: highlighted), end != NSNotFound, end != press.from { send("extend", at: ListPlace(end, in: rowModel)) }
            return
        }
        // A click means its row, wherever that is now, and no other if it has gone.
        if let press, press.isClick(over: highlighted) {
            guard let pressed, !isSectionHeader(at: pressed) else { return ignoreClick() }
            return send("only", at: ListPlace(pressed, in: rowModel))
        }
        // Only the two ends count, so look for a row from each.
        let goesUp = (pressed ?? press?.from) == rows.lastIndex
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
        if number == gestures {
            if isShow, words.count == 1 { shown = .noRow }
            isUndecided = false
            askAgain()
        }
        if case .answer? = overdue { overdue = nil }
    }

    /// Show the row that a gesture went to, once the batch's rows are in place.
    func showAnswer() {
        if case .row(let row)? = overdue, !isMissing(row) { overdue = nil }
        if let row = answeredRow {
            answeredRow = nil
            if row < rowCount { table.scrollRowToVisible(row) }
            let place = ListPlace(row, in: rowModel)
            if isShow { shown = .row(place) }
            if overdue == nil, isShow || (isStep && undecided != nil) { arriving = place }
        }
        guard !isUndecided, undecided != nil, arriving.map(isMissing) != true else { return }
        decide()
    }

    func requestSelectAll() { table.selectAll(nil) }

    var handlesSelectAll: Bool {
        allowsMultipleSelection && sendsGestures
    }

    fileprivate func selectAllFromResponder() {
        if acceptsSelection, handlesSelectAll { send("everything") }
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
            host?.finishEdit()
            // The selected row can be outside the window, so always tell the app.
            if let owner = selectionOwner, owner.listeners["deselect"] != nil { host?.dispatch("deselect", at: owner) }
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
            send(verb(for: gesture), at: ListPlace(at, in: rowModel))
        } else if !sendsGestures, gesture == .command, at == selectedRow {
            deselectAll()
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
    /// Read a row signal without materializing a deferred view.
    func rowAttribute(_ name: String, for row: Node, named kind: String) -> String? {
        guard let lazy = row.lazy else {
            guard let shown = shownNode(row), shown.name == kind else { return nil }
            return shown.attrs[name]
        }
        guard let shown = shownNode(lazy.template.root), shown.name == kind else { return nil }
        for (index, hole) in lazy.template.holes.enumerated() where hole.attr == name {
            var target = lazy.template.root
            for offset in hole.path { target = target.children[offset] }
            if target === shown { return lazy.values[index] }
        }
        return shown.attrs[name]
    }

    /// Identify the row's root and table through any viewless row wrappers.
    func columnList(of row: Node) -> (ListBox, Node)? {
        guard let (list, root) = rowList(of: row), let word = root.parent?.attrs["columns"], word != "one" else { return nil }
        return (list, root)
    }

    func rowList(of row: Node) -> (ListBox, Node)? { row.name == "ui-row" ? rowOwner(of: row) : nil }

    /// The outline of a `ui-outline-row`, and the row's root in it.
    func rowOutline(of row: Node) -> (OutlineBox, Node)? { row.name == "ui-outline-row" ? rowOwner(of: row) : nil }

    private func rowOwner<Owner: NSView>(of row: Node) -> (Owner, Node)? {
        var root = row
        while let parent = root.parent {
            if let owner = parent.view as? Owner { return (owner, root) }
            guard let next = root.rowWrapperParent else { return nil }
            root = next
        }
        return nil
    }

    func makeListView() -> NSView {
        let box = ListBox(host: self)
        return box
    }
}
