import AppKit
import HostCore

/// The toolbar declaration and its AppKit projection belong to one window.
@MainActor
final class ToolbarDelegate: NSObject, NSToolbarDelegate, NSMenuItemValidation {
    static let elementNames: Set<String> = [
        "ui-toolbar", "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space", searchName,
        "ui-toolbar-toggle-sidebar", "ui-toolbar-sidebar-separator", "ui-toolbar-toggle-inspector", "ui-toolbar-inspector-separator"
    ]
    /// AppKit makes these items itself, and finds the panes of the window.
    static let paneItems: [String: NSToolbarItem.Identifier] = [
        "ui-toolbar-toggle-sidebar": .toggleSidebar, "ui-toolbar-sidebar-separator": .sidebarTrackingSeparator,
        "ui-toolbar-toggle-inspector": .toggleInspector, "ui-toolbar-inspector-separator": .inspectorTrackingSeparator,
    ]
    /// The side that a button shows and hides.
    static let paneButtons = ["ui-toolbar-toggle-sidebar": "sidebar", "ui-toolbar-toggle-inspector": "inspector"]
    static let searchName = "ui-toolbar-search"
    /// A toolbar has one search field at most. The keys of the others begin differently.
    static let searchIdentifier = NSToolbarItem.Identifier("Roc.toolbar.search")

    static func validatePlacement(_ node: Node) {
        if case .comment = node.kind { return }
        if case .text = node.kind, node.text.isEmpty { return }
        guard let parent = node.parent else { return }
        let name = node.name ?? "text"
        let context = parent.name ?? "text"
        let valid: Bool
        switch name {
        case "ui-toolbar": valid = !elementNames.contains(context)
        case "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space", searchName:
            valid = context == "ui-toolbar"
        default:
            valid = paneItems[name] != nil ? context == "ui-toolbar" : !elementNames.contains(context) || (context == "ui-toolbar-menu" && name == "ui-menu")
        }
        if !valid { fatal("\(name) cannot be mounted inside \(context)") }
    }

    private struct Entry {
        let node: Node
        var item: NSToolbarItem?
    }

    /// Children `old` of the toolbar give way to `new` of the next one.
    private struct Splice {
        let old: Range<Int>
        let new: Range<Int>
    }

    @MainActor
    private final class OverflowSource {
        weak var item: NSToolbarItem?
        init(_ item: NSToolbarItem) { self.item = item }
    }

    private static var nextToolbarID: UInt64 = 0
    private static let hexDigits = Array("0123456789abcdef".utf8)

    private weak var owner: WindowHost?
    private var declarations: [Node] = []
    private(set) var node: Node?
    private var dirty = false
    private var rendered: [Node] = []
    private var entries: [NSToolbarItem.Identifier: Entry] = [:]
    private var identifiers: [NSToolbarItem.Identifier] = []
    private weak var renderedPanes: WindowPanes?

    var itemCount: Int { identifiers.count }

    init(owner: WindowHost) { self.owner = owner }

    static func isCommand(_ node: Node) -> Bool {
        node.name == "ui-toolbar-item" || node.name == "ui-toolbar-menu" || node.name.map { paneButtons[$0] != nil } == true
    }

    func mount(_ node: Node) {
        if node.name == "ui-toolbar" { declarations.append(node) }
        mark(node)
    }

    func mark(_ node: Node?) {
        guard let name = node?.name, Self.elementNames.contains(name) else { return }
        dirty = true
    }

    func forget(_ node: Node) {
        if node.name == "ui-toolbar" { declarations.removeAll { $0 === node } }
        mark(node)
    }

    /// The window has other panes, or none.
    func panesChanged() { dirty = true }

