import AppKit

@MainActor
final class FormGridKind: ElementHandler, ElementKind {
    static let names = ["ui-form-grid"]

    func stackPlacement(_ n: Node) -> StackPlacement { .constraints }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        let grid = GridBox(frame: .zero)
        host.markChildren(n)
        return grid
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        switch name {
        case "columns", "baseline", "row-spacing", "column-spacing":
            host.markChildren(n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        guard let grid = n.view as? GridBox, host.byView[ObjectIdentifier(grid)] === n else { return }
        host.arrangeGrid(grid, n)
    }
}
