import AppKit
import HostCore

/// A form grid holds one native row per element child, including empty rows.
@MainActor
final class GridBox: NSView {
    struct Cell: Equatable {
        let view: NSView?
        let fills: Bool
    }

    struct Row {
        let id: ObjectIdentifier
        let cells: [Cell]

        func spanStart(columns: Int) -> Int? {
            cells.isEmpty || cells.count == columns ? nil : cells.count - 1
        }
    }

    private var rows: [Row] = []
    private(set) var columns: [String] = []
    private(set) var nativeGrid = NSGridView(frame: .zero)
    var numberOfRows: Int { rows.count }

    func hold(_ desired: [Row], columns: [String], attrs: [String: String], in owner: WindowHost) {
        let placements = columns.map(Self.placement)
        let across = Host.points(attrs["column-spacing"] ?? "8", "form grid column-spacing")
        let down = Host.points(attrs["row-spacing"] ?? "8", "form grid row-spacing")
        let alignment = Self.baseline(attrs["baseline"] ?? "first-baseline")

        let focus = owner.focusResponder.flatMap { $0.isDescendant(of: self) ? $0 : nil }
        let editor = owner.window.firstResponder as? NSTextView
        let selection = focus == nil ? nil : editor?.selectedRange()
        let rebuild = nativeGrid.numberOfColumns != placements.count || !updateRows(desired)
        if rebuild {
            replaceGrid(columns: placements.count)
            for (index, row) in desired.enumerated() { insert(row, at: index) }
            owner.loopDirty = true
        }
        if rebuild || self.columns != columns {
            self.columns = columns
            for (index, placement) in placements.enumerated() { nativeGrid.column(at: index).xPlacement = placement }
        }
        if nativeGrid.columnSpacing != across { nativeGrid.columnSpacing = across }
        if nativeGrid.rowSpacing != down { nativeGrid.rowSpacing = down }
        if nativeGrid.rowAlignment != alignment { nativeGrid.rowAlignment = alignment }

        if let focus, focus.isDescendant(of: self), owner.focusResponder !== focus, owner.setFocus(focus),
           let selection, let editor = owner.window.firstResponder as? NSTextView {
            editor.setSelectedRange(selection)
        }
    }