    func reconcile() {
        guard dirty, let owner, let host = owner.host else { return }
        dirty = false
        guard declarations.count <= 1 else { fatal("a window cannot mount more than one ui-toolbar") }
        guard let next = declarations.first else {
            detachNative()
            return
        }
        let window = owner.window
        let style = Self.style(next.attrs["style"] ?? "automatic")
        let display = Self.display(next.attrs["display"] ?? "standard")
        let children = next.children.filter { $0.name != nil }
        let searches = children.filter { $0.name == Self.searchName }
        guard searches.count <= 1 else { fatal("ui-toolbar cannot have more than one ui-toolbar-search") }
        var paneNames: Set<String> = []
        var projected: [NSToolbarItem.Identifier: Entry] = [:]
        let nextIdentifiers = children.map { child in
            let id = Self.identifier(child)
            if let name = child.name, Self.paneItems[name] != nil {
                guard paneNames.insert(name).inserted else { fatal("ui-toolbar cannot have more than one \(name)") }
            } else if Self.isCommand(child) {
                guard projected[id] == nil else {
                    fatal("ui-toolbar: duplicate key \(Host.quote(Self.key(child)))")
                }
                if child.name == "ui-toolbar-menu" { _ = Self.menuNode(child) }
                projected[id] = Entry(node: child)
            } else if child.name == Self.searchName {
                projected[id] = Entry(node: child)
            }
            return id
        }
        let replaced = node !== next || window.toolbar == nil
        let previousSize = owner.usableContentSize
        if replaced { detachNative() }
        let toolbar: NSToolbar
        if let existing = window.toolbar, !replaced {
            toolbar = existing
        } else {
            // AppKit synchronizes live toolbars that share an identifier.
            Self.nextToolbarID += 1
            toolbar = NSToolbar(identifier: NSToolbar.Identifier("Roc.window.toolbar.\(Self.nextToolbarID)"))
        }
        let geometryChanged = replaced || window.toolbarStyle != style || toolbar.displayMode != display
        if window.toolbarStyle != style { window.toolbarStyle = style }
        if toolbar.displayMode != display { toolbar.displayMode = display }
        if replaced {
            toolbar.allowsUserCustomization = false
            toolbar.autosavesConfiguration = false
        }

        // Replacing a node with the same key still replaces its native action.
        // Keep the unchanged ends in place, including repeated gaps. The search
        // item stays too while others move around it, because AppKit ends the
        // edit in a field that leaves the toolbar.
        func splice(_ old: Range<Int>, _ new: Range<Int>) -> Splice {
            func same(_ a: Int, _ b: Int) -> Bool {
                rendered[a] === children[b] && identifiers[a] == nextIdentifiers[b] && !(panesChanged && Self.followsPanes(identifiers[a]))
            }
            var (old, new) = (old, new)
            while let a = old.first, let b = new.first, same(a, b) { (old, new) = (old.dropFirst(), new.dropFirst()) }
            while let a = old.last, let b = new.last, same(a, b) { (old, new) = (old.dropLast(), new.dropLast()) }
            return Splice(old: old, new: new)
        }
        // AppKit ties a separator to the panes that are there when it comes.
        let panesChanged = renderedPanes !== owner.panes
        renderedPanes = owner.panes
        let splices: [Splice]
        if let search = searches.first, let from = rendered.firstIndex(where: { $0 === search }),
           let to = children.firstIndex(where: { $0 === search }) {
            splices = [splice(0..<from, 0..<to), splice(from + 1..<rendered.count, to + 1..<children.count)]
        } else {
            splices = [splice(0..<rendered.count, 0..<children.count)]
        }
        for (index, child) in children.enumerated() where !splices.contains(where: { $0.new.contains(index) }) {
            let id = nextIdentifiers[index]
            if let item = entries[id]?.item {
                configure(item, from: child, menus: host.menuMirror)
                projected[id]?.item = item
            }
        }
        node = next
        entries = projected
        rendered = children
        identifiers = nextIdentifiers
        if replaced {
            // AppKit inserts the delegate's defaults when the toolbar is attached.
            toolbar.delegate = self
            window.toolbar = toolbar
            toolbar.isVisible = true
        } else {
            // An item can cross the search field, and AppKit takes an identifier
            // once, so all that leave go before any comes.
            for index in splices.reversed().flatMap({ $0.old.reversed() }) { toolbar.removeItem(at: index) }
            for index in splices.flatMap({ $0.new }) { toolbar.insertItem(withItemIdentifier: nextIdentifiers[index], at: index) }
        }
        if geometryChanged || splices.contains(where: { !$0.old.isEmpty || !$0.new.isEmpty }) {
            owner.toolbarGeometryChanged(previousSize: previousSize)
        }
    }

