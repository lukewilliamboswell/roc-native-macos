import AppKit
import HostCore

@MainActor
final class StackKind: ElementHandler, ElementKind {
    static let names = ["ui-hstack", "ui-vstack", "ui-form", "ui-row", "ui-outline-row", "ui-tile"]

    func refreshOwner(_ n: Node) -> RefreshOwner {
        switch n.name {
        case "ui-row" where host?.columnList(of: n) != nil: return .selfOnly
        case "ui-outline-row" where n.parent?.view is OutlineBox: return .selfOnly
        default: return .ancestor
        }
    }

    func windowLayout(_ n: Node, in window: WindowHost) -> WindowLayout {
        .stack(of: n)
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        guard let name = n.name else { return nil }
        if name == "ui-row", host.columnList(of: n) != nil { return nil }
        if name == "ui-outline-row", n.parent?.view is OutlineBox,
           (n.parent?.attrs["columns"] ?? "one") != "one" { return nil }
        let stack = Stack()
        let horizontal = name == "ui-hstack" || name == "ui-row" || name == "ui-outline-row"
        stack.orientation = horizontal ? .horizontal : .vertical
        stack.alignment = horizontal ? .centerY : .leading
        stack.spacing = 8
        return stack
    }

    /// A held template can start with a tooltip or another viewless wrapper.
    /// Its holes describe the row inside. Keep the list state current without
    /// materializing the template or walking a path on every write.
    static func affectsDeferredRowState(_ root: Node, _ attribute: String) -> Bool {
        root.name == "ui-outline-row" ? OutlineBox.rowStateAttributes.contains(attribute)
            : ListBox.rowStateAttributes.contains(attribute)
    }

    private static func affectsRowState(_ n: Node, _ attribute: String) -> Bool {
        switch n.name {
        case "ui-outline-row": OutlineBox.rowStateAttributes.contains(attribute)
        case "ui-tile": attribute == "selected"
        case "ui-row": ListBox.rowStateAttributes.contains(attribute)
        default: false
        }
    }

    func write(_ n: Node, _ name: String, _ value: String?, record: Bool) -> Bool {
        guard let host else { return false }
        guard Self.affectsRowState(n, name) else { return false }
        if n.name != "ui-outline-row" {
            if name == "selected" { _ = RowModel.wantsSelection(value) }
            else { _ = ListBox.isSectionWord(value) }
        }
        host.markListSelection(above: n, layout: name != "selected")
        return true
    }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host else { return false }
        guard let stack = n.view as? NSStackView else { return false }
        switch name {
        case "spacing", "padding", "align", "distribution":
            host.configure(stack, n)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let (list, row) = host.columnList(of: n) {
            list.refreshCell(row)
        } else if n.name == "ui-outline-row", let box = n.parent?.view as? OutlineBox, box.hasColumns {
            box.refreshCell(n)
        } else if let stack = n.view as? NSStackView {
            host.arrange(stack, n)
        }
    }
}

extension Host {
    /// A stack's `spacing`, `padding`, `align` and `distribution` attributes.
    func configure(_ stack: NSStackView, _ n: Node) {
        stack.spacing = Host.points(n.attrs["spacing"] ?? "8", "spacing")
        stack.edgeInsets = Host.insets(n.attrs["padding"] ?? "0 0 0 0")
        let align = n.attrs["align"]
        if stack.orientation == .vertical {
            switch align ?? "leading" {
            case "leading", "fill": stack.alignment = .leading
            case "center": stack.alignment = .centerX
            case "trailing": stack.alignment = .trailing
            case let other: fatal("vertical stack align \(other) is not leading, center, trailing or fill")
            }
        } else {
            switch align ?? "center" {
            case "top", "fill": stack.alignment = .top
            case "center": stack.alignment = .centerY
            case "bottom": stack.alignment = .bottom
            case "first-baseline": stack.alignment = .firstBaseline
            case let other: fatal("horizontal stack align \(other) is not top, center, bottom, first-baseline or fill")
            }
        }
        // `gravity` may become `.fill` in `layoutPass` (a stack holding a scroll area).
        switch n.attrs["distribution"] ?? "gravity" {
        case "gravity": break
        case "fill": stack.distribution = .fill
        case "fill-equally": stack.distribution = .fillEqually
        case "fill-proportionally": stack.distribution = .fillProportionally
        case "equal-spacing": stack.distribution = .equalSpacing
        case "equal-centering": stack.distribution = .equalCentering
        case let other: fatal("distribution \(other) is not in the grammar")
        }
        markChildren(n)
    }

    /// Mark a list when a held row or a viewless wrapper's row state changes.
    /// A highlight moves nothing, but a header or a deeper row can.
    func markListSelection(above row: Node, layout: Bool = true) {
        var cursor = row.parent
        while let parent = cursor {
            if parent.view is RowContainer {
                if layout { markChildren(parent) } else { markState(parent) }
                return
            }
            switch parent.name {
            case "ui-hover", "ui-tooltip", "ui-popover", "ui-popover-anchor":
                cursor = parent.parent
            default: return
            }
        }
    }

    func submit(from n: Node) {
        var cursor: Node? = n
        while let c = cursor, c.name != "ui-form" {
            if c.name == "ui-sheet" { return }
            cursor = c.parent
        }
        if let form = cursor { dispatch("submit", at: form) }
    }
}
