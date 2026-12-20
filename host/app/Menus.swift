import AppKit

@MainActor
enum Menus {
    private(set) static var standardDump: [String] = []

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
        add(to: view, title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.control.rawValue)

        let window = addMenu(to: bar, title: "Window")
        add(to: window, title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m")
        add(to: window, title: "Zoom", action: #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        add(to: window, title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)))

        let help = addMenu(to: bar, title: "Help")

        // Record the host-owned structure before AppKit inserts system items
        // and validates actions against whichever window has focus.
        standardDump = MenuBarDump.lines(bar)
        NSApp.mainMenu = bar
        NSApp.servicesMenu = services
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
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
        var equivalents: [NSMenuItem] = []
        func collect(_ menu: NSMenu) {
            if !driven { menu.update() }
            for item in menu.items where !item.isHidden {
                if let submenu = item.submenu { collect(submenu) }
                else if item.isEnabled, item.action != nil, !item.keyEquivalent.isEmpty, !driven || item is AppMenuItem {
                    equivalents.append(item)
                }
            }
        }
        collect(menu)
        guard !equivalents.isEmpty else { return false }

        let enabledMenu = NSMenu()
        enabledMenu.autoenablesItems = false
        let actions = MenuKeyActions()
        for item in equivalents {
            let equivalent = enabledMenu.addItem(withTitle: item.title, action: #selector(MenuKeyActions.run(_:)),
                                                 keyEquivalent: item.keyEquivalent)
            equivalent.keyEquivalentModifierMask = item.keyEquivalentModifierMask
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
final class AppMenuItem: NSMenuItem {}

@MainActor
private final class MenuKeyActions: NSObject {
    private(set) var handled = false
    @objc func run(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? NSMenuItem, let action = item.action else { return }
        handled = NSApp.sendAction(action, to: item.target, from: item)
    }
}