    func detach() {
        declarations.removeAll()
        dirty = false
        detachNative()
    }

    private func detachNative() {
        guard node != nil, let owner else { return }
        let previousSize = owner.usableContentSize
        node = nil
        rendered.removeAll()
        identifiers.removeAll()
        entries.removeAll()
        owner.window.toolbar?.delegate = nil
        owner.window.toolbar = nil
        owner.window.toolbarStyle = .automatic
        owner.toolbarGeometryChanged(previousSize: previousSize)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Array(entries.keys) + [.space, .flexibleSpace] + Array(Self.paneItems.values)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard let node = entries[id]?.node, let menus = owner?.host?.menuMirror else { return nil }
        let item = makeItem(node, id: id)
        // The node's one field goes only into the item that the window shows.
        if willBeInsertedIntoToolbar, let search = item as? NSSearchToolbarItem, let field = node.view as? NSSearchField {
            search.searchField = field
        }
        configure(item, from: node, menus: menus)
        if willBeInsertedIntoToolbar { entries[id]?.item = item }
        return item
    }

    func item(_ node: Node) -> NSToolbarItem? {
        if let id = node.name.flatMap({ Self.paneItems[$0] }) {
            guard rendered.contains(where: { $0 === node }) else { return nil }
            return owner?.window.toolbar?.items.first { $0.itemIdentifier == id }
        }
        let id = node.name == Self.searchName ? Self.searchIdentifier : node.attrs["key"].map(Self.identifier(forKey:))
        guard let id, let entry = entries[id], entry.node === node else { return nil }
        return entry.item
    }

    var isShown: Bool { owner?.window.toolbar?.isVisible == true }

    func isAvailable(_ node: Node) -> Bool { isShown && isAvailableWhenShown(node) }

    private func isAvailableWhenShown(_ node: Node) -> Bool {
        guard let owner, let toolbar = self.node, node.parent === toolbar,
              declarations.contains(where: { $0 === toolbar }),
              !owner.hasAttachedSheet, !owner.alertFocusHeld, !owner.closedForPopovers,
              node.attrs["enabled"] != "false", let item = item(node) else { return false }
        if let role = node.name.flatMap({ Self.paneButtons[$0] }) { return owner.panes?.has(role) == true }
        guard item.isEnabled else { return false }
        return true
    }

    // MARK: Find

    var hasSearch: Bool { entries[Self.searchIdentifier] != nil }

    /// Not from a popover that has the keyboard: the keys behind Find would stay in it.
    var canFind: Bool {
        guard let search = entries[Self.searchIdentifier]?.node, isAvailableWhenShown(search) else { return false }
        return owner?.popovers.contains { $0.nativeWindow?.isKeyWindow == true } == false
    }

    private var searchField: NSSearchField? { (entries[Self.searchIdentifier]?.item as? NSSearchToolbarItem)?.searchField }

    /// AppKit chooses the window that shows a toolbar, so nothing here takes for
    /// granted that it is the one of the page.
    func shows(_ view: NSView) -> Bool { view.window != nil && view === searchField }

    /// The window that shows the search field, if it is not the one of the page.
    private var fieldWindow: NSWindow? {
        guard let window = searchField?.window, window !== owner?.window else { return nil }
        return window
    }

    func isShown(in window: NSWindow) -> Bool { fieldWindow === window }

    /// The search field, if it has the keyboard in a window of its own.
    var focusElsewhere: NSView? {
        guard let window = fieldWindow, let owner, NSApp?.keyWindow !== owner.window,
              owner.window.focusResponder == nil, let field = searchField, window.focusResponder === field else { return nil }
        return field
    }

