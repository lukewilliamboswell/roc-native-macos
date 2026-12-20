import AppKit

@MainActor
enum Menus {
    private(set) static var standardDump: [String] = []

    static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ProcessInfo.processInfo.processName
    }

    static func buildStandardBar(delegate: AppDelegate) {
        let bar = NSMenu()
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
