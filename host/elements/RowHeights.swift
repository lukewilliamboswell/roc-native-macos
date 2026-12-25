import AppKit
import HostCore

/// The heights of a table's rows. The layout of the host knows them, so AppKit
/// doesn't work them out with constraints: such a row would keep the height
/// that it had first, whatever its cells need later. AppKit asks for the rows
/// near those it shows, and keeps each answer until it is told of another. A
/// new row is measured once its cells are in the window, where the controls
/// give the answer that lasts.
@MainActor
final class RowHeights {
    /// The least height of a row unless the app gives another.
    static let usualLeast: CGFloat = 16
    var least = RowHeights.usualLeast
    /// The same for a cell of a named column, or 0 where the app gave none.
    var leastOfCell: CGFloat { least == RowHeights.usualLeast ? 0 : least }
    private var changed: [RegionCell] = []
    /// AppKit has just put these in a row, which wasn't in sight before.
    private var arrived: [RegionCell] = []
    /// Whether a row has been measured, whose height the rows without cells have.
    private var isOpen = false
    /// The row that a scroll has to leave in sight.
    fileprivate var wanted: (row: Int, of: Int)?
    /// The rows are being told of their heights, and the scroll follows.
    private(set) var isMoving = false

    /// The table asked for the cell, so its row is new or comes back.
    func arrive(_ cell: RegionCell, in table: NSTableView) {
        arrived.append(cell)
        check(cell, in: table)
    }

    /// The cell needs another height.
    func check(_ cell: RegionCell, in table: NSTableView) {
        guard !cell.checksHeight else { return }
        cell.checksHeight = true
        changed.append(cell)
        table.needsLayout = true
    }

    /// AppKit makes the rows that are in sight at the heights that it knows. So
    /// measure the first one before AppKit makes any, and take its height for all
    /// others. AppKit then puts the same cells in their row.
    fileprivate func open(_ table: RowTable, layout: () -> Void) {
        let shown = table.rows(in: table.visibleRect)
        guard !isOpen, table.window != nil, shown.length > 0,
              let cells = (shown.location..<shown.location + shown.length).lazy.compactMap(table.usualCells).first else { return layout() }
        // Controls give the answer that lasts only in a window.
        let loose = cells.filter { $0.superview == nil }
        for cell in loose { table.addSubview(cell) }
        for cell in cells { (cell as? RegionCell)?.measure() }
        if let height = table.tallest(of: cells) {
            isOpen = true
            table.rowHeight = height
            tell(table, IndexSet(integersIn: 0..<table.numberOfRows), new: [])
        }
        layout()
        // At the new heights the row can be out of sight.
        for cell in loose where cell.superview === table { cell.removeFromSuperview() }
    }

    /// Tell AppKit which rows need another height. The rows that this brings
    /// in sight can need another one too.
    fileprivate func settle(_ table: RowTable, layout: () -> Void) {
        while !changed.isEmpty {
            let cells = changed
            changed.removeAll(keepingCapacity: true)
            var rows = IndexSet(), new = IndexSet()
            for cell in arrived where cell.superview != nil {
                let row = table.row(for: cell)
                if row >= 0 { new.insert(row) }
            }
            arrived.removeAll(keepingCapacity: true)
            for cell in cells {
                cell.checksHeight = false
                // A row that is out of sight again is checked when it returns.
                if cell.superview != nil { cell.measure() }
            }
            for cell in cells {
                let row = table.row(for: cell)
                if row >= 0, table.rect(ofRow: row).height - table.intercellSpacing.height != table.height(ofRow: row) { rows.insert(row) }
            }
            guard !rows.isEmpty else { continue }
            tell(table, rows, new: new)
            layout()
        }
        wanted = nil
    }

