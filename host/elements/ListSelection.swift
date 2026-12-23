import Foundation

/// What a gesture does to the app's selection.
enum SelectionAsk {
    /// These rows and no others.
    case replaced(IndexSet)
    /// The selection with some rows more and some fewer.
    case changed(added: IndexSet, removed: IndexSet)
}

/// The selection as far as the list knows it, by position, and AppKit's rules
/// for changing it. AppKit applies them to its own highlights, which lack
/// every row the list doesn't hold, so the list applies them here. A row it
/// holds says whether it is selected. For the others the user's gestures say
/// so, until the positions mean other rows. The model `list_selection.qnt`
/// has the same rules.
struct ListSelection {
    private(set) var total = 0
    private(set) var selected = IndexSet()
    /// Rows that can't be selected. A block of selected rows runs across them.
    private(set) var blocked = IndexSet()
    private var known = IndexSet()
    /// The places whose rows the list has held. A gesture can also tell it
    /// about a row it never saw, which might be a heading.
    private var observed = IndexSet()
    private var held = 0..<0
    /// The number of selected rows the app last sent, and the numbers that the
    /// last gesture can lead to. A row the list never saw makes them uncertain.
    private var count = 0
    private var expected = 0...0
    /// A row that Shift-Space took out. The next Shift-arrow goes on from it.
    private var resume: Int?
    /// How often the list has forgotten what it knew.
    private(set) var forgotten = 0

    private var all: IndexSet { IndexSet(integersIn: 0..<total) }
    private var knowsAll: Bool { known.count == total }

    /// The positions mean other rows now.
    mutating func forget(total: Int, count: Int) {
        let before = forgotten
        self = ListSelection()
        forgotten = before + 1
        self.total = total
        self.count = count
        expected = count...count
    }

    /// Take what the held rows say. If a row says something else than the list
    /// expected, the app changed its selection without a gesture, and the list
    /// can't tell what else it changed. Answers whether that is so.
    mutating func observe(_ held: Range<Int>, selected now: IndexSet, blocked headings: IndexSet) -> Bool {
        self.held = held.clamped(to: 0..<total)
        let rows = IndexSet(integersIn: self.held)
        let told = rows.intersection(known).subtracting(headings)
        let differs = !selected.intersection(told).symmetricDifference(now.intersection(told)).isEmpty
        if differs { forgetOthers() }
        selected = selected.subtracting(rows).union(now)
        blocked = blocked.subtracting(rows).union(headings)
        known = known.union(rows)
        observed = observed.union(rows)
        return differs
    }

    /// Take the number of rows the app says it has selected, before what the
    /// held rows say. Only this can tell that the app let go of rows the list
    /// doesn't hold. Answers whether the last gesture doesn't explain it.
    mutating func count(_ count: Int) -> Bool {
        guard count != self.count else { return false }
        let explained = expected.contains(count)
        self.count = count
        expected = count...count
        if !explained { forgetOthers() }
        return !explained
    }

    /// The turn of a gesture has ended. A number that fits is the answer, and
    /// any other after it is a change the app made by itself. If none fits,
    /// the answer comes later.
    mutating func settle() {
        if expected.contains(count) { expected = count...count }
    }

    /// Forgetting costs the user one Shift-click. A selection the app no longer
    /// has would cost them the wrong rows.
    private mutating func forgetOthers() {
        selected = IndexSet()
        known = IndexSet()
        expected = count...count
        resume = nil
        forgotten += 1
    }

    /// The rows to ask for when only `row` can tell where a block ends: from it
    /// away from what the list knows.
    func unknownRows(from row: Int, count: Int) -> ClosedRange<Int> {
        let above = row == 0 || known.contains(row - 1), below = row == total - 1 || known.contains(row + 1)
        let before = above == below ? count / 2 : above ? 0 : count
        return max(row - before, 0)...min(row + count - before, total - 1)
    }