    /// Give the search field the keyboard before this returns, because the next
    /// key is for it. A toolbar that is hidden shows. If AppKit refuses, the
    /// keyboard stays where it was.
    @discardableResult func find() -> Bool {
        guard canFind, let owner else { return false }
        if !isShown { owner.window.toggleToolbarShown(nil) }
        // AppKit can leave a new item outside the title bar until its next layout.
        owner.window.layoutIfNeeded()
        guard let field = searchField, let window = field.window, window === owner.window || window.canBecomeKey else { return false }
        let before = KeptFocus(in: owner.window), key = NSApp?.keyWindow, wasHidden = field.isHidden
        // A panel such as Colors can have the keyboard.
        if let key, key !== window { window.makeKey() }
        // A narrow window hides the field behind a button. The field opens when it
        // has the keyboard, and loses it at the next layout if it is hidden then.
        // `beginSearchInteraction` gives it the keyboard only after it has opened.
        field.isHidden = false
        if let editor = field.currentEditor() as? NSTextView {
            // What the person types next replaces the text, as when the field gets the keyboard.
            if !editor.hasMarkedText() { editor.selectAll(nil) }
        } else {
            _ = window.makeFirstResponder(field)
        }
        guard field.currentEditor() != nil else {
            field.isHidden = wasHidden
            if let key, key !== window { key.makeKey() }
            before.show()
            return false
        }
        if window !== owner.window { _ = owner.window.makeFirstResponder(nil) }
        owner.keyFocus.cancelRecovery()
        return true
    }

    /// The toolbar is about to hide, and nobody can see what they would type.
    func endFind() {
        guard let field = searchField, field.currentEditor() != nil else { return }
        let window = field.window
        _ = window?.makeFirstResponder(nil)
        returnKeyboard(from: window)
    }

    /// The page's window gets the keys again when the field has had them in another.
    func returnKeyboard(from window: NSWindow?) {
        guard let window, let owner, window !== owner.window, window === NSApp?.keyWindow else { return }
        owner.window.makeKey()
    }

    func press(_ node: Node) -> Bool {
        if node.name.map({ Self.paneButtons[$0] != nil }) == true {
            guard isAvailable(node), let item = item(node), let action = item.action else { return false }
            return NSApp.sendAction(action, to: item.target ?? owner?.panes, from: item)
        }
        guard node.name == "ui-toolbar-item", isAvailable(node), let host = owner?.host,
              host.canTurn(), let id = host.route(node), let listener = node.listeners["select"] else { return false }
        host.send(id, listener.handler, [], sheetID: owner?.sheetID)
        return true
    }

    private func sourceNode(_ sender: Any) -> Node? {
        let overflow = (sender as? NSMenuItem)?.representedObject as? OverflowSource
        guard let item = (sender as? NSToolbarItem) ?? overflow?.item, let entry = entries[item.itemIdentifier],
              entry.item === item else { return nil }
        return entry.node
    }

    @objc private func pressed(_ sender: Any) {
        if let node = sourceNode(sender) { _ = press(node) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        sourceNode(item).map(isAvailable) ?? false
    }

    func choose(_ node: Node, title: String) -> String? {
        guard let item = item(node) as? NSMenuToolbarItem, let host = owner?.host else {
            return "the toolbar item is not a menu"
        }
        guard isAvailable(node) else { return "the toolbar menu is unavailable" }
        let found = item.menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && $0.title == title }
        guard found.count == 1, let choice = found.first else {
            return "found \(found.count) entries named \(Host.quote(title)) in the toolbar menu"
        }
        guard host.menuMirror.choose(choice) else { return "toolbar menu item \(Host.quote(title)) is unavailable" }
        return nil
    }

