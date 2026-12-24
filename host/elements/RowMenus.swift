import AppKit
import HostCore

// The context menus of the rows of a table or an outline. AppKit marks the clicked
// row while its menu is open, if the menu is that of the table. So the table has one
// menu, and it is filled for the row that was asked about.

extension Host {
    /// The innermost menu that is around a row itself.
    func menuDeclaration(ofRow row: Node) -> Node? {
        materialize(row)
        var cursor = shownNode(row)
        while let node = cursor {
            if node.name == "ui-context-menu" { return ContextMenuKind.declaration(node) }
            cursor = node === row ? nil : node.parent
        }
        return nil
    }

    /// A row has a menu, so the table has one for all of them. VoiceOver then offers it.
    func offerRowMenus(on table: NSTableView) {
        guard table.menu == nil else { return }
        let menu = LocalMenu()
        menu.delegate = menuMirror
        menu.declaration = { [weak menu] in menu?.asked }
        table.menu = menu
    }
}

extension RowTable {
    /// What the menu is for, unless it is open already.
    func asksForMenu(_ asked: Node) {
        guard let menu = menu as? LocalMenu, (menu.delegate as? Menus.Mirror)?.openLocal !== menu else { return }
        menu.asked = asked
    }

    func showMenu(for event: NSEvent) {
        if let menu = menu(for: event) { (menu.delegate as? Menus.Mirror)?.popUp(menu, with: event, for: self) }
    }

    /// A secondary click on the visible part of a row.
    func menuClick(onRow index: Int) -> NSEvent? {
        guard let window else { return nil }
        let whole = rect(ofRow: index), seen = whole.intersection(visibleRect), place = seen.isEmpty ? whole : seen
        return NSEvent.mouseEvent(with: .rightMouseDown, location: convert(NSPoint(x: place.midX, y: place.midY), to: nil),
                                  modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                  eventNumber: 0, clickCount: 1, pressure: 1)
    }
}

extension NSView {
    /// The table of the row that this is in, unless something in the row has a menu.
    /// AppKit's own elements for a row offer VoiceOver no menu, so the text does.
    var tableForMenu: (any RowTable)? {
        var cursor = superview
        while let view = cursor {
            if let table = view as? any RowTable { return table }
            if view.menu != nil { return nil }
            cursor = view.superview
        }
        return nil
    }

    func menuOfRow() -> NSMenu? {
        guard let table = tableForMenu, case let index = table.row(for: self), table.menuDeclaration(ofRow: index) != nil else { return nil }
        return table.menu
    }

    /// The menu of the row that this is in. VoiceOver's event lies on the edge of the
    /// text, where the next row can begin.
    func openedMenuOfRow() -> NSMenu? {
        guard let table = tableForMenu, let event = table.menuClick(onRow: table.row(for: self)) else { return nil }
        return table.menu(for: event)
    }
}
