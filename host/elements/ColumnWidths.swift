import AppKit

/// Which columns of a table take the room that the others leave, and which have the
/// width that a person gave them.
@MainActor
final class ColumnWidths {
    private var filling: Set<NSUserInterfaceItemIdentifier> = []
    private var chosen: Set<NSUserInterfaceItemIdentifier> = []
    /// The width that each filling column got here.
    private var given: [NSUserInterfaceItemIdentifier: CGFloat] = [:]
    private var isSharing = false

    func declare(_ columns: [ListColumn]) {
        for column in columns where column.points == nil { filling.insert(column.identifier) }
    }

    var sharesRoom: Bool { !filling.isEmpty }

    func fills(_ column: NSTableColumn) -> Bool { filling.contains(column.identifier) }

    /// The width to keep for a later launch, or nil if nobody chose one.
    func chosenWidth(of column: NSTableColumn) -> CGFloat? { chosen.contains(column.identifier) ? column.width : nil }

    func choose(_ identifier: NSUserInterfaceItemIdentifier) {
        chosen.insert(identifier)
        filling.remove(identifier)
        given.removeValue(forKey: identifier)
    }

    /// AppKit says this once at the end of a drag, and for each key press. False if the
    /// column only got its share of the room, of which AppKit can tell late.
    func resized(_ note: Notification, in table: NSTableView) -> Bool {
        guard let column = note.userInfo?["NSTableColumn"] as? NSTableColumn, given[column.identifier] != column.width else { return false }
        choose(column.identifier)
        share(in: table)
        return true
    }

    /// The columns keep still while a person drags an edge, because the edge would move
    /// away from the pointer.
    func shareUnlessDragged(in table: NSTableView) {
        if (table.headerView?.resizedColumn ?? -1) < 0 { share(in: table) }
    }

    private func share(in table: NSTableView) {
        guard sharesRoom, !isSharing, table.numberOfColumns > 0, let clip = table.enclosingScrollView?.contentView else { return }
        let columns = table.tableColumns
        let first = table.rect(ofColumn: 0), last = table.rect(ofColumn: columns.count - 1)
        // The spacing between the columns, and the margins of the table's style.
        let around = first.minX + last.maxX - columns.reduce(0) { $0 + $1.width }
        let taken = columns.reduce(0) { fills($1) ? $0 : $0 + $1.width }
        let open = columns.filter(fills)
        let widths = Self.shares(of: clip.bounds.width - around - taken, among: open.map { ($0.minWidth, $0.maxWidth) })
        isSharing = true
        defer { isSharing = false }
        var changed = false
        // AppKit would move the cells and the headings there over time.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        defer { NSAnimationContext.endGrouping() }
        for (column, width) in zip(open, widths) {
            given[column.identifier] = width
            guard column.width != width else { continue }
            column.width = width
            changed = true
        }
        // AppKit makes the table narrower only when it tiles.
        if changed { table.tile() }
    }

    /// Equal shares in whole points. A column at one of its limits leaves the rest of its share
    /// to the others, or takes what it needs from them.
    static func shares(of room: CGFloat, among limits: [(least: CGFloat, most: CGFloat)]) -> [CGFloat] {
        var widths = [CGFloat?](repeating: nil, count: limits.count)
        var room = max(0, room), count = limits.count
        while count > 0 {
            let share = room / CGFloat(count)
            var excess: CGFloat = 0
            for (index, limit) in limits.enumerated() where widths[index] == nil {
                excess += min(limit.most, max(limit.least, share)) - share
            }
            // Settle only the columns whose limits decide it: the others may get another share.
            var settled = false
            for (index, limit) in limits.enumerated() where widths[index] == nil {
                let width: CGFloat
                if excess >= 0, limit.least > share { width = limit.least }
                else if excess <= 0, limit.most < share { width = limit.most }
                else { continue }
                widths[index] = width
                room = max(0, room - width)
                count -= 1
                settled = true
            }
            if !settled { break }
        }
        var edge: CGFloat = 0
        let share = count > 0 ? room / CGFloat(count) : 0
        return widths.map { width in
            if let width { return width }
            // Thirds of a point are not exact, and the last edge must not fall short.
            let start = (edge + 0.001).rounded(.down)
            edge += share
            return (edge + 0.001).rounded(.down) - start
        }
    }
}
