import AppKit
@testable import HostCore

extension LayoutItem {
    var stack: LayoutStack? {
        if case let .stack(rule) = content { return rule }
        return nil
    }

    var grid: LayoutGrid? {
        if case let .container(rule) = content { return rule as? LayoutGrid }
        return nil
    }

    /// The insets around the one child of a box, a group box or a drop zone.
    var padding: LayoutInsets? {
        guard case let .container(rule) = content else { return nil }
        return (rule as? LayoutFrameContainer)?.insets ?? (rule as? LayoutTitledContainer)?.padding
    }

    /// The view in a grid's cell.
    func cell(_ column: Int, _ row: Int) -> NSView? {
        guard let grid, let index = grid.cells.firstIndex(where: { $0.row == row && $0.column == column }) else { return nil }
        return children[index].view as? NSView
    }
}
