import AppKit
import HostCore

struct RowWindow: Equatable {
    let start: Int
    let count: Int

    func contains(_ row: Int) -> Bool { row >= start && row < start + count }

    func isWithin(start: Int, count: Int) -> Bool {
        self.start >= start && self.start + self.count <= start + count
    }
}

enum RowPatchOp: Equatable {
    case insert(Int)
    case remove(Int)
    case move(from: Int, to: Int)
}

enum RowBatchChange {
    case reloadAll
    case patch([RowPatchOp], replacing: IndexSet)
    case refreshRows(IndexSet, replacing: IndexSet)
    /// A windowed list has another length, and rows that it held are still there.
    /// The edits put those in their places, the last one first, and any other
    /// rows come or go at the end.
    case resize([RowEdit], replacing: IndexSet)
    case none

    var movesRows: Bool {
        if case .none = self { return false }
        return true
    }
}

/// Rows that come or go in one place, which counts the rows as they were.
struct RowEdit: Equatable {
    let at: Int, removed: Int, inserted: Int
}

enum RowOrder {
    /// The most items whose values go up, by their index.
    static func rising(_ values: [Int]) -> [Int] {
        // The end of the best series of each length, and what comes before an item.
        var ends: [Int] = [], before = [Int](repeating: -1, count: values.count)
        for (index, value) in values.enumerated() {
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if values[ends[middle]] < value { low = middle + 1 } else { high = middle }
            }
            if low > 0 { before[index] = ends[low - 1] }
            if low == ends.count { ends.append(index) } else { ends[low] = index }
        }
        var series: [Int] = [], at = ends.last ?? -1
        while at >= 0 {
            series.append(at)
            at = before[at]
        }
        return series.reversed()
    }

    /// Where the rows come and go between those that stay, given the place that
    /// each of them had and has.
    static func edits(_ stay: [(from: Int, to: Int)]) -> [RowEdit] {
        var edits: [RowEdit] = [], shift = 0
        for row in stay {
            let change = row.to - row.from - shift
            if change < 0 { edits.append(RowEdit(at: row.from + change, removed: -change, inserted: 0)) }
            if change > 0 { edits.append(RowEdit(at: row.from, removed: 0, inserted: change)) }
            shift += change
        }
        return edits
    }

    /// Where a row is after the edits, or the one that took its place.
    static func nearest(_ row: Int, after edits: [RowEdit]) -> Int {
        var at = row
        for edit in edits.reversed() where row >= edit.at {
            at += edit.inserted - min(edit.removed, row - edit.at)
        }
        return at
    }

    static func place(_ row: Int, after patches: [RowPatchOp]) -> Int {
        var at = row
        for patch in patches {
            switch patch {
            case .insert(let index): if index <= at { at += 1 }
            case .remove(let index): if index < at { at -= 1 }
            case .move(let from, let to):
                if from == at { at = to }
                else if from < at, at <= to { at -= 1 }
                else if to <= at, at < from { at += 1 }
            }
        }
        return at
    }

    /// Where a row is after the edits, or nil if it went.
    static func place(_ row: Int, after edits: [RowEdit]) -> Int? {
        var shift = 0
        for edit in edits {
            if row < edit.at { break }
            if row < edit.at + edit.removed { return nil }
            shift += edit.inserted - edit.removed
        }
        return row + shift
    }
}

enum RowSelectionGesture: String {
    case plain, command, shift
}

@MainActor
protocol RowPresenter: AnyObject {
    func visibleRowRange() -> Range<Int>
    /// The rows that can have views, in sight or not.
    func rowsWithViews() -> IndexSet
    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool
    var allowsMultipleSelection: Bool { get }
    func applyRowChange(_ change: RowBatchChange, selecting indexes: IndexSet)
    func isSectionHeader(_ row: Node) -> Bool
    func selectionWord(for row: Node) -> String?
    /// The number by which the app knows the row.
    func number(of row: Node) -> String?
    func selectionTarget(for row: Node) -> Node?
    func reportWindow(_ window: RowWindow?, for owner: Node)
    /// Keep the place of a gesture in the order of the input until `release`.
    func keepPlace(_ gesture: @escaping @MainActor @Sendable () -> Void) -> InputStep?
    func release(_ step: InputStep)
    /// The row of a gesture never came, or its place means another row.
    func ignoreWaitingGesture()
}

