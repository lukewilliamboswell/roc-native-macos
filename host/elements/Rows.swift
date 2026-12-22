import AppKit
import HostCore

struct RowWindow: Equatable {
    let start: Int
    let count: Int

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
    case none
}

/// What the app's selection does with a row: it becomes this row alone, or
/// takes it in or out.
enum SelectionChange: String {
    case replaced, added, removed
}

enum RowSelectionGesture: String {
    case plain, command, shift
}

@MainActor
protocol RowPresenter: AnyObject {
    func visibleRowRange() -> Range<Int>
    func preparedRowRange() -> Range<Int>
    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool
    var allowsMultipleSelection: Bool { get }
    func applyRowChange(_ change: RowBatchChange, selecting indexes: IndexSet)
    func isSelectable(_ row: Node) -> Bool
    func isSectionHeader(_ row: Node) -> Bool
    func selectionWord(for row: Node) -> String?
    func selectionTarget(for row: Node) -> Node?
    func reportWindow(_ window: RowWindow?, for owner: Node)
}

extension RowPresenter {
    func isSectionHeader(_ row: Node) -> Bool { false }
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
    func refreshCell(_ row: Node)
    func scroll(toRow row: Int)
}

extension RowContainer {
    func select(row: Int) { select(row: row, gesture: .plain) }
    func select(_ row: Node) { select(row, gesture: .plain) }
}

/// The row views of a table, used again in an order that depends only on what
/// the table showed. AppKit's own order differs from run to run.
@MainActor
final class RowViewPool {
    /// AppKit leaves the selection background in a row view it once drew
    /// selected, and lays it out again with its next row.
    private var plain: [NSTableRowView] = [], drawnSelected: [NSTableRowView] = []

    func take(selected: Bool) -> NSTableRowView {
        guard let view = selected ? drawnSelected.popLast() ?? plain.popLast() : plain.popLast() ?? drawnSelected.popLast() else {
            return NSTableRowView()
        }
        view.prepareForReuse()
        return view
    }

    func giveBack(_ view: NSTableRowView) {
        view.isSelected = false
        if view.subviews.contains(where: { !($0 is NSTableCellView) }) { drawnSelected.append(view) } else { plain.append(view) }
    }