    private func makeItem(_ node: Node, id: NSToolbarItem.Identifier) -> NSToolbarItem {
        if node.name == "ui-toolbar-menu" { return NSMenuToolbarItem(itemIdentifier: id) }
        if node.name == Self.searchName { return NSSearchToolbarItem(itemIdentifier: id) }
        let item = NSToolbarItem(itemIdentifier: id)
        item.target = self
        item.action = #selector(pressed(_:))
        let overflow = NSMenuItem(title: "", action: #selector(pressed(_:)), keyEquivalent: "")
        overflow.target = self
        overflow.representedObject = OverflowSource(item)
        item.menuFormRepresentation = overflow
        return item
    }

    private func configure(_ item: NSToolbarItem, from node: Node, menus: Menus.Mirror) {
        let title = node.attrs[node.name == Self.searchName ? "label" : "title"] ?? ""
        item.label = title
        item.paletteLabel = title
        if item is NSSearchToolbarItem {
            item.autovalidates = false
            return
        }
        item.toolTip = title
        item.autovalidates = false
        let enabled = node.attrs["enabled"] != "false"
        item.isEnabled = enabled
        item.menuFormRepresentation?.title = title
        item.menuFormRepresentation?.isEnabled = enabled
        let icon = node.attrs["icon"] ?? "none"
        if icon == "none" {
            item.image = nil
        } else if icon.hasPrefix("symbol:") {
            item.image = NSImage(systemSymbolName: String(icon.dropFirst(7)), accessibilityDescription: nil)
        } else {
            fatal("\(node.name ?? "ui-toolbar-item"): unknown icon \(icon)")
        }
        if let item = item as? NSMenuToolbarItem {
            guard let menu = menus.item(Self.menuNode(node))?.submenu else {
                fatal("ui-toolbar-menu has no mounted menu")
            }
            if item.menu !== menu { item.menu = menu }
        }
    }

    private static func menuNode(_ node: Node) -> Node {
        let children = node.children.filter { $0.name != nil }
        guard children.count == 1, let menu = children.first, menu.name == "ui-menu" else {
            fatal("ui-toolbar-menu requires exactly one ui-menu child")
        }
        return menu
    }

    private static func key(_ node: Node) -> String {
        guard let key = node.attrs["key"], !key.isEmpty else { fatal("\(node.name ?? "ui-toolbar-item") requires a non-empty key") }
        return key
    }

    static func identifier(forKey key: String) -> NSToolbarItem.Identifier {
        // String equality folds canonically equivalent spellings. Hex keeps
        // the engine's distinct UTF-8 keys distinct in Swift and in AppKit.
        var bytes = Array("Roc.toolbar.item.".utf8)
        bytes.reserveCapacity(bytes.count + key.utf8.count * 2)
        for byte in key.utf8 {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 15)])
        }
        return NSToolbarItem.Identifier(String(decoding: bytes, as: UTF8.self))
    }

    private static func followsPanes(_ id: NSToolbarItem.Identifier) -> Bool {
        id == .sidebarTrackingSeparator || id == .inspectorTrackingSeparator
    }

    private static func identifier(_ node: Node) -> NSToolbarItem.Identifier {
        switch node.name {
        case "ui-toolbar-space": .space
        case "ui-toolbar-flexible-space": .flexibleSpace
        case searchName: searchIdentifier
        default: node.name.flatMap { paneItems[$0] } ?? identifier(forKey: key(node))
        }
    }

    private static func style(_ style: String) -> NSWindow.ToolbarStyle {
        switch style {
        case "automatic": .automatic
        case "unified": .unified
        case "unified-compact": .unifiedCompact
        case "expanded": .expanded
        default: fatal("ui-toolbar: unknown style \(Host.quote(style))")
        }
    }

    private static func display(_ display: String) -> NSToolbar.DisplayMode {
        switch display {
        case "standard": .default
        case "icon-only": .iconOnly
        case "icon-and-label": .iconAndLabel
        case "label-only": .labelOnly
        default: fatal("ui-toolbar: unknown display \(Host.quote(display))")
        }
    }
}
