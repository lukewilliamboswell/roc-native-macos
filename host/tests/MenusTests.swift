import AppKit

@MainActor
enum MenusTests {
    static let cases = [
        Case("Standard menus are installed under regular and accessory activation") {
            for test in startupCases {
                let child = try ChildRun.run(["--case", test.name])
                try check(!child.timedOut && child.reason == .exit && child.status == 0,
                          "\(test.name) failed.\n\(child.errorText)")
            }
        },
        Case("MenusTests.nativeKeyDispatch") {
            let child = try ChildRun.run(["--case", nativeDispatchChild.name])
            try check(!child.timedOut && child.reason == .exit && child.status == 0,
                      "The native keyboard test failed.\n\(child.errorText)")
            let warning = "The document shortcut \"cmd+q\" is shadowed by the menu item \(Host.quote("Quit \(Menus.appName)"))."
            let warnings = child.errorText.split(separator: "\n").filter { $0.contains("is shadowed by the menu item") }
            try check(warnings.map(String.init) == [warning, warning],
                      "Expected one Quit warning per mount.\n\(child.errorText)")
        },
        Case("Menus reject a command outside a menu", fatalMessage: "ui-menu-item cannot be mounted inside ui-vstack") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-menu-item", 1, in: 0))
            }
        },
        Case("Menus reject a view inside a menu", fatalMessage: "ui-button cannot be mounted inside ui-menu") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-menu-bar", 1, in: 0) + AlertTests.elem("ui-menu", 2, in: 1)
                           + AlertTests.elem("ui-button", 3, in: 2))
            }
        },
        Case("Menus reject plain Backspace", fatalMessage: invalidKey("Backspace")) {
            try invalidMenuKey("pa-----9:Backspace")
        },
        Case("Menus reject Shift-only Delete", fatalMessage: invalidKey("Delete")) {
            try invalidMenuKey("pa--S--6:Delete")
        },
        Case("Menus reject plain literal forward Delete", fatalMessage: invalidKey("\u{F728}")) {
            try invalidMenuKey("pa-----3:\u{F728}")
        },
        Case("Menus reject Shift-only literal forward Delete", fatalMessage: invalidKey("\u{F728}")) {
            try invalidMenuKey("pa--S--3:\u{F728}")
        },
        Case("Menus accept modified forward Delete and reject literal ASCII deletion codes") {
            try check(Menus.keyEquivalent("\u{F728}", flags: 8) == "\u{F728}",
                      "Command with literal forward Delete should still work.")
            try check(Menus.keyEquivalent("\u{7F}", flags: 8) == nil && Menus.keyEquivalent("\u{08}", flags: 8) == nil,
                      "ASCII control characters should use the named Backspace key.")
        },
        Case("Menus reject unknown keys", fatalMessage: invalidKey("Oops")) {
            try invalidMenuKey("pa----P4:Oops")
        },
    ]

    private static func invalidKey(_ key: String) -> String {
        "ui-menu-item: invalid menu key \(Host.quote(key)) (use Ui.command_key(\"Backspace\") or Ui.command_key(\"Delete\") for a deletion shortcut)"
    }

    private static func invalidMenuKey(_ word: String) throws {
        try AlertTests.withHost { host in
            host.apply([0] + AlertTests.elem("ui-menu-bar", 1, in: 0) + AlertTests.elem("ui-menu", 2, in: 1)
                       + AlertTests.elem("ui-menu-item", 3, in: 2) + AlertTests.attr("keymap-down", word, at: 3))
        }
    }

    // AppKit registers the Services menu once, so each startup gets its own process.
    private static let startupCases = [
        Case("MenusTests.regular") { try verifyMenus(policy: .regular, mode: .inPlace) },
        Case("MenusTests.accessory") { try verifyMenus(policy: .accessory, mode: .rebuild) },
        Case("MenusTests.release") { try verifyMenus(policy: .regular, mode: nil) },
    ]

    private static let nativeDispatchChild = Case("MenusTests.nativeKeyDispatchChild") {
        try verifyNativeKeyDispatch()
    }

    static let childCases = startupCases + [nativeDispatchChild]

    private static var receivedKeys: [UInt32] = []

    private static func verifyNativeKeyDispatch() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        Menus.buildStandardBar(delegate: delegate)
        let bar = try require(app.mainMenu, "Missing the installed menu bar.")
        let tools = try require(bar.item(withTitle: "View")?.submenu, "Missing View menu.")

        var stub = HostSplitTests.mountStub()
        stub.eventCall = { _, handler, payload in
            MainActor.assumeIsolated { MenusTests.receivedKeys.append(handler) }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = HostSplitTests.makeHost(window: window)
        app.editingWindow = window
        defer {
            host.stop()
            app.editingWindow = nil
            window.close()
            roc_test_engine_reset()
            stub.keys.releaseBytes()
            receivedKeys.removeAll()
        }
        host.start()
        let action = MenuAction()
        let menuItem = AppMenuItem(title: "New Note", action: #selector(MenuAction.run(_:)), keyEquivalent: "n")
        menuItem.target = action
        menuItem.keyEquivalentModifierMask = .command
        let document: UInt32 = 1
        host.apply([0] + AlertTests.elem("ui-shortcut", document, in: 0)
                   + AlertTests.attr("keymap-down", "pa----P1:n", at: document)
                   + listenForKey(at: document, handler: 11, document: true))
        tools.addItem(menuItem)

        func commandN() throws -> NSEvent {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    characters: "n", charactersIgnoringModifiers: "n",
                                                    isARepeat: false, keyCode: 45), "Could not create Command-N.")
            try check(event.window === window, "The event did not belong to the host window.")
            return event
        }

        app.sendEvent(try commandN())
        try check(action.received == [menuItem] && receivedKeys.isEmpty,
                  "Command-N must run the menu action exactly once, ahead of the document shortcut.")

        let focused: UInt32 = 2
        host.apply([0] + AlertTests.elem("ui-vstack", focused, in: 0)
                   + AlertTests.attr("keymap-down", "ka----P1:n", at: focused)
                   + listenForKey(at: focused, handler: 22, document: false))
        let container = try require(host.node(focused).view, "Missing the focused element's native view.")
        let responder = NSTextView()
        container.addSubview(responder)
        try check(window.makeFirstResponder(responder), "Could not focus the native responder.")
        let kept = try commandN()
        app.sendEvent(kept)
        try check(receivedKeys == [22] && action.received == [menuItem],
                  "The keep-default keymap did not win exclusively through the installed monitor.")

        // Apply real LISTEN and ATTR commands, then repeat the same binding
        // before removing and remounting it. No Command-Q event is sent.
        let quit: UInt32 = 3
        let listen = listenForKey(at: quit, handler: 33, document: true)
        let mountQuit = AlertTests.elem("ui-shortcut", quit, in: 0) + listen
            + AlertTests.attr("keymap-down", "pa----P1:q", at: quit)
        host.apply([0] + mountQuit)
        host.apply([0] + listen)
        host.apply([0] + AlertTests.remove(quit) + mountQuit)
        try verifyDrivenMenuKeys(host, in: bar)
        try check(!window.isVisible, "The keyboard test revealed its window.")
    }

    private static func verifyDrivenMenuKeys(_ host: Host, in bar: NSMenu) throws {
        let systemQuit = try require(bar.items.first?.submenu?.item(withTitle: "Quit \(Menus.appName)"), "Missing standard Quit.")
        let standardAction = MenuAction()
        systemQuit.action = #selector(MenuAction.run(_:))
        systemQuit.target = standardAction

        host.apply([0] + AlertTests.elem("ui-menu-bar", 4, in: 0)
                   + AlertTests.elem("ui-menu", 5, in: 4) + AlertTests.attr("title", "Commands", at: 5))
        for (id, title) in [(6 as UInt32, "First Command"), (7 as UInt32, "Second Command")] {
            host.apply([0] + AlertTests.elem("ui-menu-item", id, in: 5)
                       + AlertTests.attr("title", title, at: id)
                       + AlertTests.attr("keymap-down", "pa----P1:q", at: id)
                       + listen(at: id, handler: id, event: "select", kind: 0, policies: 0))
            let native = try require(host.menuMirror.item(host.node(id)), "Missing declared command.")
            // AppKit can clear an installed equivalent that conflicts with Quit.
            native.keyEquivalent = ""
            native.keyEquivalentModifierMask = .shift
        }
        try check(host.menuMirror.dump().contains { $0.contains("(item \"First Command\" :key \"cmd+q\")") },
                  "The dump lost the declared equivalent after AppKit changed it.")

        let nativeEvent = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                        timestamp: 0, windowNumber: host.primaryWindow.window.windowNumber,
                                                        context: nil, characters: "q", charactersIgnoringModifiers: "q",
                                                        isARepeat: false, keyCode: 12), "Missing Command-Q event.")
        try check(Menus.performKeyEquivalent(nativeEvent, in: bar, driven: false) && standardAction.received == [systemQuit],
                  "Native Command-Q no longer reaches the standard command.")

        receivedKeys.removeAll()
        guard case .delivered(true) = host.press("cmd+q") else {
            throw CheckFailure(message: "A driven press missed the declared Command-Q.", file: #filePath, line: #line)
        }
        try check(receivedKeys == [6] && standardAction.received == [systemQuit],
                  "The first eligible app command did not receive the driven press.")
        host.apply([0] + AlertTests.attr("enabled", "false", at: 6))
        guard case .delivered(true) = host.press("cmd+q") else {
            throw CheckFailure(message: "The enabled app command did not receive the driven press.", file: #filePath, line: #line)
        }
        try check(receivedKeys == [6, 7] && standardAction.received == [systemQuit],
                  "The driven press did not skip the disabled app command.")
    }

    private static func listenForKey(at node: UInt32, handler: UInt32, document: Bool) -> [UInt8] {
        listen(at: node, handler: handler, event: "keydown", kind: 4, policies: document ? 16 : 0)
    }

    private static func listen(at node: UInt32, handler: UInt32, event: String, kind: UInt8, policies: UInt32) -> [UInt8] {
        var command: [UInt8] = [11]
        Wire.putU32(&command, node)
        Wire.putU32(&command, handler)
        Wire.putStr(&command, event)
        command.append(kind)
        Wire.putU32(&command, policies)
        return command
    }

    @MainActor
    private final class MenuAction: NSObject {
        var received: [NSMenuItem] = []
        @objc func run(_ sender: NSMenuItem) { received.append(sender) }
    }

    private static func verifyMenus(policy: NSApplication.ActivationPolicy, mode: AppDelegate.ReloadMode?) throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "missing editing application")
        try check(app.setActivationPolicy(policy), "could not set activation policy")
        let delegate = AppDelegate(spec: nil, reloadMode: mode)
        Menus.buildStandardBar(delegate: delegate)
        let bar = try require(app.mainMenu, "missing installed menu bar")
        let items = bar.items
        try check(items.map(\.title) == [Menus.appName, "File", "Edit", "View", "Window", "Help"], "wrong menu order")
        let services = try require(app.servicesMenu, "no registered Services menu")
        try check(items[0].submenu?.item(withTitle: "Services")?.submenu === services, "wrong Services menu")
        let windows = try require(app.windowsMenu, "no registered Window menu")
        try check(items[4].submenu === windows, "wrong Window menu")
        let help = try require(app.helpMenu, "no registered Help menu")
        try check(items[5].submenu === help, "wrong Help menu")
        let edit = try require(items[2].submenu, "missing Edit menu")
        for (title, key, action) in [("Undo", "z", "undo:"), ("Cut", "x", "cut:"), ("Copy", "c", "copy:"),
                                     ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:")] {
            let item = try require(edit.item(withTitle: title), "missing \(title)")
            try check(item.target == nil && item.action == NSSelectorFromString(action), "wrong responder-chain action for \(title)")
            try check(item.keyEquivalent == key && item.keyEquivalentModifierMask == .command, "wrong shortcut for \(title)")
        }
        let view = try require(items[3].submenu, "missing View menu")
        let reloadTitles = mode.map { [$0.title] } ?? []
        try check(view.items.map(\.title) == reloadTitles + ["Enter Full Screen"], "wrong View menu items")
        if let mode {
            let reload = try require(view.item(withTitle: mode.title), "missing View reload item")
            try check(reload.target === delegate && reload.keyEquivalent == "r" && reload.keyEquivalentModifierMask == .command,
                      "wrong View reload target or shortcut")
            try verifyEditing(in: app, menu: edit)
        }
    }

    private static func verifyEditing(in app: MenuEditingApplication, menu: NSMenu) throws {
        let bounds = NSRect(x: 0, y: 0, width: 300, height: 120)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        app.editingWindow = window
        defer { app.editingWindow = nil }

        let field = NSTextField(string: "Swift field")
        field.frame = NSRect(x: 0, y: 88, width: 300, height: 24)
        window.contentView?.addSubview(field)
        let provider = MenuFieldEditor()
        window.delegate = provider
        try check(window.makeFirstResponder(field) && window.firstResponder === provider.editor,
                  "the text field did not activate its editor")
        try verifyClipboardActions(in: app, menu: menu, editor: provider.editor)

        let area = MenuClipboardEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        area.isRichText = false
        area.allowsUndo = true
        area.string = "Swift area"
        let scroll = NSScrollView(frame: area.frame)
        scroll.documentView = area
        window.contentView?.addSubview(scroll)
        try check(window.makeFirstResponder(area) && window.firstResponder === area,
                  "the text area did not become the first responder")
        try verifyClipboardActions(in: app, menu: menu, editor: area)
    }

    private static func verifyClipboardActions(in app: NSApplication, menu: NSMenu, editor: MenuClipboardEditor) throws {
        defer { editor.pasteboard.releaseGlobally() }

        func action(_ title: String) throws -> (NSMenuItem, Selector) {
            let item = try require(menu.item(withTitle: title), "missing \(title) menu item")
            return (item, try require(item.action, "missing \(title) action"))
        }

        let original = editor.string
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        let (copy, copyAction) = try action("Copy")
        try check(app.target(forAction: copyAction, to: nil, from: copy) as? NSTextView === editor,
                  "AppKit did not resolve Copy to the current editor")
        try check(app.sendAction(copyAction, to: nil, from: copy), "AppKit did not send Copy")
        try check(editor.pasteboard.string(forType: .string) == "Swift", "Copy did not serialize the selected text")

        editor.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
        let (paste, pasteAction) = try action("Paste")
        try check(app.target(forAction: pasteAction, to: nil, from: paste) as? NSTextView === editor,
                  "AppKit did not resolve Paste to the current editor")
        try check(app.sendAction(pasteAction, to: nil, from: paste), "AppKit did not send Paste")
        try check(editor.string == original + "Swift", "Paste did not insert the copied text")
        editor.breakUndoCoalescing()

        let (undo, undoAction) = try action("Undo")
        try check(app.target(forAction: undoAction, to: nil, from: undo) != nil,
                  "AppKit did not resolve Undo through the responder chain")
        try check(app.sendAction(undoAction, to: nil, from: undo), "AppKit did not send Undo")
        try check(editor.string == original, "Undo did not restore the original text")
    }
}

/// Gives AppKit a key window for responder lookup without ordering it onscreen.
private final class MenuEditingApplication: NSApplication {
    var editingWindow: NSWindow?
    override var keyWindow: NSWindow? { editingWindow }
    override var mainWindow: NSWindow? { editingWindow }
}

@MainActor
private final class MenuFieldEditor: NSObject, NSWindowDelegate {
    let editor = MenuClipboardEditor()

    func windowWillReturnFieldEditor(_ window: NSWindow, to client: Any?) -> Any? {
        editor.isFieldEditor = true
        return editor
    }
}

/// Redirects only the pasteboard, using NSTextView to read and write the selection.
private final class MenuClipboardEditor: NSTextView {
    let pasteboard = NSPasteboard.withUniqueName()

    override func copy(_ sender: Any?) {
        let types = writablePasteboardTypes
        pasteboard.declareTypes(types, owner: nil)
        _ = writeSelection(to: pasteboard, types: types)
    }

    override func paste(_ sender: Any?) {
        _ = readSelection(from: pasteboard)
    }
}