    /// AppKit lets go of the row views it no longer shows when a table is
    /// reloaded, and at no other time. The pool does the same.
    func empty() {
        plain = []
        drawnSelected = []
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
    private var reportRevision = 0
    private var pendingSelection: (row: Int, deliver: @MainActor @Sendable (Node) -> Void)?
    private var selectionRevision = 0
    private(set) var selectedIndexes = IndexSet()
    private(set) var anchorRow: Int?
    private weak var anchorNode: Node?
    // The anchor keeps its place when its row leaves the window, until the
    // positions mean other rows.
    private var orderChanged = false
    /// Where several rows can be selected, what the list knows by position.
    var selection = ListSelection()
    private struct RangeRequest {
        let rows: ClosedRange<Int>
        let deliver: @MainActor @Sendable () -> Void
    }
    private var pendingRange: RangeRequest?

    var pendingRow: Int? { pendingSelection?.row }
    var pendingRangeBounds: ClosedRange<Int>? { pendingRange?.rows }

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

    func queueReport() {
        guard windowed, !reportQueued else { return }
        reportQueued = true
        let revision = reportRevision
        post { [weak self] in
            guard let self, self.reportRevision == revision else { return }
            self.reportQueued = false
            self.report()
        }
    }

    /// Reports read the latest viewport when they run. Move any queued
    /// report behind an edit that ended before the viewport can evict it.
    func postBeforeReport(_ job: @escaping @MainActor @Sendable () -> Void) {
        post(job)
        guard reportQueued else { return }
        reportRevision += 1
        reportQueued = false
        queueReport()
    }

    private func report() {
        guard let owner, let presenter, isActive(owner) else { return }
        if let pendingRange {
            let range = pendingRange.rows
            let want = RowWindow(start: range.lowerBound, count: range.count)
            guard !holds(range), asked != want else { return }
            asked = want
            presenter.reportWindow(want, for: owner)
        } else {
            presenter.reportWindow(request(in: presenter.visibleRowRange()), for: owner)
        }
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
        let want = RowWindow(start: first, count: min(visible.count + 2 * over, total - first))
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

    func finish(_ owner: Node) {
        self.owner = owner
        guard let presenter else { return }
        let previousTotal = total
        let previousStart = start
        let previousCount = rows.count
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
            $0.isWithin(start: previousStart, count: previousCount) && !$0.isWithin(start: start, count: rows.count)
        } ?? false
        if previousTotal != total || reordered || lostAnswer { asked = nil }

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
            for (_, former) in sectionRows { formerIndexes.insert(former.index) }
            for (_, current) in sections { sectionIndexes.insert(current.index) }
            replaced = formerIndexes.symmetricDifference(sectionIndexes).intersection(IndexSet(integersIn: 0..<total))
            for (id, current) in sections where sectionRows[id]?.index != current.index {
                reloadSections.insert(current.index)
            }
        }
        sectionRows = sections

        let change: RowBatchChange
        if windowed {
            if previousTotal != total || stale {
                change = .reloadAll
            } else {
                var staleRows = reloadSections
                for index in presenter.preparedRowRange().clamped(to: 0..<total)
                    where presenter.isDisplayedRowStale(at: index, expected: node(at: index)) {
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
        let keepsPlaces = !reordered && previousTotal == total && (windowed || (patches.isEmpty && !bulk))
        patches.removeAll(keepingCapacity: true)
        bulk = false
        selectedIndexes = selected
        let count = owner.attrs["selected-count"].flatMap { Int($0) } ?? 0
        let forgets = !keepsPlaces || !presenter.allowsMultipleSelection
        if forgets { selection.forget(total: total, count: count) }
        if selection.count(count) || forgets { checkAnchor() }
        // The rows of a short list are all here when a gesture asks.
        if windowed { observeSelection() }
        presenter.applyRowChange(change, selecting: selected)
        var replacedAnchor = false
        if let anchorRow {
            if let row = node(at: anchorRow) {
                if anchorNode == nil, keepsPlaces { anchorNode = row }
                replacedAnchor = row !== anchorNode || !presenter.isSelectable(row)
            } else {
                anchorNode = nil
            }
            if replacedAnchor || (anchorNode == nil && !keepsPlaces) { setAnchor(nil) }
        }
        if stale || reordered || total < previousTotal || (replacedAnchor && pendingRange != nil) {
            selectionChanged()
        } else {
            resolveSelection(owner: owner)
            resolveRange(owner: owner)
        }
        queueReport()
    }

    static func wantsSelection(_ word: String?) -> Bool {
        switch word {
        case "true": return true
        case "false", nil: return false
        case let other?: fatal("ui-row: selected must be true or false, got \(other)")
        }
    }

    private func resolveSelection(owner: Node) {
        if let pending = pendingSelection, let row = node(at: pending.row) {
            pendingSelection = nil
            if let target = presenter?.selectionTarget(for: row) {
                // Follow the arrived row through another batch only while
                // its node and presented handler survive and the intent is current.
                let revision = selectionRevision
                post { [weak self, weak row, weak owner, weak target] in
                    guard let self, let row, let owner, let target, self.selectionRevision == revision,
                          row.parent === owner, self.isActive(owner),
                          let presenter = self.presenter, self.index(of: row) != nil,
                          presenter.selectionTarget(for: row) === target else { return }
                    pending.deliver(target)
                }
            }
        }
    }

    func selectionChanged() {
        pendingSelection = nil
        pendingRange = nil
        selectionRevision += 1
    }

    /// The anchor's row can be outside the window, and so can the rest of a
    /// range.
    func setAnchor(_ index: Int?) {
        let node = index.flatMap(node(at:))
        let valid = node.map { presenter?.isSelectable($0) == true } ?? windowed
        anchorNode = valid ? node : nil
        anchorRow = valid ? index : nil
    }

    /// Bring what the list knows up to date before a gesture reads it.
    func observeSelection() {
        guard let presenter, presenter.allowsMultipleSelection else { return }
        var blocked = IndexSet()
        for (offset, row) in rows.enumerated() where !presenter.isSelectable(row) { blocked.insert(start + offset) }
        let changed = selection.observe(start..<(start + rows.count), selected: selectedIndexes.subtracting(blocked), blocked: blocked)
        if changed { checkAnchor() }
    }

    /// The list has forgotten what it knew. A range can then only start at a
    /// row that it holds and that is selected.
    private func checkAnchor() {
        if let anchorRow, !selectedIndexes.contains(anchorRow) { setAnchor(nil) }
    }

    /// The turn of a gesture has ended. Look at the rows now, because one that
    /// the app refused to select can leave the window next.
    func gestureEnded() {
        selection.settle()
        if windowed { observeSelection() }
    }

    /// A new gesture ends one that waits for a row.
    func beginGesture() {
        selectionChanged()
        observeSelection()
        if let anchorRow, let row = node(at: anchorRow), row !== anchorNode || presenter?.isSelectable(row) != true {
            setAnchor(nil)
        }
    }

    func holds(_ range: ClosedRange<Int>) -> Bool {
        node(at: range.lowerBound) != nil && node(at: range.upperBound) != nil
    }

    func requestRange(_ range: ClosedRange<Int>,
                      deliver: @escaping @MainActor @Sendable () -> Void) {
        guard windowed else { return }
        pendingRange = RangeRequest(rows: range, deliver: deliver)
        queueReport()
    }

    private func resolveRange(owner: Node) {
        guard let pendingRange, holds(pendingRange.rows) else { return }
        let revision = selectionRevision
        post { [weak self, weak owner] in
            guard let self, let owner, self.isActive(owner), self.selectionRevision == revision,
                  self.pendingRange != nil, self.holds(pendingRange.rows) else { return }
            self.pendingRange = nil
            pendingRange.deliver()
            self.queueReport()
        }
    }

    func selectPlaceholder(_ row: Int, deliver: @escaping @MainActor @Sendable (Node) -> Void) {
        guard windowed, row >= 0, row < total, node(at: row) == nil else { return }
        pendingSelection = (row, deliver)
        queueReport()
    }
}
