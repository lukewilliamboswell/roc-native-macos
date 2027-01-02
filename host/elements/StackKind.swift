import AppKit
import HostCore

@MainActor
final class StackKind: ElementHandler, ElementKind {
    static let names = ["ui-hstack", "ui-vstack", "ui-form", "ui-row", "ui-outline-row", "ui-tile"]

    func refreshOwner(_ n: Node) -> RefreshOwner {
        switch n.name {
        case "ui-row" where host?.columnList(of: n) != nil: return .selfOnly
        case "ui-outline-row" where host?.rowOutline(of: n) != nil: return .selfOnly
        default: return .ancestor
        }
    }

    func layout(_ n: Node, _ item: LayoutItem) {
        guard let host, let stack = n.view as? Stack else { return }
        item.content = .stack(host.stackRule(n, vertical: stack.orientation == .vertical))
    }

    func make(_ n: Node) -> NSView? {
        guard let host else { return nil }
        guard let name = n.name else { return nil }
        if name == "ui-row", host.columnList(of: n) != nil { return nil }
        if let (_, root) = host.rowOutline(of: n), (root.parent?.attrs["columns"] ?? "one") != "one" { return nil }
        let stack = Stack(["ui-hstack", "ui-row", "ui-outline-row"].contains(name) ? .horizontal : .vertical)
        if Self.isStack(n) { stack.isHidden = Self.hidden(n.attrs["visibility"]) }
        return stack
    }

    static func isStack(_ n: Node) -> Bool {
        n.name == "ui-vstack" || n.name == "ui-hstack"
    }

    static func hides(_ n: Node) -> Bool {
        isStack(n) && n.attrs["visibility"] == "hidden"
    }

    private static func hidden(_ value: String?) -> Bool {
        switch value ?? "visible" {
        case "visible": false
        case "hidden": true
        case let other: fatal("stack visibility \(other) is not visible or hidden")
        }
    }

    /// A held template can start with a tooltip or another viewless wrapper.
    /// Its holes describe the row inside. Keep the list state current without
    /// materializing the template or walking a path on every write.
    static func affectsDeferredRowState(_ root: Node, _ attribute: String) -> Bool {
        OutlineBox.rowStateAttributes.contains(attribute) || ListBox.rowStateAttributes.contains(attribute)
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
        // The list reads it when a gesture needs it.
        if n.name == "ui-row", name == "row-number" { return true }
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
        guard let stack = n.view as? Stack else { return false }
        switch name {
        case "spacing", "padding", "align", "distribution", "placement":
            guard name != "placement" || Self.isStack(n) else { return false }
            host.configure(stack, n)
        case "visibility" where Self.isStack(n):
            guard let item = n.item else { return false }
            let hidden = Self.hidden(value)
            guard hidden != item.hidden else { return true }
            if let owner = host.window(of: n) {
                if hidden {
                    host.hideFocus(in: n, view: stack, owner: owner)
                    owner.leaveHover(n)
                } else {
                    owner.loopDirty = true
                }
            }
            item.hidden = hidden
            stack.isHidden = hidden
            host.placeChanged(item)
        default: return false
        }
        return true
    }

    func refresh(_ n: Node) {
        guard let host else { return }
        if let (list, row) = host.columnList(of: n) {
            list.refreshCell(row)
        } else if let (box, row) = host.rowOutline(of: n), box.hasColumns {
            box.refreshCell(row)
        } else if let stack = n.view as? Stack {
            host.arrange(stack, n)
        }
    }
}

extension Node {
    private static func isRowWrapper(_ name: String?) -> Bool {
        switch name {
        case "ui-font", "ui-hover", "ui-tooltip", "ui-context-menu", "ui-popover-anchor": true
        default: false
        }
    }

    /// The enclosing viewless wrapper around a row, if any. A `ui-popover` wraps
    /// only its `popoverAnchor`, never its popover content.
    var rowWrapperParent: Node? {
        guard let parent else { return nil }
        if Self.isRowWrapper(parent.name) { return parent }
        return parent.name == "ui-popover" && parent.popoverAnchor === self ? parent : nil
    }

    /// The child directly inside a viewless row wrapper.
    var rowWrapperChild: Node? {
        if name == "ui-popover" { return popoverAnchor }
        return Self.isRowWrapper(name) ? children.first { $0.layoutName != nil } : nil
    }
}

extension Host {
    /// Mark a list when a held row or a viewless wrapper's row state changes.
    /// A highlight moves nothing, but a header or a deeper row can.
    func markListSelection(above row: Node, layout: Bool = true) {
        var child = row
        while let parent = child.parent {
            if parent.view is RowContainer {
                if layout { markChildren(parent) } else { markState(parent) }
                return
            }
            guard let next = child.rowWrapperParent else { return }
            child = next
        }
    }

    /// The search field of a toolbar can hear Return itself, and otherwise the form around the field does.
    func submit(from n: Node) {
        var cursor: Node? = n
        while let c = cursor, c.name != "ui-form", c.listeners["submit"] == nil {
            if c.name == "ui-sheet" { return }
            cursor = c.parent
        }
        if let heard = cursor { dispatch("submit", at: heard) }
    }
}