    /// The row that a person works in stays where it is, or else the first one
    /// that was in sight already. So a row above it that grows, such as one that
    /// a scroll up has just brought in, moves nothing in sight.
    private func tell(_ table: NSTableView, _ rows: IndexSet, new: IndexSet) {
        let clip = table.enclosingScrollView?.contentView
        let range = table.rows(in: table.visibleRect), shown = range.location..<range.location + range.length
        let used = focusedRow(of: table).flatMap { shown.contains($0) ? $0 : nil }
        let kept = used ?? shown.first { !new.contains($0) } ?? shown.lowerBound
        let y = shown.isEmpty ? 0 : table.rect(ofRow: kept).minY
        isMoving = true
        // AppKit would move the rows there over time.
        CATransaction.begin()
        CATransaction.setAnimationDuration(0)
        table.noteHeightOfRows(withIndexesChanged: rows)
        CATransaction.commit()
        if let wanted, wanted.of == table.numberOfRows {
            table.scrollRowToVisible(wanted.row)
        } else if !shown.isEmpty, kept < table.numberOfRows, let clip {
            let moved = table.rect(ofRow: kept).minY - y
            // At the top, a row that comes in front of the others is in sight.
            let top = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: -.greatestFiniteMagnitude), size: clip.bounds.size)).minY
            if moved != 0, used != nil || clip.bounds.minY > top {
                clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: moved)).origin)
            }
        }
        isMoving = false
        if let clip { table.enclosingScrollView?.reflectScrolledClipView(clip) }
    }

    private func focusedRow(of table: NSTableView) -> Int? {
        guard let view = table.window?.firstResponder as? NSView, view !== table, view.isDescendant(of: table) else { return nil }
        let row = table.row(for: view)
        return row < 0 ? nil : row
    }

    // MARK: The scroll bar

    /// What decides whether the rows need the bar, besides their heights.
    private struct Room: Equatable {
        let size: NSSize
        let rows: Int
        let contents: Int
    }
    /// Counts what the app changed in the cells, and the cells whose heights
    /// were an estimate until now.
    private var contents = 0
    private var barCame: Room?

    func contentChanged() { contents += 1 }

    /// A bar that takes room makes the columns narrower, and a row can be lower
    /// then, such as one with a picture. The rows then fit without the bar, but
    /// not without its room. So a bar stays that has come and would go again,
    /// until the app or the person changes something.
    func keepBar(in area: NSScrollView, _ table: NSTableView, _ tile: () -> Void) {
        let room = Room(size: area.frame.size, rows: table.numberOfRows, contents: contents)
        let wasShown = area.scrollerStyle == .legacy && area.verticalScroller?.isHidden == false
        if let barCame, barCame != room {
            self.barCame = nil
            area.autohidesScrollers = true
        }
        tile()
        guard area.scrollerStyle == .legacy, let bar = area.verticalScroller else { return }
        if !wasShown, !bar.isHidden { barCame = room }
        if wasShown, bar.isHidden, barCame == room {
            area.autohidesScrollers = false
            tile()
        }
    }
}

extension NSScrollView {
    /// The frame around a list, an outline, tiles or a text area.
    func showBorder(_ word: String?) {
        switch word ?? "bezel" {
        case "bezel": borderType = .bezelBorder
        case "none": borderType = .noBorder
        case let other: fatal("border \(other) is not bezel or none")
        }
    }

    func paintBackground(_ word: String?) {
        backgroundColor = word.map(Host.color) ?? .controlBackgroundColor
        drawsBackground = word != "clear"
    }

    func showBackground(_ word: String?, behind table: any RowTable) {
        paintBackground(word)
        table.backgroundColor = backgroundColor
        joinPane(table, showing: word)
        table.colorHeader(over: word)
        table.colorLines()
    }

    /// The rows of a sidebar lie on the pane itself, without a frame of their own, and
    /// without a surface unless the app gives them one. AppKit knows an automatic
    /// table's style once it is in its window.
    func joinPane(_ table: any RowTable, showing background: String?) {
        if table.effectiveStyle == .sourceList, table.rowTint != nil {
            // AppKit shows the selection of a source list with a material, which takes no
            // colour. An inset row has the same shape and is drawn.
            table.isTintedSidebar = true
            table.style = .inset
            if !(table is NSOutlineView) { table.noteNumberOfRowsChanged() }
        }
        guard table.isSidebar else { return }
        if background == nil {
            drawsBackground = false
            if table.isTintedSidebar { table.backgroundColor = .clear }
        } else {
            // AppKit takes the surface away when the table gets this style.
            paintBackground(background)
            table.backgroundColor = backgroundColor
        }
        borderType = .noBorder
    }

