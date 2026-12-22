import AppKit
import HostCore

/// The toolbar declaration and its AppKit projection belong to one window.
@MainActor
final class ToolbarDelegate: NSObject, NSToolbarDelegate, NSMenuItemValidation {
    static let elementNames: Set<String> = [
        "ui-toolbar", "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space"
    ]

    static func validatePlacement(_ node: Node) {
        if case .comment = node.kind { return }
        if case .text = node.kind, node.text.isEmpty { return }
        guard let parent = node.parent else { return }
        let name = node.name ?? "text"
        let context = parent.name ?? "text"
        let valid: Bool
        switch name {
        case "ui-toolbar": valid = !elementNames.contains(context)
        case "ui-toolbar-item", "ui-toolbar-menu", "ui-toolbar-space", "ui-toolbar-flexible-space":
            valid = context == "ui-toolbar"
        default:
            valid = !elementNames.contains(context) || (context == "ui-toolbar-menu" && name == "ui-menu")
        }
        if !valid { fatal("\(name) cannot be mounted inside \(context)") }
    }

    private struct Entry {
        let node: Node
        var item: NSToolbarItem?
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

    var itemCount: Int { identifiers.count }

    init(owner: WindowHost) { self.owner = owner }

    static func isCommand(_ node: Node) -> Bool {
        node.name == "ui-toolbar-item" || node.name == "ui-toolbar-menu"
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
        var projected: [NSToolbarItem.Identifier: Entry] = [:]
        let nextIdentifiers = children.map { child in
            let id = Self.identifier(child)
            if Self.isCommand(child) {
                guard projected[id] == nil else {
                    fatal("ui-toolbar: duplicate key \(Host.quote(Self.key(child)))")
                }
                if child.name == "ui-toolbar-menu" { _ = Self.menuNode(child) }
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
        // Keep the common prefix and suffix in place, including repeated gaps.
        var prefix = 0
        let common = min(children.count, rendered.count)
        while prefix < common, children[prefix] === rendered[prefix],
              nextIdentifiers[prefix] == identifiers[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < common - prefix {
            let old = rendered.count - suffix - 1
            let new = children.count - suffix - 1
            guard rendered[old] === children[new], identifiers[old] == nextIdentifiers[new] else { break }
            suffix += 1
        }
        let oldEnd = rendered.count - suffix
        for (index, child) in children.enumerated() where index < prefix || index >= children.count - suffix {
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
            for index in (prefix..<oldEnd).reversed() { toolbar.removeItem(at: index) }
            for index in prefix..<(children.count - suffix) {
                toolbar.insertItem(withItemIdentifier: nextIdentifiers[index], at: index)
            }
        }
        if geometryChanged || prefix != oldEnd || prefix != children.count - suffix {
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
        Array(entries.keys) + [.space, .flexibleSpace]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { identifiers }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard let node = entries[id]?.node, let menus = owner?.host?.menuMirror else { return nil }
        let item = makeItem(node, id: id)
        configure(item, from: node, menus: menus)
        if willBeInsertedIntoToolbar { entries[id]?.item = item }
        return item
    }

    func item(_ node: Node) -> NSToolbarItem? {
        guard let key = node.attrs["key"], let entry = entries[Self.identifier(forKey: key)],
              entry.node === node else { return nil }
        return entry.item
    }

    var isShown: Bool { owner?.window.toolbar?.isVisible == true }

    func isAvailable(_ node: Node) -> Bool {
        guard let owner, let toolbar = self.node, node.parent === toolbar,
              declarations.contains(where: { $0 === toolbar }), isShown,
              !owner.hasAttachedSheet, !owner.alertFocusHeld, !owner.closedForPopovers,
              node.attrs["enabled"] != "false", item(node)?.isEnabled == true else { return false }
        return true
    }

    func press(_ node: Node) -> Bool {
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
        let title = node.attrs["title"] ?? ""
        item.label = title
        item.paletteLabel = title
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

    private static func identifier(_ node: Node) -> NSToolbarItem.Identifier {
        switch node.name {
        case "ui-toolbar-space": .space
        case "ui-toolbar-flexible-space": .flexibleSpace
        default: identifier(forKey: key(node))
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
