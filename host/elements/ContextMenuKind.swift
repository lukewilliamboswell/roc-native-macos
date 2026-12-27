import AppKit

@MainActor
final class ContextMenuKind: ElementHandler, ElementKind {
    static let names = ["ui-context-menu"]

    private struct Attached {
        weak var view: NSView?
        let menu: LocalMenu
        /// VoiceOver finds the menu only on an element of its own.
        let madeGroup: Bool
        let role: NSAccessibility.Role?
    }
    private var attached: [ObjectIdentifier: Attached] = [:]

    var refreshesWithoutViewOnRealize: Bool { true }

    func refreshOwner(_ n: Node) -> RefreshOwner { .selfAndAncestor }

    func shownNode(_ n: Node) -> Node? {
        guard let host else { return nil }
        return n.children.first { $0.layoutName != nil }.flatMap(host.shownNode)
    }

    static func declaration(_ n: Node) -> Node? { n.children.first { $0.name == "ui-menu" } }

    func refresh(_ n: Node) {
        guard let host else { return }
        attach(n, in: host)
        if let list = n.parent?.view as? RowContainer {
            list.refreshCell(n)
            host.markListSelection(above: n)
        }
    }

    func unmount(_ n: Node, in window: WindowHost) { release(n) }

    /// AppKit opens the menu of the innermost view that has one, for a click, a
    /// key and VoiceOver alike.
    private func attach(_ n: Node, in host: Host) {
        guard let shown = shownNode(n) else { return release(n) }
        if let table = host.rowList(of: shown)?.0.table ?? host.rowOutline(of: shown)?.0.table {
            release(n)
            return host.offerRowMenus(on: table)
        }
        var inner = shown.parent
        while let node = inner, node !== n, node.name != "ui-context-menu" { inner = node.parent }
        guard let view = shown.view, inner === n else { return release(n) }
        if attached[ObjectIdentifier(n)]?.view === view { return }
        release(n)
        let menu = LocalMenu()
        menu.delegate = host.menuMirror
        menu.declaration = { [weak n] in n.flatMap(Self.declaration) }
        if let popup = view as? Popup { popup.contextMenu = menu } else { view.menu = menu }
        let role = view.accessibilityRole()
        let makesGroup = !(view is NSControl) && !view.isAccessibilityElement()
        if makesGroup {
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            menu.contents = { [weak shown] in
                var texts: [String] = []
                shown?.walk { if ["ui-text", "ui-status-text", "ui-editable-text"].contains($0.name) { texts.append($0.textContent) } }
                return texts.isEmpty ? nil : texts.joined(separator: ", ")
            }
        }
        attached[ObjectIdentifier(n)] = Attached(view: view, menu: menu, madeGroup: makesGroup, role: role)
    }

    private func release(_ n: Node) {
        guard let old = attached.removeValue(forKey: ObjectIdentifier(n)), let view = old.view else { return }
        if let popup = view as? Popup {
            if popup.contextMenu === old.menu { popup.contextMenu = nil }
        } else if view.menu === old.menu {
            view.menu = nil
        }
        if old.madeGroup {
            view.setAccessibilityElement(false)
            view.setAccessibilityRole(old.role)
        }
    }
}
