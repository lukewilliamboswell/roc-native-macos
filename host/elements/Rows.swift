import Foundation

struct RowWindow: Equatable {
    let start: Int
    let count: Int
}

enum RowPatchOp: Equatable {
    case insert(Int)
    case remove(Int)
    case move(from: Int, to: Int)
}

enum RowBatchChange {
    case reloadAll
    case patch([RowPatchOp])
    case refreshRows(IndexSet)
    case none
}

@MainActor
protocol RowPresenter: AnyObject {
    var selectedRow: Int { get }
    func visibleRowRange() -> Range<Int>
    func preparedRowRange() -> Range<Int>
    func isDisplayedRowStale(at index: Int, expected: Node?) -> Bool
    /// A nil index leaves selection to the native update. An index of -1 clears it.
    func applyRowChange(_ change: RowBatchChange, selecting index: Int?)
    func selectionTarget(for row: Node) -> Node?
    func reportWindow(_ window: RowWindow?, for owner: Node)
}

@MainActor
protocol RowContainer: AnyObject {
    var rowModel: RowModel { get }
    var rowCount: Int { get }
    var selectedRow: Int { get }
    func visibleRowRange() -> Range<Int>
    func select(row: Int)
    func select(_ row: Node)
    func refreshCell(_ row: Node)
    func scroll(toRow row: Int)
}

@MainActor
final class RowModel {
    static let bulkLimit = 64
    static let overscan = 20

    private weak var presenter: (any RowPresenter)?
    private weak var owner: Node?
    private let post: (@escaping @MainActor @Sendable () -> Void) -> Void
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
    private var reportQueued = false
    private var pendingSelection: (row: Int, deliver: @MainActor @Sendable (Node) -> Void)?
    private var selectionRevision = 0
    // An index can stay selected while its row is outside the held window.
    // Remember that it had a node even after the node is released. The engine
    // can recycle its numeric ID and a recreated row has a new host identity.
    private var selectedIndex: Int?
    private weak var selectedNode: Node?

    var pendingRow: Int? { pendingSelection?.row }

    init(presenter: any RowPresenter, post: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void,
         isActive: @escaping (Node) -> Bool) {
        self.presenter = presenter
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
        post { [weak self] in
            guard let self else { return }
            self.reportQueued = false
            self.report()
        }
    }

    private func report() {
        guard let owner, let presenter, isActive(owner) else { return }
        presenter.reportWindow(request(in: presenter.visibleRowRange()), for: owner)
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
        if windowed || patches.count == Self.bulkLimit { bulk = true }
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

    func inserted(_ row: Node, in parent: Node) {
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
        let selected = presenter.selectedRow
        if windowed, let row = node(at: selected) {
            selectedIndex = selected
            selectedNode = row
        }
        if windowed || bulk { rows = owner.children.filter { $0.layoutName != nil } }
        start = nextStart
        total = windowed ? nextTotal : rows.count
        let stale = windowed && start + rows.count > total
        if previousTotal != total { asked = nil }

        let change: RowBatchChange
        if windowed {
            if previousTotal != total || stale {
                change = .reloadAll
            } else {
                var staleRows = IndexSet()
                for index in presenter.preparedRowRange().clamped(to: 0..<total)
                    where presenter.isDisplayedRowStale(at: index, expected: node(at: index)) {
                    staleRows.insert(index)
                }
                change = .refreshRows(staleRows)
            }
        } else if bulk {
            change = .reloadAll
        } else {
            change = patches.isEmpty ? .none : .patch(patches)
        }
        patches.removeAll(keepingCapacity: true)
        bulk = false
        // AppKit can retain selection by index across a reload. Follow a
        // surviving node to its new index, or clear selection when another
        // node takes its place. A placeholder can still be the original row.
        let replacement = node(at: selected)
        var selection: Int? = nil
        if selectedIndex == selected, replacement !== selectedNode {
            selection = selectedNode.flatMap { index(of: $0) }
            if selection == nil, replacement != nil { selection = -1 }
        }
        presenter.applyRowChange(change, selecting: selection)

        let actual = presenter.selectedRow
        if selection == -1 || actual != (selection ?? selected) {
            selectionChanged()
        } else {
            resolveSelection(at: actual, windowInvalidated: rows.isEmpty || stale || total < previousTotal, owner: owner)
        }
        queueReport()
    }

    private func resolveSelection(at selected: Int, windowInvalidated: Bool, owner: Node) {
        guard let pending = pendingSelection else { return }
        if windowInvalidated || pending.row != selected {
            invalidateSelectionDelivery()
        } else if let row = node(at: pending.row) {
            pendingSelection = nil
            if let target = presenter?.selectionTarget(for: row) {
                // Follow a moved row while the selection and its presented
                // node survive. A replacement child owns a different handler.
                let revision = selectionRevision
                post { [weak self, weak row, weak owner, weak target] in
                    guard let self, let row, let owner, let target, self.selectionRevision == revision,
                          row.parent === owner, self.isActive(owner),
                          let presenter = self.presenter, self.index(of: row) == presenter.selectedRow,
                          presenter.selectionTarget(for: row) === target else { return }
                    pending.deliver(target)
                }
            }
        }
    }

    func selectionChanged() {
        selectedIndex = nil
        selectedNode = nil
        invalidateSelectionDelivery()
    }

    private func invalidateSelectionDelivery() {
        pendingSelection = nil
        selectionRevision += 1
    }

    func selectPlaceholder(_ row: Int, deliver: @escaping @MainActor @Sendable (Node) -> Void) {
        guard windowed, !rows.isEmpty, row >= 0, row < total, node(at: row) == nil else { return }
        pendingSelection = (row, deliver)
        queueReport()
    }
}