extension RowPresenter {
    func isSectionHeader(_ row: Node) -> Bool { false }
    func number(of row: Node) -> String? { nil }
}

@MainActor
protocol RowContainer: AnyObject {
    var rowModel: RowModel { get }
    var rowCount: Int { get }
    var selectedRow: Int { get }
    var selectedRows: IndexSet { get }
    var allowsMultipleSelection: Bool { get }
    func visibleRowRange() -> Range<Int>
    func select(row: Int, gesture: RowSelectionGesture)
    func select(_ row: Node, gesture: RowSelectionGesture)
    func requestSelectAll()
    func activate(row: Int)
    func activate(_ row: Node)
    func deselectAll()
    func isSelected(_ row: Node) -> Bool
    /// Whether the row has views, because it has been in sight.
    func isRealized(_ row: Node) -> Bool
    func refreshCell(_ row: Node)
    func scroll(toRow row: Int)
}

extension RowContainer {
    func select(row: Int) { select(row: row, gesture: .plain) }
    func select(_ row: Node) { select(row, gesture: .plain) }
}

extension Host {
    /// Apply `"opening-height"`, and on windowed row containers (`ui-list`,
    /// `ui-tiles`) `"window-start"` and `"view-rows"`.
    func setRowWindowAttr(_ box: Box & RowContainer, _ n: Node, _ name: String, _ value: String?, element: String,
                          windowed: Bool = true) -> Bool {
        switch name {
        case "opening-height":
            box.openingHeight = value.map { Double(Host.points($0, name)) } ?? type(of: box).usualOpeningHeight
            return true
        case "window-start" where windowed:
            let text = value ?? ""
            guard let at = UInt32(text) else { fatal("\(element) window-start \(text) is not a row number") }
            box.rowModel.windowStart(Int(at), owner: n)
            markChildren(n)
            return true
        case "view-rows" where windowed:
            let text = value ?? ""
            guard let count = UInt32(text) else { fatal("\(element) view-rows \(text) is not a row count") }
            box.rowModel.viewRows(Int(count))
            markChildren(n)
            return true
        default:
            return false
        }
    }
}

/// The row views of a table, used again in an order that depends only on what
/// the table showed. AppKit's own order differs from run to run.
@MainActor
final class RowViewPool {
    /// AppKit leaves the selection background in a row view it once drew
    /// selected, and lays it out again with its next row.
    private var plain: [NSTableRowView] = [], drawnSelected: [NSTableRowView] = []

    /// The colour of the selected rows, or nil for AppKit's.
    var tint: NSColor?
    var shape = SelectionShape.automatic
    /// Whether the app put a colour of its own behind the rows.
    var hasGround = false

    func take(selected: Bool) -> NSTableRowView {
        guard let view = selected ? drawnSelected.popLast() ?? plain.popLast() : plain.popLast() ?? drawnSelected.popLast() else {
            guard tint != nil || hasGround || shape != .automatic else { return NSTableRowView() }
            let view = TintedRowView(tint: tint, shape: shape, hasGround: hasGround)
            view.pool = self
            return view
        }
        view.prepareForReuse()
        return view
    }

    func giveBack(_ view: NSTableRowView) {
        view.isSelected = false
        if view.subviews.contains(where: { !($0 is NSTableCellView) }) { drawnSelected.append(view) } else { plain.append(view) }
    }

    /// The rows that were laid out before they came in sight.
    private var unseen: [TintedRowView] = []

    func waitForSight(_ view: TintedRowView) {
        if !unseen.contains(where: { $0 === view }) { unseen.append(view) }
    }

    /// The table has scrolled or has another size.
    func layOutSeen() {
        guard !unseen.isEmpty else { return }
        unseen.removeAll { view in
            guard view.superview != nil else { return true }
            guard !view.visibleRect.isEmpty else { return false }
            view.needsLayout = true
            return true
        }
    }

    /// AppKit lets go of the row views it no longer shows when a table is
    /// reloaded, and at no other time. The pool does the same.
    func empty() {
        plain = []
        drawnSelected = []
        unseen = []
    }
}

@MainActor
final class RowModel {
    static let bulkLimit = 64
    static let overscan = 20

