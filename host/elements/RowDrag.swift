import AppKit
import HostCore

// Dragging rows. AppKit follows the pointer and draws the line between rows.
// The app hears of a drag twice: which row it began on, and where it ended.

/// What a dragged row puts on the pasteboard. The engine holds the rows, so it says
/// nothing, and no other app can take it.
private final class LiftedRow: NSObject, NSPasteboardWriting {
    static let type = NSPasteboard.PasteboardType("roc-native-macos.row")

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { [Self.type] }
    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? { NSNumber(value: 0) }
}

extension ListBox {
    /// The table whose rows this list moves. Lists with the same one take each other's rows.
    private var movedTable: String? { selectionOwner?.attrs["moves"] }

    func takesDrags(_ on: Bool) {
        guard on else { return table.unregisterDraggedTypes() }
        table.registerForDraggedTypes([LiftedRow.type])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
    }

    func canLift(_ row: Int) -> Bool { movedTable != nil && acceptsSelection && canSelect(row) }

    func takesRows(of source: ListBox) -> Bool {
        guard let movedTable, acceptsSelection, let owner = selectionOwner, host?.window(of: owner)?.hasAttachedSheet == false else { return false }
        return source.movedTable == movedTable && source.host === host
    }

    /// The engine lifts all selected rows if this is one of them.
    func lift(_ row: ListPlace) { send("lift", at: row) }

    func drop(from source: ListBox, into gap: ListPlace) {
        let drag = source.drags
        host?.inOrder(of: self, after: source) { [weak self] in
            // The row can have left before the turn of the lift, and a window that closes
            // doesn't wait for that turn.
            guard source.liftedDrag == drag else { return source.ignoreClick() }
            self?.send("drop", at: gap)
        }
    }

    // MARK: What AppKit asks

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        // AppKit still counts the row where it was pressed, if rows came or went since.
        let place = pressedPlace ?? ListPlace(row, in: rowModel)
        guard let index = place.index(in: rowModel), canLift(index) else { return nil }
        liftedRow = place
        return LiftedRow()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint, forRowIndexes rows: IndexSet) {
        guard let row = liftedRow else { return }
        liftedRow = nil
        pressBecameDrag()
        lift(row)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard let source = (info.draggingSource as? ListTable)?.list, takesRows(of: source) else { return [] }
        if operation == .on {
            let isBelow = row >= 0 && table.convert(info.draggingLocation, from: nil).y > table.rect(ofRow: row).midY
            table.setDropRow(row < 0 ? table.numberOfRows : isBelow ? row + 1 : row, dropOperation: .above)
        }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let source = (info.draggingSource as? ListTable)?.list, takesRows(of: source) else { return false }
        drop(from: source, into: ListPlace(row, in: rowModel, aboveRow: true))
        return true
    }
}