    /// The app has been asked. Expect it to agree. The rows it sends say if it
    /// didn't.
    mutating func apply(_ ask: SelectionAsk, takingOut lead: Int? = nil) {
        resume = lead
        switch ask {
        case .replaced(let rows):
            selected = rows
            known = all
            expected = rows.intersection(observed).count...rows.count
        case .changed(let added, let removed):
            let before = selected
            selected = selected.union(added).subtracting(removed)
            let grows = selected.count - before.count
            // A row the list never saw can be a heading, and one it doesn't
            // know about can be selected already, or not be.
            let unsureAdded = added.subtracting(before).subtracting(observed.intersection(known)).count
            let unsureRemoved = removed.subtracting(before).subtracting(known).count
            let least = expected.lowerBound + grows - unsureAdded - unsureRemoved
            let most = expected.upperBound + grows + removed.intersection(before).subtracting(observed).count
            expected = max(least, 0)...max(most, 0)
            known = known.union(added).union(removed)
        }
    }

    /// The app chooses what Select All means. Taking a row out that it left
    /// out changes nothing, so expect all of them.
    mutating func applySelectAll() { apply(.replaced(all.subtracting(blocked))) }

    private struct Block {
        let rows: IndexSet
        let first: Int
        let last: Int
        /// A row next to it that the list has yet to see.
        let unseen: Int?
    }

    /// The selected rows that touch `place` without a gap.
    private func block(at place: Int) -> Block? {
        guard selected.contains(place) else { return nil }
        let gaps = all.subtracting(selected.union(blocked)) as NSIndexSet
        let before = gaps.indexLessThanIndex(place)
        let after = gaps.indexGreaterThanIndex(place)
        let lower = before == NSNotFound ? 0 : before + 1
        let upper = after == NSNotFound ? total : after
        let rows = IndexSet(integersIn: lower..<upper).intersection(selected)
        return Block(rows: rows, first: rows.first ?? place, last: (rows as NSIndexSet).lastIndex,
                     unseen: lower > 0 && !known.contains(lower - 1) ? lower - 1
                         : upper < total && !known.contains(upper) ? upper : nil)
    }

    /// Where the next range starts when no click said so: the last block.
    private var openingAnchor: Int? { firstOfLastBlock(selected) }

    /// The same among the rows the list holds, for an accessibility client,
    /// which can't know the others.
    var heldAnchor: Int? { firstOfLastBlock(selected.intersection(IndexSet(integersIn: held))) }

    func firstOfLastBlock(_ rows: IndexSet) -> Int? {
        let last = (rows as NSIndexSet).lastIndex
        guard last != NSNotFound else { return nil }
        let gap = (all.subtracting(rows.union(blocked)) as NSIndexSet).indexLessThanIndex(last)
        return gap == NSNotFound ? rows.first : (rows as NSIndexSet).indexGreaterThanIndex(gap)
    }

    /// The anchor of a range to a clicked row. Without any selection AppKit
    /// starts at the first row.
    func anchorForRange(_ anchor: Int?) -> Int? {
        anchor ?? (knowsAll ? openingAnchor ?? next(after: -1, 1) : nil)
    }

    /// The nearest row in a direction that can be selected.
    func next(after place: Int, _ direction: Int) -> Int? {
        let rows = all.subtracting(blocked) as NSIndexSet
        let next = direction > 0 ? (place < 0 ? rows.firstIndex : rows.indexGreaterThanIndex(place))
            : (place >= total ? rows.lastIndex : rows.indexLessThanIndex(place))
        return next == NSNotFound ? nil : next
    }

    /// Shift-click. The rows from the anchor take the place of the block at
    /// each end. Other blocks stay.
    func extend(from anchor: Int, to end: Int) -> Step {
        var replaced = IndexSet()
        for place in [anchor, end] {
            guard known.contains(place) else { return .reads(place) }
            guard let block = block(at: place) else { continue }
            if let unseen = block.unseen { return .reads(unseen) }
            replaced = replaced.union(block.rows)
        }
        let range = IndexSet(integersIn: min(anchor, end)..<(max(anchor, end) + 1)).subtracting(blocked)
        // Send the rows again that only a gesture says are selected.
        let shown = selected.intersection(IndexSet(integersIn: held))
        return .move(Move(ask: .changed(added: range.subtracting(shown), removed: replaced.subtracting(range)), anchor: anchor, shows: end))
    }

    /// What to ask, where the next range starts, and the row to scroll to.
    struct Move {
        let ask: SelectionAsk
        let anchor: Int?
        let shows: Int
    }