    private func replaceGrid(columns: Int) {
        nativeGrid.removeFromSuperview()
        rows.removeAll()
        nativeGrid = NSGridView(numberOfColumns: columns, rows: 0)
        nativeGrid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(nativeGrid)
        NSLayoutConstraint.activate([
            nativeGrid.topAnchor.constraint(equalTo: topAnchor),
            nativeGrid.bottomAnchor.constraint(equalTo: bottomAnchor),
            nativeGrid.leadingAnchor.constraint(equalTo: leadingAnchor),
            nativeGrid.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    /// AppKit cannot unmerge a cell or remove or move a row containing a
    /// merge. Keep the grid and its field editors mounted when the same
    /// changes can be expressed with unmerged rows or cell replacements.
    private func updateRows(_ desired: [Row]) -> Bool {
        let count = nativeGrid.numberOfColumns
        let keep = Set(desired.map(\.id))
        for index in rows.indices.reversed() where !keep.contains(rows[index].id) {
            guard rows[index].spanStart(columns: count) == nil else { return false }
            nativeGrid.removeRow(at: index)
            rows.remove(at: index)
        }
        for (index, row) in desired.enumerated() {
            guard let before = rows.firstIndex(where: { $0.id == row.id }) else {
                insert(row, at: index)
                continue
            }
            let span = row.spanStart(columns: count)
            guard span == rows[before].spanStart(columns: count) else { return false }
            if before != index {
                if span == nil {
                    moveRow(from: before, to: index)
                } else {
                    // Shift an existing merged row forward by moving its
                    // preceding unmerged rows out of the way.
                    let preceding = index..<before
                    guard preceding.allSatisfy({ rows[$0].spanStart(columns: count) == nil }) else { return false }
                    for _ in preceding { moveRow(from: index, to: rows.count - 1) }
                }
            }
            updateCells(row, at: index)
        }
        return true
    }

    private func moveRow(from: Int, to: Int) {
        nativeGrid.moveRow(at: from, to: to)
        let moved = rows.remove(at: from)
        rows.insert(moved, at: to)
    }

    private func updateCells(_ row: Row, at index: Int) {
        let previous = rows[index].cells
        guard previous != row.cells else { return }
        let empty = NSGridCell.emptyContentView
        // A view can move to another cell. Clear vacated positions before
        // attaching any of the moved views to their new native cells.
        for (column, cell) in previous.enumerated() where cell.view != nil {
            if column >= row.cells.count || cell.view !== row.cells[column].view {
                nativeGrid.cell(atColumnIndex: column, rowIndex: index).contentView = empty
            }
        }
        for (column, cell) in row.cells.enumerated() {
            if let view = cell.view, column >= previous.count || view !== previous[column].view {
                view.translatesAutoresizingMaskIntoConstraints = false
                nativeGrid.cell(atColumnIndex: column, rowIndex: index).contentView = view
            }
            setPlacement(of: cell, column: column, row: index)
        }
        rows[index] = row
    }

    private func insert(_ row: Row, at index: Int) {
        let empty = NSGridCell.emptyContentView
        let views = row.cells.map { cell -> NSView in
            guard let view = cell.view else { return empty }
            view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        let missing = nativeGrid.numberOfColumns - views.count
        nativeGrid.insertRow(at: index, with: views + Array(repeating: empty, count: missing))
        if let start = row.spanStart(columns: nativeGrid.numberOfColumns) {
            nativeGrid.mergeCells(
                inHorizontalRange: NSRange(location: start, length: missing + 1),
                verticalRange: NSRange(location: index, length: 1))
        }
        for (column, cell) in row.cells.enumerated() { setPlacement(of: cell, column: column, row: index) }
        rows.insert(row, at: index)
    }

    private func setPlacement(of cell: Cell, column: Int, row: Int) {
        nativeGrid.cell(atColumnIndex: column, rowIndex: row).xPlacement = cell.fills ? .fill : .inherited
    }

    private static func placement(_ word: String) -> NSGridCell.Placement {
        switch word {
        case "leading": return .leading
        case "center": return .center
        case "trailing": return .trailing
        case "fill": return .fill
        default: fatal("ui-form-grid: unknown column placement \(word)")
        }
    }

    private static func baseline(_ word: String) -> NSGridRow.Alignment {
        switch word {
        case "first-baseline": return .firstBaseline
        case "last-baseline": return .lastBaseline
        case "unaligned": return .none
        default: fatal("ui-form-grid: unknown baseline \(word)")
        }
    }
}

extension Host {
    func arrangeGrid(_ grid: GridBox, _ owner: Node) {
        let word = owner.attrs["columns"] ?? "trailing leading"
        let columns = word.isEmpty ? [] : word.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !columns.isEmpty else { fatal("ui-form-grid: columns must not be empty") }
        let rows = owner.children.compactMap { row -> GridBox.Row? in
            guard let name = row.layoutName else { return nil }
            guard name == "ui-form-row" else { fatal("ui-form-grid: expected a ui-form-row child, got \(name)") }
            let cells = row.children.filter(\.isLayoutSlot)
            guard cells.count <= columns.count else {
                fatal("ui-form-grid: row has \(cells.count) cells for \(columns.count) columns")
            }
            return GridBox.Row(id: ObjectIdentifier(row), cells: cells.map { child in
                let shown = shownNode(child)
                return GridBox.Cell(view: shown?.view,
                                    fills: shown?.name == "ui-divider" || (shown?.attrs["width"] ?? "auto").hasPrefix("fill"))
            })
        }
        grid.hold(rows, columns: columns, attrs: owner.attrs, in: controlWindow(of: owner))
    }
}