    private weak var presenter: (any RowPresenter)?
    private weak var owner: Node?
    private let post: (@escaping @MainActor @Sendable () -> Void) -> Void
    private let rebuildOnStructure: Bool
    private let isActive: (Node) -> Bool
    private(set) var rows: [Node] = []
    /// The places in the rows where the author has been told of content that is cut off.
    var toldRows: Set<String> = []
    private(set) var windowed = false
    private(set) var start = 0
    private(set) var total = 0
    private(set) var asked: RowWindow?
    private var nextStart = 0
    private var nextTotal = 0
    private var patches: [RowPatchOp] = []
    private var bulk = false
    // Retain former headers until finish can invalidate their AppKit rows.
    private var sectionRows: [ObjectIdentifier: (node: Node, index: Int)] = [:]
    private var reportQueued = false
    private(set) var selectedIndexes = IndexSet()
    // Whether the positions mean other rows once this batch's rows are in place.
    private var orderChanged = false
    /// A click on a row that has not loaded. The rows around the viewport bring it.
    /// Later input stays behind it, so there is never a second one.
    @MainActor
    private final class Waiting {
        enum State { case waits, arrived, ended }
        let place: Int
        let click: @MainActor @Sendable (Node) -> Void
        var state = State.waits
        /// The queue owns it until it has run, and it owns this click.
        weak var step: InputStep?
        weak var row: Node?
        weak var target: Node?

        init(_ place: Int, click: @escaping @MainActor @Sendable (Node) -> Void) {
            self.place = place
            self.click = click
        }
    }
    private var waiting: Waiting?
    /// Counts how often the positions came to mean other rows.
    private(set) var placesRevision = 0

    func number(of row: Node) -> String? { presenter?.number(of: row) }

    var pendingRow: Int? { waiting?.place }

    init(presenter: any RowPresenter, rebuildOnStructure: Bool = false,
         post: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void,
         isActive: @escaping (Node) -> Bool) {
        self.presenter = presenter
        self.rebuildOnStructure = rebuildOnStructure
        self.post = post
        self.isActive = isActive
    }

    func windowStart(_ at: Int, owner: Node) {
        guard UInt32(exactly: at) != nil else { fatal("list window-start \(at) is not a row number") }
        windowed = true
        self.owner = owner
        nextStart = at
    }

    func viewRows(_ count: Int) {
        guard UInt32(exactly: count) != nil else { fatal("list view-rows \(count) is not a row count") }
        nextTotal = count
    }

    func node(at index: Int) -> Node? {
        guard index >= 0, index < total else { return nil }
        let offset = index - start
        return rows.indices.contains(offset) ? rows[offset] : nil
    }

    func index(of row: Node) -> Int? {
        guard let offset = rows.firstIndex(where: { $0 === row }), start + offset < total else { return nil }
        return start + offset
    }

    /// Where these rows are, found in one pass over the rows.
    func indexes(of wanted: [Node?]) -> [Int?] {
        var places: [ObjectIdentifier: Int] = [:], found = [Int?](repeating: nil, count: wanted.count)
        for (at, row) in wanted.enumerated() { if let row { places[ObjectIdentifier(row)] = at } }
        for (offset, row) in rows.enumerated() where start + offset < total {
            if let at = places[ObjectIdentifier(row)] { found[at] = start + offset }
        }
        return found
    }

    func queueReport() {
        guard windowed, !reportQueued else { return }
        reportQueued = true
        post { [weak self] in
            guard let self else { return }
            self.reportQueued = false
            self.report()
        }
    }

    private func report() {
        guard let owner, let presenter, isActive(owner) else { return }
        let sent = asked
        let wanted = request(in: presenter.visibleRowRange())
        guard let row = pendingRow, wanted?.contains(row) != true else { return presenter.reportWindow(wanted, for: owner) }
        // A newer request takes the place of the one that loads the row of a
        // click. So scrolling on asks for nothing else until that row comes.
        asked = sent
        if let sent, sent.contains(row) { return presenter.reportWindow(nil, for: owner) }
        let first = max(row - Self.overscan, 0)
        let around = RowWindow(start: first, count: min(2 * Self.overscan + 1, total - first))
        asked = around
        presenter.reportWindow(around, for: owner)
    }