    enum Step {
        /// Nothing more in that direction.
        case none
        /// Only this row can tell where a block of selected rows ends.
        case reads(Int)
        /// This row has to arrive before the list can tell what it is.
        case needs(Int)
        /// The next range starts at another row. The selection stays.
        case anchored(Int)
        case move(Move)
    }

    /// The end of the anchor's block that an arrow moves. An anchor inside
    /// the block goes to the other end.
    private func ends(_ anchor: Int, _ direction: Int) -> (anchor: Int, lead: Int) {
        guard let block = block(at: anchor) else { return (anchor, anchor) }
        if anchor == block.first { return (anchor, block.last) }
        if anchor == block.last { return (anchor, block.first) }
        return direction > 0 ? (block.first, block.last) : (block.last, block.first)
    }

    private func edge(_ direction: Int) -> Int? { direction > 0 ? next(after: total, -1) : next(after: -1, 1) }

    /// Shift with an arrow moves the end of the block away from the anchor or
    /// back to it, by one row that can be selected.
    func extend(from start: Int?, _ direction: Int) -> Step {
        if let resume {
            return next(after: resume, direction).map { add($0, anchor: $0) } ?? .none
        }
        guard let start = start ?? openingAnchor else {
            return knowsAll ? edge(-direction).map { add($0, anchor: $0) } ?? .none : .none
        }
        if let unseen = block(at: start)?.unseen { return .reads(unseen) }
        let (anchor, lead) = ends(start, direction)
        // From inside a block the first press only chooses the end to move.
        if anchor != start { return .anchored(anchor) }
        guard let next = next(after: lead, direction) else { return .none }
        if direction > 0 ? lead >= anchor : lead <= anchor { return add(next, anchor: anchor) }
        return .move(Move(ask: .changed(added: IndexSet(), removed: IndexSet(integer: lead)), anchor: anchor, shows: next))
    }

    private func add(_ row: Int, anchor: Int) -> Step {
        guard held.contains(row) else { return .needs(row) }
        return .move(Move(ask: .changed(added: IndexSet(integer: row), removed: IndexSet()), anchor: anchor, shows: row))
    }

    /// Shift and Option with an arrow select from the block to the end of the
    /// list and nothing else.
    func extendToEnd(from start: Int?, _ direction: Int) -> Step {
        guard let start = start ?? openingAnchor, let edge = edge(direction) else { return .none }
        let block = block(at: start)
        if let unseen = block?.unseen { return .reads(unseen) }
        let from = direction > 0 ? block?.first ?? start : block?.last ?? start
        let rows = IndexSet(integersIn: min(from, edge)..<(max(from, edge) + 1)).subtracting(blocked)
        return .move(Move(ask: .replaced(rows), anchor: start, shows: edge))
    }

    /// An arrow alone selects the next row, or the same one at the end of the
    /// list. Option goes to the first or last row.
    func move(from start: Int?, _ direction: Int, toEnd: Bool) -> Step {
        let row: Int?
        if toEnd {
            row = edge(direction)
        } else if let lead = resume ?? (start ?? openingAnchor).map({ ends($0, direction).lead }) {
            row = next(after: lead, direction) ?? lead
        } else {
            row = edge(-direction)
        }
        guard let row else { return .none }
        guard held.contains(row) else { return .needs(row) }
        return .move(Move(ask: .replaced(IndexSet(integer: row)), anchor: row, shows: row))
    }

    /// Command takes a row out or puts it in, and says where the next range
    /// starts.
    func toggle(_ row: Int) -> Move {
        guard selected.contains(row) else {
            return Move(ask: .changed(added: IndexSet(integer: row), removed: IndexSet()), anchor: row, shows: row)
        }
        let rows = selected as NSIndexSet
        let after = rows.indexGreaterThanIndex(row)
        let anchor = after == NSNotFound ? rows.indexLessThanIndex(row) : after
        return Move(ask: .changed(added: IndexSet(), removed: IndexSet(integer: row)),
                    anchor: anchor == NSNotFound ? nil : anchor, shows: row)
    }

    /// Shift-Space does the same with the row that the arrows moved last.
    func toggleLead(from start: Int?) -> Move? {
        guard let row = resume ?? (start ?? openingAnchor).map({ ends($0, 1).lead }), held.contains(row),
              !blocked.contains(row) else { return nil }
        return toggle(row)
    }
}