    /// AppKit makes room for a header above the rows, and doesn't scroll by it. So
    /// the first row would open under the header.
    func keepFirstRow(_ tile: () -> Void) {
        let clip = contentView, y = clip.bounds.minY, inset = clip.contentInsets.top
        tile()
        let more = clip.contentInsets.top - inset
        guard more != 0, clip.bounds.minY == y else { return }
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: -more)).origin)
        reflectScrolledClipView(clip)
    }
}

/// A table whose rows are as high as `RowHeights` says.
@MainActor
protocol RowTable: NSTableView {
    var heights: RowHeights { get }
    /// The colour that the app gave the selected rows.
    var rowTint: NSColor? { get }
    /// The colour that the app gave the lines.
    var lineTint: NSColor? { get set }
    /// Whether this would be a source list if its selection had no colour of the app's.
    var isTintedSidebar: Bool { get set }
    /// What the cells of a row need, or the height of a row without cells.
    func height(ofRow row: Int) -> CGFloat
    /// The cells of a row that can stand for the rows without cells, or nil for a
    /// heading and for a row that has not loaded.
    func usualCells(ofRow row: Int) -> [NSTableCellView]?
    /// The innermost menu around a row, or the one that the list has for all of them.
    func menuDeclaration(ofRow row: Int) -> Node?
}

extension RowTable {
    /// Whether the rows lie on the pane itself.
    var isSidebar: Bool { isTintedSidebar || effectiveStyle == .sourceList }

    /// Give the header, if there is one, the colour that the app put behind the rows.
    func colorHeader(over background: String?) {
        guard let header = headerView else { return }
        let isColored = background != nil && background != "clear"
        if isColored != (header is ColumnHeader) {
            headerView = isColored ? ColumnHeader(frame: header.frame) : NSTableHeaderView(frame: header.frame)
        }
        headerView?.needsDisplay = true
    }

    /// The lines and the least height of the rows, which are as the app declared them.
    func showRows(_ owner: Node, _ name: String) {
        let words = (owner.attrs["grid"] ?? "none none").split(separator: " ", omittingEmptySubsequences: false)
        guard words.count == 2 else { fatal("\(name): unknown grid") }
        var lines: NSTableView.GridLineStyle
        switch words[0] {
        case "none": lines = []
        case "solid": lines = .solidHorizontalGridLineMask
        case "dashed": lines = .dashedHorizontalGridLineMask
        default: fatal("\(name): unknown grid")
        }
        switch words[1] {
        case "none": break
        // Without named columns there is nothing to divide.
        case "solid": if headerView != nil { lines.insert(.solidVerticalGridLineMask) }
        default: fatal("\(name): unknown grid")
        }
        gridStyleMask = lines
        lineTint = Host.tint(owner.attrs["grid-tint"])
        colorLines()
        heights.least = owner.attrs["min-row-height"].map { Host.points($0, "min-row-height") } ?? RowHeights.usualLeast
        switch owner.attrs["stripes"] ?? "plain" {
        case "plain": break
        case "striped": usesAlternatingRowBackgroundColors = true
        default: fatal("\(name): unknown stripes")
        }
    }

    /// The colour of the lines goes with the background, which can change by itself.
    func colorLines() {
        gridColor = lineTint.map { GridLine.color($0, on: backgroundColor) } ?? GridLine.usual
    }

    var hasRowLines: Bool { !gridStyleMask.isDisjoint(with: [.solidHorizontalGridLineMask, .dashedHorizontalGridLineMask]) }

    func layoutRows(_ layout: () -> Void) {
        heights.open(self, layout: layout)
        heights.settle(self, layout: layout)
    }

    /// The rows near `row` are measured only once they are in sight, so look
    /// again then.
    func keepInSight(_ row: Int) {
        heights.wanted = (row, numberOfRows)
        needsLayout = true
    }

    /// What the tallest cell needs, or nil if none has been measured. A heading
    /// keeps its own height whatever the app wants for the rows.
    func tallest(of cells: [NSTableCellView], isHeading: Bool = false) -> CGFloat? {
        let tallest = cells.reduce(0) { max($0, ($1 as? RegionCell)?.height ?? 0) }
        return tallest > 0 ? max(tallest, isHeading ? RowHeights.usualLeast : heights.least) : nil
    }
}