    private func request(in viewport: Range<Int>) -> RowWindow? {
        // After a filter shrinks the table past the old window start, the
        // engine may hold no rows even though the table has matches. Ask
        // for those matches once AppKit reports a viewport in the new table.
        guard total > 0, !rows.isEmpty || start >= total else { return nil }
        let visible = viewport.clamped(to: 0..<total)
        guard !visible.isEmpty else { return nil }
        let over = max(visible.count, Self.overscan)
        let end = start + rows.count
        let nearTop = start > 0 && visible.lowerBound < start + over / 2
        let nearEnd = end < total && visible.upperBound > end - over / 2
        guard nearTop || nearEnd else { return nil }
        let first = max(visible.lowerBound - over, 0)
        let want = RowWindow(start: first, count: min(visible.upperBound + over, total) - first)
        guard asked != want else { return nil }
        asked = want
        return want
    }

    /// The first edits of a small batch update the model and record patches.
    /// Stop scanning and shifting rows as soon as a rebuild is cheaper.
    private func begin() -> Bool {
        if rebuildOnStructure || windowed || patches.count == Self.bulkLimit { bulk = true }
        return !bulk
    }

    private func index(of row: Node, in parent: Node) -> Int {
        var index = 0
        for child in parent.children {
            if child === row { return index }
            if child.layoutName != nil { index += 1 }
        }
        return index
    }

    /// The rows' positions no longer mean the same rows. Forget what the user
    /// began by position once this batch's rows are in place.
    func positionsChanged() { orderChanged = true }

    func inserted(_ row: Node, in parent: Node) {
        if row.name == "ui-list-question" { positionsChanged() }
        guard row.layoutName != nil, begin() else { return }
        let index = index(of: row, in: parent)
        rows.insert(row, at: index)
        patches.append(.insert(index))
    }

    func removed(_ row: Node) {
        guard row.layoutName != nil, begin(), let index = rows.firstIndex(where: { $0 === row }) else { return }
        rows.remove(at: index)
        patches.append(.remove(index))
    }

    func moved(_ row: Node, in parent: Node) {
        guard row.layoutName != nil, begin(), let from = rows.firstIndex(where: { $0 === row }) else { return }
        rows.remove(at: from)
        let to = index(of: row, in: parent)
        rows.insert(row, at: to)
        patches.append(.move(from: from, to: to))
    }

    func cleared() { bulk = true }

    /// The page removed the list, so nothing asks for its rows again.
    func letGo() { (rows, total, patches, sectionRows) = ([], 0, [], [:]) }

    func finish(_ owner: Node) {
        self.owner = owner
        guard let presenter else { return }
        let previousTotal = total
        let previousStart = start
        let previousRows = rows
        let reordered = orderChanged
        orderChanged = false
        if windowed || bulk {
            rows = owner.children.filter { $0.layoutName != nil }
        } else {
            // Nothing else reads the children after a patch, and the removed
            // rows stay with their views until something does.
            owner.compact()
        }
        start = nextStart
        total = windowed ? nextTotal : rows.count
        let stale = windowed && start + rows.count > total
        // Keep a request that has yet to be answered, so that it is not sent
        // twice. Once its answer is replaced by rows elsewhere, or by fewer
        // rows, or the positions mean other rows, the list may send it again.
        let lostAnswer = asked.map {
            $0.isWithin(start: previousStart, count: previousRows.count) && !$0.isWithin(start: start, count: rows.count)
        } ?? false
        if previousTotal != total || reordered || lostAnswer { asked = nil }

        let edits = windowed && previousTotal != total && !stale ? resized(previousRows, from: previousStart, of: previousTotal) : nil
        var sections: [ObjectIdentifier: (node: Node, index: Int)] = [:]
        var reloadSections = IndexSet()
        var replaced = IndexSet()
        var selected = IndexSet()
        for (offset, row) in rows.enumerated() {
            let index = start + offset
            guard index < total else { break }
            let id = ObjectIdentifier(row)
            if presenter.isSectionHeader(row) {
                sections[id] = (row, index)
                if !windowed, sectionRows[id] == nil { replaced.insert(index) }
                continue
            }
            if !windowed, sectionRows[id] != nil { replaced.insert(index) }
            if Self.wantsSelection(presenter.selectionWord(for: row)) {
                guard presenter.allowsMultipleSelection || selected.isEmpty else {
                    let name = owner.attrs["focus-name"] ?? owner.id.map(String.init) ?? "?"
                    fatal("\(owner.name ?? "ui-list") \(name): more than one row is selected")
                }
                selected.insert(index)
            }
        }
        // An old floating header can be outside AppKit's prepared range.
        // Invalidate its former index even after its node leaves the window.
        if windowed {
            var formerIndexes = IndexSet(), sectionIndexes = IndexSet()
            for (_, former) in sectionRows {
                if let place = RowOrder.place(former.index, after: edits ?? []) { formerIndexes.insert(place) }
            }
            for (_, current) in sections { sectionIndexes.insert(current.index) }
            replaced = formerIndexes.symmetricDifference(sectionIndexes).intersection(IndexSet(integersIn: 0..<total))
            for (id, current) in sections where sectionRows[id]?.index != current.index {
                reloadSections.insert(current.index)
            }
        }
        sectionRows = sections

        let change: RowBatchChange
        if windowed {
            if let edits {
                change = .resize(edits, replacing: replaced)
            } else if previousTotal != total || stale {
                change = .reloadAll
            } else {
                var staleRows = reloadSections
                for index in presenter.rowsWithViews()
                    where index < total && presenter.isDisplayedRowStale(at: index, expected: node(at: index)) {
                    staleRows.insert(index)
                }
                change = .refreshRows(staleRows.subtracting(replaced), replacing: replaced)
            }
        } else if bulk {
            change = .reloadAll
        } else {
            if patches.isEmpty {
                change = replaced.isEmpty ? .none : .refreshRows([], replacing: replaced)
            } else {
                change = .patch(patches, replacing: replaced)
            }
        }
        patches.removeAll(keepingCapacity: true)
        bulk = false
        selectedIndexes = selected
        presenter.applyRowChange(change, selecting: selected)
        let moved = stale || reordered || total < previousTotal
        if moved { placesRevision += 1 }
        if let waiting {
            if moved {
                end(waiting, .ended)
            } else if let row = node(at: waiting.place) {
                waiting.row = row
                waiting.target = presenter.selectionTarget(for: row)
                end(waiting, .arrived)
            }
        }
        queueReport()
    }

