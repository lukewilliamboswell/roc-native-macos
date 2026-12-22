import AppKit
import HostCore

@MainActor
enum Menus {
    private(set) static var standard: StandardBar?

    struct StandardBar {
        let bar: NSMenu
        let slots: [String: Slot]
        let items: [ObjectIdentifier: MenuBarDump.Label]
    }

    struct Slot {
        let menu: NSMenu
        let anchor: NSMenuItem?
        var afterAnchor = false
    }

    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ProcessInfo.processInfo.processName
    }

    static func buildStandardBar(delegate: AppDelegate) {
        let bar = HostMenuBar()
        let application = addMenu(to: bar, title: appName)
        add(to: application, title: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        application.addItem(.separator())
        let services = addMenu(to: application, title: "Services")
        application.addItem(.separator())
        add(to: application, title: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), key: "h")
        add(to: application, title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.option.rawValue)
        add(to: application, title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)))
        application.addItem(.separator())
        add(to: application, title: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), key: "q")

        let file = addMenu(to: bar, title: "File")
        add(to: file, title: "Close Window", action: #selector(NSWindow.performClose(_:)), key: "w")

        let edit = addMenu(to: bar, title: "Edit")
        add(to: edit, title: "Undo", action: #selector(MenuUndoActions.undo(_:)), key: "z")
        add(to: edit, title: "Redo", action: #selector(MenuUndoActions.redo(_:)), key: "z", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.shift.rawValue)
        edit.addItem(.separator())
        add(to: edit, title: "Cut", action: #selector(NSText.cut(_:)), key: "x")
        add(to: edit, title: "Copy", action: #selector(NSText.copy(_:)), key: "c")
        add(to: edit, title: "Paste", action: #selector(NSText.paste(_:)), key: "v")
        add(to: edit, title: "Delete", action: #selector(NSText.delete(_:)))
        add(to: edit, title: "Select All", action: #selector(NSText.selectAll(_:)), key: "a")

        let view = addMenu(to: bar, title: "View")
        if let reloadMode = delegate.reloadMode {
            view.addItem(withTitle: reloadMode.title, action: #selector(AppDelegate.reloadEngine(_:)), keyEquivalent: "r").target = delegate
        }
        add(to: view, title: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)), key: "t",
            modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.option.rawValue)
        add(to: view, title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.control.rawValue)

        let window = addMenu(to: bar, title: "Window")
        add(to: window, title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m")
        add(to: window, title: "Zoom", action: #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        add(to: window, title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)))

        let help = addMenu(to: bar, title: "Help")

        // Record the host-owned structure before AppKit inserts system items
        // and validates actions against whichever window has focus.
        let slots = [
            "app": Slot(menu: application, anchor: application.items.first, afterAnchor: true),
            "file": Slot(menu: file, anchor: file.items.first),
            "edit": Slot(menu: edit, anchor: edit.items.last, afterAnchor: true),
            "view": Slot(menu: view, anchor: view.items.last),
            "window": Slot(menu: window, anchor: window.items[1], afterAnchor: true),
            "help": Slot(menu: help, anchor: nil),
        ]
        var labels: [ObjectIdentifier: MenuBarDump.Label] = [:]
        func recordLabels(in menu: NSMenu) {
            for item in menu.items {
                labels[ObjectIdentifier(item)] = MenuBarDump.Label(item)
                if let submenu = item.submenu { recordLabels(in: submenu) }
            }
        }
        recordLabels(in: bar)
        standard = StandardBar(bar: bar, slots: slots, items: labels)
        NSApp.mainMenu = bar
        NSApp.servicesMenu = services
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
    }

    static let elementNames: Set<String> = ["ui-menu-bar", "ui-menu", "ui-menu-item", "ui-menu-separator"]

    /// AppKit's input character for an engine key. Shift lives in the flags.
    static func keyEquivalent(_ key: String, flags: UInt8) -> String? {
        if let letter = Keymap.asciiLetter(key) { return String(UnicodeScalar(letter)) }
        let equivalent: String
        if Keymap.namedKeys.values.contains(key) {
            equivalent = Keymap.specKey(key, flags: 0).characters
        } else {
            guard let scalar = key.unicodeScalars.first, key.unicodeScalars.count == 1,
                  scalar.properties.generalCategory != .control else { return nil }
            equivalent = key
        }
        if flags & 11 == 0, equivalent == "\u{7F}" || equivalent == "\u{F728}" { return nil }
        return equivalent
    }

    static func keyFlags(_ modifiers: NSEvent.ModifierFlags) -> UInt8 {
        var flags: UInt8 = 0
        if modifiers.contains(.control) { flags |= 1 }
        if modifiers.contains(.option) { flags |= 2 }
        if modifiers.contains(.shift) { flags |= 4 }
        if modifiers.contains(.command) { flags |= 8 }
        return flags
    }

    static func chordName(_ key: String, flags: UInt8) -> String {
        let modifiers: [(UInt8, String)] = [(1, "ctrl"), (2, "opt"), (4, "shift"), (8, "cmd")]
        let words = modifiers.compactMap { flag, name in flags & flag == 0 ? nil : name }
        let name = Keymap.asciiLetter(key).map { String(UnicodeScalar($0)) } ?? key
        return (words + [name]).joined(separator: "+")
    }

    static func shadowingItem(in menu: NSMenu, entries: [Keymap.Entry]) -> (NSMenuItem, Keymap.Entry)? {
        for item in menu.items where !item.isHidden {
            if let submenu = item.submenu {
                if let match = shadowingItem(in: submenu, entries: entries) { return match }
            } else if item.isEnabled, item.action != nil, !item.keyEquivalent.isEmpty {
                let flags = keyFlags(item.keyEquivalentModifierMask)
                if let entry = entries.first(where: {
                    let key = Keymap.specKey($0.key, flags: flags).ignoringModifiers
                    return Keymap.modsMatch($0, flags) && Keymap.keyMatches(item.keyEquivalent, key)
                }) {
                    return (item, entry)
                }
            }
        }
        return nil
    }

    /// AppKit can claim a disabled equivalent and can dispatch hidden
    /// items. Match only eligible entries, preserving the original sender.
    static func performKeyEquivalent(_ event: NSEvent, in menu: NSMenu, driven: Bool) -> Bool {
        var equivalents: [(item: NSMenuItem, key: String, modifiers: NSEvent.ModifierFlags)] = []
        func collect(_ menu: NSMenu) {
            if !driven { menu.update() }
            for item in menu.items where !item.isHidden {
                if let submenu = item.submenu {
                    collect(submenu)
                    continue
                }
                guard item.action != nil else { continue }
                if let appItem = item as? AppMenuItem, let mirror = appItem.mirror {
                    guard mirror.validateMenuItem(appItem) else { continue }
                    if driven {
                        // Installing a menu can change its native equivalent,
                        // for example when a system item already uses it.
                        if let declared = appItem.declaredEquivalent {
                            equivalents.append((item, declared.key, declared.modifiers))
                        }
                        continue
                    }
                } else {
                    guard item.isEnabled, !driven || item is AppMenuItem else { continue }
                }
                if !item.keyEquivalent.isEmpty {
                    equivalents.append((item, item.keyEquivalent, item.keyEquivalentModifierMask))
                }
            }
        }
        collect(menu)
        guard !equivalents.isEmpty else { return false }

        let enabledMenu = NSMenu()
        enabledMenu.autoenablesItems = false
        let actions = MenuKeyActions()
        for (item, key, modifiers) in equivalents {
            let equivalent = enabledMenu.addItem(withTitle: item.title, action: #selector(MenuKeyActions.run(_:)),
                                                 keyEquivalent: key)
            equivalent.keyEquivalentModifierMask = modifiers
            equivalent.target = actions
            equivalent.representedObject = item
        }
        return enabledMenu.performKeyEquivalent(with: event) && actions.handled
    }

    private static func addMenu(to parent: NSMenu, title: String) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        item.submenu = menu
        parent.addItem(item)
        return menu
    }

    private static func add(to menu: NSMenu, title: String, action: Selector, key: String = "",
                            modifiers: UInt = NSEvent.ModifierFlags.command.rawValue) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: modifiers)
    }
}

/// The responder selectors AppKit uses for Undo and Redo menu items.
@objc private protocol MenuUndoActions {
    func undo(_ sender: Any?)
    func redo(_ sender: Any?)
}

/// The main menu must yield the event after the host's ordered dispatch.
@MainActor
final class HostMenuBar: NSMenu {
    // AppKit imports this override as nonisolated. The runtime check
    // below keeps access to the event on the main actor.
    nonisolated(unsafe) private weak var routedEvent: NSEvent?

    func skipAppKitEquivalent(for event: NSEvent) {
        routedEvent = event
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        MainActor.preconditionIsolated()
        guard routedEvent !== event else { return false }
        return super.performKeyEquivalent(with: event)
    }
}

/// App-owned commands can run during a spec. Standard and system-inserted items use NSMenuItem.
@MainActor
final class AppMenuItem: NSMenuItem {
    struct DeclaredEquivalent {
        let key: String
        let modifiers: NSEvent.ModifierFlags
        let name: String
    }

    weak var node: Node?
    weak var mirror: Menus.Mirror?
    var declaredEquivalent: DeclaredEquivalent?
}

@MainActor
private final class MenuKeyActions: NSObject {
    private(set) var handled = false
    @objc func run(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? NSMenuItem, let action = item.action else { return }
        if let item = item as? AppMenuItem, let mirror = item.mirror {
            handled = mirror.choose(item)
        } else {
            handled = NSApp.sendAction(action, to: item.target, from: item)
        }
    }
}

extension Menus {
    /// Retains each native item across attribute changes and reorders.
    @MainActor
    final class Mirror: NSObject, NSMenuItemValidation, NSMenuDelegate {
        private let standard: StandardBar?
        private let blocked: (Node) -> Bool
        private let toolbarMenuAvailable: (Node) -> Bool
        private let dispatch: (Node, String, String) -> Bool
        private var bars: [Node] = []
        var activeBar: Node? { bars.last }
        private var items: [ObjectIdentifier: NSMenuItem] = [:]
        private var owned: Set<ObjectIdentifier> = []
        private var marked: [ObjectIdentifier: Node] = [:]
        private var barChanged = false
        private var projected: [(NSMenu, NSMenuItem)] = []
        private(set) var tracking: Set<ObjectIdentifier> = []
        private var retired = false

        init(standard: StandardBar?, blocked: @escaping (Node) -> Bool,
             toolbarMenuAvailable: @escaping (Node) -> Bool = { _ in false },
             dispatch: @escaping (Node, String, String) -> Bool) {
            self.standard = standard
            self.blocked = blocked
            self.toolbarMenuAvailable = toolbarMenuAvailable
            self.dispatch = dispatch
            super.init()
        }

        static func validatePlacement(_ node: Node) {
            // A conditional can leave an empty text node or a comment
            // as its insertion point. Neither has a native menu item.
            if case .comment = node.kind { return }
            if case .text = node.kind, node.text.isEmpty { return }
            guard let parent = node.parent else { return }
            let name = node.name ?? "text"
            let context = parent.name ?? "text"
            let isMenu = context == "ui-menu"
            let isBar = context == "ui-menu-bar"
            let valid: Bool
            switch name {
            case "ui-menu-bar": valid = !elementNames.contains(context)
            case "ui-menu": valid = isMenu || isBar || context == "ui-toolbar-menu"
            case "ui-menu-item", "ui-menu-separator": valid = isMenu
            default: valid = !elementNames.contains(context)
            }
            if !valid { fatal("\(name) cannot be mounted inside \(context)") }
        }

        func item(_ node: Node) -> NSMenuItem? { items[ObjectIdentifier(node)] }

        // AppKit copies the submenu for the toolbar's overflow menu. Its
        // represented object tracks the original sender without retaining it.
        @MainActor
        private final class ToolbarSource {
            weak var item: AppMenuItem?
            init(_ item: AppMenuItem) { self.item = item }
        }

        private func inToolbar(_ node: Node) -> Bool {
            var parent = node.parent
            while let menu = parent, menu.name == "ui-menu" { parent = menu.parent }
            return parent?.name == "ui-toolbar-menu"
        }

        func mount(_ node: Node) {
            Self.validatePlacement(node)
            guard let name = node.name, elementNames.contains(name), !retired else { return }
            if name == "ui-menu-bar" {
                bars.append(node)
                barChanged = true
                return
            }

            let native: NSMenuItem
            switch name {
            case "ui-menu":
                let owner = AppMenuItem(title: "", action: nil, keyEquivalent: "")
                let menu = NSMenu()
                menu.delegate = self
                owner.submenu = menu
                native = owner
            case "ui-menu-item":
                let action = AppMenuItem(title: "", action: #selector(runItem(_:)), keyEquivalent: "")
                action.node = node
                action.mirror = self
                if inToolbar(node) { action.representedObject = ToolbarSource(action) }
                action.target = self
                native = action
            default: native = .separator()
            }
            items[ObjectIdentifier(node)] = native
            owned.insert(ObjectIdentifier(native))
            for name in node.attrs.keys { attribute(node, name) }
            mark(node.parent)
            mark(node)
        }

        func mark(_ parent: Node?) {
            guard let parent else { return }
            if parent.name == "ui-menu", item(parent) != nil {
                marked[ObjectIdentifier(parent)] = parent
            } else if parent === activeBar {
                barChanged = true
            }
        }

        func forget(_ node: Node) {
            mark(node.parent)
            if node.name == "ui-menu-bar" {
                if node === activeBar { barChanged = true }
                bars.removeAll { $0 === node }
            }
            let key = ObjectIdentifier(node)
            marked.removeValue(forKey: key)
            if let item = items.removeValue(forKey: key) {
                owned.remove(ObjectIdentifier(item))
            }
        }

        func attribute(_ node: Node, _ name: String) {
            guard let item = item(node) else { return }
            switch name {
            case "slot": mark(node)
            case "title":
                item.title = node.attrs[name] ?? ""
                item.submenu?.title = item.title
            case "enabled": item.isEnabled = node.attrs[name] != "false"
            case "checked": item.state = node.attrs[name] == "true" ? .on : .off
            case "icon":
                let word = node.attrs[name] ?? "none"
                if word.hasPrefix("symbol:") {
                    item.image = NSImage(systemSymbolName: String(word.dropFirst(7)), accessibilityDescription: nil)
                } else if word == "none" {
                    item.image = nil
                } else {
                    fatal("ui-menu-item: unknown icon \(word)")
                }
            case "keymap-down":
                guard let action = item as? AppMenuItem else { return }
                if inToolbar(node) { return }
                guard let word = node.attrs[name] else {
                    item.keyEquivalent = ""
                    action.declaredEquivalent = nil
                    return
                }
                let map = Keymap(word)
                guard map.entries.count == 1, map.every == nil, let chord = map.entries.first else {
                    fatal("ui-menu-item: a menu key equivalent must have one chord")
                }
                let flags = chord.commandModifiers
                guard let key = Menus.keyEquivalent(chord.key, flags: flags) else {
                    fatal("ui-menu-item: invalid menu key \(Host.quote(chord.key)) (use Ui.command_key(\"Backspace\") or Ui.command_key(\"Delete\") for a deletion shortcut)")
                }
                item.keyEquivalent = key
                var modifiers: NSEvent.ModifierFlags = []
                if flags & 1 != 0 { modifiers.insert(.control) }
                if flags & 2 != 0 { modifiers.insert(.option) }
                if flags & 4 != 0 { modifiers.insert(.shift) }
                if flags & 8 != 0 { modifiers.insert(.command) }
                item.keyEquivalentModifierMask = modifiers
                action.declaredEquivalent = AppMenuItem.DeclaredEquivalent(
                    key: key, modifiers: modifiers, name: Menus.chordName(chord.key, flags: flags)
                )
            default: break
            }
        }

        func rebuildMarked() {
            let changed = marked.values
            marked.removeAll()
            for node in changed {
                if let slot = node.attrs["slot"] {
                    guard node.parent?.name == "ui-menu-bar",
                          ["app", "file", "edit", "view", "window", "help"].contains(slot) else {
                        fatal("ui-menu: invalid standard slot \(Host.quote(slot)) in \(node.parent?.name ?? "none")")
                    }
                    if node.parent === activeBar { barChanged = true }
                    continue
                }
                guard let menu = item(node)?.submenu else { continue }
                menu.removeAllItems()
                for child in node.children {
                    if let item = item(child) { menu.addItem(item) }
                }
            }
            if barChanged {
                barChanged = false
                projectActiveBar()
            }
        }

        private func projectActiveBar() {
            for (menu, item) in projected.reversed() { menu.removeItem(item) }
            projected.removeAll()
            guard let standard, let activeBar else { return }
            for node in activeBar.children {
                if let name = node.attrs["slot"], let slot = standard.slots[name] {
                    insert(node.children.compactMap(item), into: slot.menu, at: slot.anchor, after: slot.afterAnchor)
                } else if let item = item(node) {
                    let window = standard.slots["window"]?.menu
                    let anchor = standard.bar.items.first { $0.submenu === window }
                    insert([item], into: standard.bar, at: anchor)
                }
            }
        }

        private func insert(_ items: [NSMenuItem], into menu: NSMenu, at anchor: NSMenuItem?, after: Bool = false) {
            let index = anchor.flatMap { anchor in menu.items.firstIndex { $0 === anchor } }
                .map { $0 + (after ? 1 : 0) } ?? menu.items.count
            for (offset, item) in items.enumerated() {
                menu.insertItem(item, at: index + offset)
                projected.append((menu, item))
            }
        }

        func retire() {
            retired = true
            bars.removeAll()
            projectActiveBar()
            items.removeAll()
            owned.removeAll()
            marked.removeAll()
            tracking.removeAll()
        }

        func menuWillOpen(_ menu: NSMenu) { tracking.insert(ObjectIdentifier(menu)) }
        func menuDidClose(_ menu: NSMenu) { tracking.remove(ObjectIdentifier(menu)) }

        private func availableCommand(_ item: NSMenuItem) -> Node? {
            let original = (item.representedObject as? ToolbarSource)?.item ?? (item as? AppMenuItem)
            guard !retired, let original, let node = original.node,
                  self.item(node) === original, node.attrs["enabled"] != "false" else { return nil }
            var parent = node.parent
            while let ancestor = parent {
                if ancestor === activeBar { return original === item && !blocked(node) ? node : nil }
                if ancestor.name == "ui-toolbar-menu" { return toolbarMenuAvailable(ancestor) ? node : nil }
                parent = ancestor.parent
            }
            return nil
        }

        func validateMenuItem(_ item: NSMenuItem) -> Bool { availableCommand(item) != nil }

        @objc private func runItem(_ sender: NSMenuItem) { _ = choose(sender) }

        func choose(_ sender: NSMenuItem) -> Bool {
            guard let node = availableCommand(sender) else { return false }
            if let word = node.attrs["checked"] {
                return dispatch(node, "change", word == "true" ? "false" : "true")
            }
            return dispatch(node, "select", "")
        }

        func choose(path: [String]) -> String? {
            guard path.count >= 2, var menu = standard?.bar else { return "menu needs a menu title and an item title" }
            for (index, title) in path.enumerated() {
                let found = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && $0.title == title }
                guard let item = found.first, found.count == 1 else {
                    return "found \(found.count) entries named \(Host.quote(title)) in the menu path"
                }
                if index == path.count - 1 {
                    guard let action = item as? AppMenuItem, action.mirror === self else {
                        return "menu item \(Host.quote(title)) is a system command"
                    }
                    guard item.submenu == nil else { return "menu item \(Host.quote(title)) is a submenu" }
                    guard choose(item) else { return "menu item \(Host.quote(title)) is unavailable" }
                    return nil
                }
                guard let submenu = item.submenu else { return "menu item \(Host.quote(title)) has no submenu" }
                menu = submenu
            }
            return nil
        }

        func dump() -> [String] {
            guard let standard else { return [] }
            return MenuBarDump.lines(standard.bar, originals: standard.items) { item in
                let id = ObjectIdentifier(item)
                return standard.items[id] != nil || owned.contains(id)
            }
        }
    }
}