    /// What puts the rows that were held before and still are in their places, or
    /// nil if there is none.
    private func resized(_ before: [Node], from first: Int, of count: Int) -> [RowEdit]? {
        var places: [ObjectIdentifier: Int] = [:]
        for (offset, row) in before.enumerated() where first + offset < count { places[ObjectIdentifier(row)] = first + offset }
        var stay: [(from: Int, to: Int)] = []
        for (offset, row) in rows.enumerated() {
            if let from = places[ObjectIdentifier(row)] { stay.append((from, start + offset)) }
        }
        guard !stay.isEmpty else { return nil }
        return RowOrder.edits(RowOrder.rising(stay.map(\.from)).map { stay[$0] })
    }

    static func wantsSelection(_ word: String?) -> Bool {
        switch word {
        case "true": return true
        case "false", nil: return false
        case let other?: fatal("ui-row: selected must be true or false, got \(other)")
        }
    }

    /// The list left its window, or selects in another way now.
    func endWait() {
        if let waiting { end(waiting, .ended) }
    }

    /// The click runs in its place, after this batch and before later input.
    private func end(_ waiting: Waiting, _ state: Waiting.State) {
        self.waiting = nil
        waiting.state = state
        if let step = waiting.step { presenter?.release(step) }
    }

    private func wait(_ waiting: Waiting) {
        guard windowed, let presenter else { return }
        endWait()
        self.waiting = waiting
        waiting.step = presenter.keepPlace { [weak self, weak presenter] in
            if let self { self.run(waiting) } else { presenter?.ignoreWaitingGesture() }
        }
        if waiting.step == nil { self.waiting = nil } else { queueReport() }
    }

    private func run(_ waiting: Waiting) {
        // The host ended the wait, because no row is on its way.
        if self.waiting === waiting {
            self.waiting = nil
            waiting.state = .ended
            asked = nil
        }
        guard waiting.state == .arrived, let owner, isActive(owner) else { presenter?.ignoreWaitingGesture(); return }
        // Follow the row through another batch only while the row and its
        // presented handler survive. A heading has nothing to select.
        guard let row = waiting.row, let target = waiting.target, row.parent === owner, index(of: row) != nil,
              presenter?.selectionTarget(for: row) === target else { presenter?.ignoreWaitingGesture(); return }
        waiting.click(target)
    }

    func selectPlaceholder(_ row: Int, deliver: @escaping @MainActor @Sendable (Node) -> Void) {
        guard windowed, row >= 0, row < total, node(at: row) == nil else { return }
        wait(Waiting(row, click: deliver))
    }
}
