import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum MenusTests {
    static let cases: [Case] = [
        // AppKit registers the Services menu once, so each startup gets its own process.
        Case("MenusTests.regular", process: .own) { try verifyMenus(policy: .regular, mode: .inPlace) },
        Case("MenusTests.accessory", process: .own) { try verifyMenus(policy: .accessory, mode: .rebuild) },
        Case("MenusTests.release", process: .own) { try verifyMenus(policy: .regular, mode: nil) },
        Case("MenusTests.nativeKeyDispatch", process: .own { child in
            try child.checkPassed()
            let warning = "the shortcut \"cmd+q\" runs the standard menu item \(Host.quote("Quit \(Menus.appName)")), so choose another key."
            let warnings = child.errorText.split(separator: "\n").filter { $0.hasPrefix("the shortcut ") }
            try check(warnings.map(String.init) == [warning],
                      "Expected one Quit warning for two mounts.\n\(child.errorText)")
        }) { try verifyNativeKeyDispatch() },
        Case("MenusTests.appKeyBeatsReload", process: .own) { try verifyDevelopmentKey() },
        Case("MenusTests.standardItemsFollowTheWindow", process: .own) { try verifyAvailability() },
        Case("MenusTests.oneSearchForAKey", process: .own) { try verifyOneSearch(development: false) },
        Case("MenusTests.oneSearchWithReload", process: .own) { try verifyOneSearch(development: true) },
        Case("MenusTests.standardKeysAreReported", process: .own) { try verifyStandardKeys() },
        Case("MenusTests.globeKeys", process: .own { child in
            try child.checkPassed()
            try check(!child.errorText.contains("NSEventModifierFlagFunction"), "AppKit refused a key of a copied item.\n\(child.errorText)")
        }) { try verifyGlobeKeys() },
        Case("MenusTests.keysChosenInSystemSettings", process: .own) { try verifyUserKeys() },
        Case("MenusTests.specRunsStandardCommands", process: .own) { try verifySpecCommands() },
        Case("MenusTests.nativeToolbarVisibility", process: .own) { try verifyNativeToolbarVisibility() },
        Case("MenusTests.keysAfterFind", process: .own) { try verifyKeysAfterFind() },
        Case("MenusTests.findWhereverTheFieldIs", process: .own) { try verifyFindWhereverTheFieldIs() },
        Case("MenusTests.nativeToolbarOverflow") { try verifyNativeToolbarOverflow() },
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
        Case("A menu key keeps its name through AppKit's character") {
            for key in Set(Keymap.namedKeys.values).union(["n", "7", ","]) {
                let native = try require(Menus.keyEquivalent(key, flags: 8), "No menu key for \(key).")
                let name = Menus.chordName(native, flags: 8)
                try check(name == "cmd+\(key)", "The menu key cmd+\(key) is named \(name).")
            }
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
            host.apply(commandBatch(AlertTests.elem("ui-menu-bar", 1, in: 0), AlertTests.elem("ui-menu", 2, in: 1),
                                    AlertTests.elem("ui-menu-item", 3, in: 2), AlertTests.attr("keymap-down", word, at: 3)))
        }
    }

    private static var receivedKeys: [UInt32] = []

    private static func verifyNativeToolbarVisibility() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        Menus.buildStandardBar(delegate: delegate)
        let view = try require(app.mainMenu?.item(withTitle: "View")?.submenu, "Missing View menu.")
        let command = try require(view.item(withTitle: "Show Toolbar"), "Missing Show Toolbar command.")
        let action = try require(command.action, "Missing toolbar toggle action.")

        try AlertTests.withHost(deferredWindow: false) { host in
            let window = host.primaryWindow.window
            let other = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: true)
            app.editingWindow = window
            defer { app.editingWindow = nil }

            view.update()
            try check(!command.isEnabled, "The View command is enabled before the key window has a toolbar.")

            host.apply([0] + AlertTests.elem("ui-toolbar", 1, in: 0))
            let toolbar = try require(window.toolbar, "The host did not attach the toolbar.")
            try check(toolbar.isVisible, "The toolbar should start visible.")

            app.editingWindow = other
            view.update()
            try check(!command.isEnabled, "The View command is enabled for a different key window without a toolbar.")
            app.editingWindow = window

            view.update()
            try check(command.isEnabled && command.target == nil
                      && app.target(forAction: action, to: nil, from: command) as? NSWindow === window,
                      "The View command did not resolve to the key window with the toolbar.")
            view.performActionForItem(at: view.index(of: command))
            try check(!toolbar.isVisible, "Selecting the View command did not hide the toolbar.")

            view.update()
            try check(command.isEnabled, "The View command is disabled while the key window's toolbar is hidden.")
            view.performActionForItem(at: view.index(of: command))
            try check(toolbar.isVisible, "Selecting the View command did not show the toolbar again.")

            host.apply([0] + AlertTests.remove(1))
            view.update()
            try check(window.toolbar == nil && !command.isEnabled, "The View command is enabled after toolbar removal.")
        }
    }

    /// The keys come one behind the other as from a keyboard. The first ones after
    /// Command-F go into the field, also when the toolbar has to come first.
    private static func verifyKeysAfterFind() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        let find = try standardItem("Edit", "Find…")
        let window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled, .closable],
                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        app.editingWindow = window
        defer { app.editingWindow = nil }
        try AlertTests.withHost(nativeKeys: true, window: window) { host in
            // `NSApplication` gives a letter only to the window that really is in front.
            @MainActor func give(_ event: NSEvent) {
                guard let event = host.receive(event) else { return }
                if event.modifierFlags.contains(.command), app.mainMenu?.performKeyEquivalent(with: event) == true { return }
                window.sendEvent(event)
            }
            let page = AlertTests.elem("ui-text-field", 1, in: 0) + AlertTests.elem("ui-toolbar", 2, in: 0)
            host.apply([0] + page)
            try check(host.primaryWindow.focus(host.node(1)), "The page's field did not take the focus.")
            try check(find.isHidden && find.keyEquivalent.isEmpty, "Find is there without a search field.")
            let command = try commandKey("f", code: 3, in: window)
            host.apply([0] + ToolbarItemsModelTests.search(3, in: 2))
            try check(!find.isHidden && find.keyEquivalent == "f", "Find did not come with the search field.")
            for (width, hidden) in [(600, false), (600, true), (240, false), (240, true)] {
                window.setContentSize(NSSize(width: width, height: 300))
                if hidden { window.toggleToolbarShown(nil) }
                _ = host.primaryWindow.focus(host.node(1))
                AlertTests.events.removeAll()
                for event in [command, try letterKey("a", code: 0, in: window), try letterKey("d", code: 2, in: window), command, try letterKey("x", code: 7, in: window)] { give(event) }
                let heard = heardTexts()
                try check(heard == ["3 a", "3 ad", "3 x"], "With the toolbar \(hidden ? "hidden" : "shown") at \(width) points the app heard \(heard).")
                try check(host.primaryWindow.focusResponder === host.node(3).view, "At \(width) points the field lost the keyboard to \(String(describing: window.firstResponder)).")
                try check(window.toolbar?.isVisible == true, "Find did not show the toolbar.")
                host.apply([0] + AlertTests.attr("value", "", at: 3))
            }
            host.primaryWindow.focusSheetCount = 1
            find.menu?.update()
            try check(!find.isEnabled, "Find is there under a sheet.")
            host.primaryWindow.focusSheetCount = 0
            host.apply([0] + AlertTests.remove(3))
            try check(find.isHidden && find.keyEquivalent.isEmpty, "Find stayed after the search field left.")
        }
    }

    /// AppKit chooses the window that shows a toolbar. In full screen that need not
    /// be the window of the page.
    private static func verifyFindWhereverTheFieldIs() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        func makeWindow() -> KeyedWindow {
            let window = KeyedWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled, .closable],
                                     backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let window = makeWindow(), other = makeWindow(), panel = makeWindow()
        defer { app.editingWindow = nil }
        try AlertTests.withHost(nativeKeys: true, window: window) { host in
            let owner = host.primaryWindow
            host.apply([0] + AlertTests.elem("ui-text-field", 1, in: 0) + AlertTests.elem("ui-toolbar", 2, in: 0)
                       + ToolbarItemsModelTests.search(3, in: 2))
            let page = try require(host.node(1).view, "Missing field."), field = try require(host.node(3).view, "Missing search field.")
            app.editingWindow = panel
            try check(owner.toolbar.find() && app.editingWindow === window && owner.focusResponder === field, "Find left the keys to a panel.")

            // A press in the field that has the focus already is for the field.
            window.layoutIfNeeded()
            let waiting = host.newKey(for: window)
            owner.pendingKeys.append(waiting)
            let place = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
            let press = host.beginPress(try mouseDown(at: place, in: window))
            press?.land()
            try check(press?.place?.view === field, "A press in the toolbar's field has no place.")
            owner.pendingKeys.removeAll { $0 === waiting }
            host.settleInput()

            try check(owner.focus(host.node(1)), "The page's field did not take the focus.")
            other.contentView?.addSubview(field)
            other.allowsKey = false
            try check(!owner.toolbar.find() && owner.focusResponder === page && app.editingWindow === window,
                      "AppKit refused the field, and the page lost the keyboard.")
            other.allowsKey = true
            try check(owner.toolbar.find() && field.window === other && app.editingWindow === other && owner.focusResponder === field,
                      "Find did not follow the field into its window.")
            AlertTests.events.removeAll()
            for event in [try letterKey("a", code: 0, in: other), try letterKey("d", code: 2, in: other)] {
                if let event = host.receive(event) { other.sendEvent(event) }
            }
            try check(heardTexts() == ["3 a", "3 ad"],
                      "The app did not hear the keys of the field in the other window.")
            host.apply([0] + AlertTests.remove(3))
            try check(app.editingWindow === window && owner.focusResponder === page, "The keyboard did not go back to the page when the field left.")
        }
    }

    private static func heardTexts() -> [String] {
        AlertTests.events.map { "\($0.node) \(String(decoding: $0.payload, as: UTF8.self))" }
    }

    private static func letterKey(_ letter: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code),
                    "Could not create the key \(letter).")
    }

    private static func mouseDown(at place: NSPoint, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: .leftMouseDown, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Could not make a press.")
    }

    /// AppKit makes no window key in a process that can't come to the front.
    private final class KeyedWindow: NSWindow {
        var allowsKey = true
        override var canBecomeKey: Bool { allowsKey }
        override func makeKey() { (NSApp as? MenuEditingApplication)?.editingWindow = self }
    }

    private static func verifyNativeToolbarOverflow() throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            let window = host.primaryWindow.window
            let toolbarID: UInt32 = 1
            let lastID: UInt32 = 9
            let title = "Toolbar Command \(lastID)"
            @MainActor func button(_ id: UInt32) -> [UInt8] {
                AlertTests.elem("ui-toolbar-item", id, in: toolbarID)
                    + AlertTests.attr("key", String(id), at: id)
                    + AlertTests.attr("title", "Toolbar Command \(id)", at: id)
                    + listen(at: id, handler: id + 100, event: "select", kind: 0, policies: 0)
            }
            var batch = [UInt8(0)] + AlertTests.elem("ui-toolbar", toolbarID, in: 0)
                + AlertTests.attr("style", "expanded", at: toolbarID)
                + AlertTests.attr("display", "label-only", at: toolbarID)
            for id in 2...lastID { batch += button(id) }
            host.apply(batch)
            window.setContentSize(NSSize(width: 300, height: 200))
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            window.displayIfNeeded()

            let toolbar = try require(window.toolbar, "Missing native toolbar.")
            let item = try require(toolbar.items.last, "Missing the last toolbar item.")
            let visible = try require(toolbar.visibleItems, "AppKit has not laid out the toolbar.")
            try check(window.isVisible && !visible.isEmpty && item.label == title && !visible.contains(where: { $0 === item }),
                      "The shown, constrained toolbar did not overflow its last item.")

            for control in visible {
                let fact = try AccessibilityProbe.toolbarItem(control, in: window).get()
                try check(fact.hasPrefix("(button \"\(control.label)\""),
                          "The overflow control displaced an accessible toolbar button.")
            }
            if case .success = AccessibilityProbe.toolbarItem(item, in: window) {
                throw ItfProblem("An overflowed item was exposed as a visible toolbar button.")
            }
            let representation = try require(item.menuFormRepresentation, "Missing the overflowed item's menu representation.")
            let choice = try require(representation.copy() as? NSMenuItem, "The menu representation could not be copied.")
            let action = try require(choice.action, "Missing overflow action.")
            let menu = NSMenu()
            menu.addItem(choice)
            menu.update()
            try check(choice.title == title && choice.isEnabled, "The overflow menu lost the command label or enabled state.")
            menu.performActionForItem(at: 0)
            let expected = [QueuedEvent(node: lastID, handler: lastID + 100, payload: [])]
            try check(AlertTests.events == expected, "Selecting the overflow item did not send its command once.")

            host.apply([0] + AlertTests.attr("enabled", "false", at: lastID))
            menu.update()
            try check(!choice.isEnabled, "AppKit validated a disabled toolbar command in the menu.")
            try check(NSApp.sendAction(action, to: choice.target, from: choice) && AlertTests.events == expected,
                      "A direct action from the disabled overflow item sent a command.")

            host.apply([0] + AlertTests.remove(lastID) + button(lastID))
            menu.update()
            try check(!choice.isEnabled, "AppKit validated the old overflow item after a same-key replacement.")
            try check(NSApp.sendAction(action, to: choice.target, from: choice) && AlertTests.events == expected,
                      "The old overflow item sent a command to its same-key replacement.")

            var more = [UInt8(0)] + AlertTests.elem("ui-toolbar-menu", 10, in: toolbarID)
            more += AlertTests.attr("key", "sort", at: 10)
            more += AlertTests.attr("title", "Sort", at: 10)
            more += AlertTests.elem("ui-menu", 11, in: 10)
            more += AlertTests.attr("title", "Sort", at: 11)
            more += AlertTests.elem("ui-menu-item", 12, in: 11)
            more += AlertTests.attr("title", "By City", at: 12)
            more += listen(at: 12, handler: 112, event: "select", kind: 0, policies: 0)
            host.apply(more)
            window.setContentSize(NSSize(width: 300, height: 200))
            window.displayIfNeeded()
            let pull = try require(toolbar.items.last as? NSMenuToolbarItem, "Missing overflowed pull-down.")
            let after = try require(toolbar.visibleItems, "AppKit has not laid out the pull-down.")
            try check(!after.contains(where: { $0 === pull }), "The last pull-down did not overflow.")
            let menuRep = try require(pull.menuFormRepresentation, "The overflowed pull-down had no menu representation.")
            let copy = try require(menuRep.copy() as? NSMenuItem, "The pull-down representation could not be copied.")
            let submenu = try require(copy.submenu, "The overflowed pull-down lost its submenu.")
            let city = try require(submenu.items.first, "The overflowed pull-down lost its entry.")
            submenu.update()
            try check(city.title == "By City" && city.isEnabled, "The overflowed pull-down lost its enabled entry.")
            submenu.performActionForItem(at: 0)
            let selected = expected + [QueuedEvent(node: 12, handler: 112, payload: [])]
            try check(AlertTests.events == selected,
                      "Selecting the overflowed pull-down entry did not send exactly one action.")
            let select = try require(city.action, "Missing copied pull-down action.")
            host.apply([0] + AlertTests.attr("enabled", "false", at: 10))
            submenu.update()
            try check(!city.isEnabled && NSApp.sendAction(select, to: city.target, from: city)
                      && AlertTests.events == selected, "A copied command ignored its disabled pull-down.")
            host.apply([0] + AlertTests.remove(10) + Array(more.dropFirst()))
            submenu.update()
            try check(!city.isEnabled && NSApp.sendAction(select, to: city.target, from: city)
                      && AlertTests.events == selected, "A copied command reached a replacement pull-down.")
        }
    }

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
        host.apply(commandBatch(AlertTests.elem("ui-shortcut", document, in: 0),
                                AlertTests.attr("keymap-down", "pa----P1:n", at: document),
                                listenForKey(at: document, handler: 11, document: true)))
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
        host.apply(commandBatch(AlertTests.elem("ui-vstack", focused, in: 0),
                                AlertTests.attr("keymap-down", "ka----P1:n", at: focused),
                                listenForKey(at: focused, handler: 22, document: false)))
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
        try verifySpecMenuKeys(host, in: bar)
        try check(!window.isVisible, "The keyboard test revealed its window.")
    }

    private static func verifySpecMenuKeys(_ host: Host, in bar: NSMenu) throws {
        let systemQuit = try require(bar.items.first?.submenu?.item(withTitle: "Quit \(Menus.appName)"), "Missing standard Quit.")
        let standardAction = MenuAction()
        // Watch the standard action without quitting the test process.
        systemQuit.action = #selector(NSApplication.terminate(_:))
        systemQuit.target = standardAction

        host.apply(commandBatch(AlertTests.elem("ui-menu-bar", 4, in: 0),
                                AlertTests.elem("ui-menu", 5, in: 4), AlertTests.attr("title", "Commands", at: 5)))
        for (id, title) in [(6 as UInt32, "First Command"), (7 as UInt32, "Second Command")] {
            host.apply(commandBatch(AlertTests.elem("ui-menu-item", id, in: 5),
                                    AlertTests.attr("title", title, at: id),
                                    AlertTests.attr("keymap-down", "pa----P1:q", at: id),
                                    listen(at: id, handler: id, event: "select", kind: 0, policies: 0)))
        }
        try check(host.keyProblems.count == 3 && host.keyProblems[0].hasPrefix("the shortcut \"cmd+q\" runs"),
                  "The app was not told that Quit has its shortcut and its two menu keys: \(host.keyProblems)")
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:j", at: 7))
        let lost = host.menuKeyProblems
        try check(lost == ["the key \"cmd+q\" of the menu item \"First Command\" runs the standard item \"Quit \(Menus.appName)\", so choose another key"],
                  "An item that changed its key is still reported, or the other one is not: \(lost)")
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:q", at: 7))

        let nativeEvent = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                        timestamp: 0, windowNumber: host.primaryWindow.window.windowNumber,
                                                        context: nil, characters: "q", charactersIgnoringModifiers: "q",
                                                        isARepeat: false, keyCode: 12), "Missing Command-Q event.")
        try check(Menus.performKeyEquivalent(nativeEvent, in: bar, using: AppKitMenuCommands())
                      && standardAction.received == [systemQuit],
                  "Native Command-Q no longer reaches the standard command.")

        // A spec takes the same path and stops at the same item.
        receivedKeys.removeAll()
        guard case .failed(let reason) = host.press("cmd+q"), reason.contains("Quit \(Menus.appName)"), reason.contains("(quit)") else {
            throw CheckFailure(message: "A press of a key that Quit has did not name Quit.", file: #filePath, line: #line)
        }
        try check(receivedKeys.isEmpty && standardAction.received == [systemQuit],
                  "A press ran the app's command, which a person's key never reaches.")

        for id in [6 as UInt32, 7] {
            host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:j", at: id))
        }
        guard case .delivered(true) = host.press("cmd+j") else {
            throw CheckFailure(message: "A press missed the declared Command-J.", file: #filePath, line: #line)
        }
        try check(receivedKeys == [6], "The first eligible app command did not receive the press.")
        host.apply([0] + AlertTests.attr("enabled", "false", at: 6))
        guard case .delivered(true) = host.press("cmd+j") else {
            throw CheckFailure(message: "The enabled app command did not receive the press.", file: #filePath, line: #line)
        }
        try check(receivedKeys == [6, 7], "The press did not skip the disabled app command.")

        // An item that is enabled later takes the key of a shortcut, which only a press finds out.
        let hidden = "The document shortcut \"cmd+e\" is shadowed by the menu item \"First Command\""
        host.apply(commandBatch(AlertTests.elem("ui-shortcut", 8, in: 0), AlertTests.attr("keymap-down", "pa----P1:e", at: 8),
                                listenForKey(at: 8, handler: 44, document: true), AlertTests.attr("keymap-down", "pa----P1:e", at: 6)))
        _ = host.press("cmd+e")
        try check(receivedKeys == [6, 7, 44] && !host.announcedKeyProblems.contains(hidden), "A disabled item took a key: \(receivedKeys)")
        host.apply([0] + AlertTests.attr("enabled", "true", at: 6))
        _ = host.press("cmd+e")
        try check(receivedKeys == [6, 7, 44, 6] && host.announcedKeyProblems.contains(hidden),
                  "No word of a shortcut under an item that was enabled: \(receivedKeys), \(host.announcedKeyProblems)")

        let native = try require(host.menuMirror.item(host.node(7)), "Missing declared command.")
        native.keyEquivalent = ""
        try check(host.menuMirror.dump().contains { $0.contains("(item \"Second Command\")") }
                      && host.menuMirror.lostKeys { _, _ in true } == ["macOS removed the key \"cmd+j\" from the menu item \"Second Command\", so choose another key"],
                  "A key that macOS cleared is still in the dump, or was not reported.")
        guard case .delivered(false) = host.press("cmd+j") else {
            throw CheckFailure(message: "A press ran a command whose key macOS cleared.", file: #filePath, line: #line)
        }
    }

    private static func standardItem(_ menu: String, _ title: String) throws -> NSMenuItem {
        let bar = try require(Menus.standard?.bar, "Missing the menu bar.")
        let submenu = menu == "app" ? bar.items.first?.submenu : bar.item(withTitle: menu)?.submenu
        return try require(submenu?.item(withTitle: title), "Missing \(title).")
    }

    private static func commandKey(_ letter: String, code: UInt16, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: letter,
                                     charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code),
                    "Could not create Command-\(letter).")
    }

    /// In a development session the app's own Command-R wins, and Reload has
    /// the key when the app does not use it.
    private static func verifyDevelopmentKey() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: .inPlace))
        let reload = try standardItem("View", "Reload")
        let reloaded = MenuAction()
        reload.action = #selector(MenuAction.run(_:))
        reload.target = reloaded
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
        }
        host.start()
        host.apply(commandBatch(AlertTests.elem("ui-shortcut", 1, in: 0),
                                AlertTests.attr("keymap-down", "pa----P1:r", at: 1),
                                listenForKey(at: 1, handler: 11, document: true)))
        app.sendEvent(try commandKey("r", code: 15, in: window))
        try check(receivedKeys == [11] && reloaded.received.isEmpty, "Reload took Command-R from the app's shortcut.")
        host.apply(commandBatch(AlertTests.elem("ui-menu-bar", 4, in: 0), AlertTests.elem("ui-menu", 5, in: 4),
                                AlertTests.attr("title", "Commands", at: 5), AlertTests.elem("ui-menu-item", 6, in: 5),
                                AlertTests.attr("keymap-down", "pa----P1:r", at: 6),
                                listen(at: 6, handler: 22, event: "select", kind: 0, policies: 0)))
        app.sendEvent(try commandKey("r", code: 15, in: window))
        try check(receivedKeys == [11, 22] && reloaded.received.isEmpty, "Reload took Command-R from the app's menu item.")
        try check(reload.keyEquivalent.isEmpty && host.menuMirror.item(host.node(6))?.keyEquivalent == "r",
                  "AppKit took the key from the app's menu item.")
        try check(host.keyProblems.isEmpty, "Reload counts as a standard item: \(host.keyProblems)")
        host.apply([0] + AlertTests.remove(4) + AlertTests.remove(1))
        try check(reload.keyEquivalent == "r", "Reload did not take its key back.")
        app.sendEvent(try commandKey("r", code: 15, in: window))
        try check(receivedKeys == [11, 22] && reloaded.received == [reload], "Command-R does not reload an app that has no use for it.")
    }

    /// AppKit's own answer for each kind of window, and the same one here.
    /// AppKit does not hide this process, which has no Dock icon, and does not
    /// offer it full screen by default, so the ordinary window asks for that.
    private static func verifyAvailability() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        let items = [try standardItem("app", "Hide \(Menus.appName)"), try standardItem("app", "Quit \(Menus.appName)"),
                     try standardItem("File", "Close Window"), try standardItem("Window", "Minimize"),
                     try standardItem("View", "Enter Full Screen")]
        let kinds: [(String, NSWindow.StyleMask, [Bool])] = [
            ("an ordinary window", [.titled, .closable, .miniaturizable, .resizable], [true, true, true, true, true]),
            ("a window of a fixed size", [.titled, .closable, .miniaturizable], [true, true, true, true, false]),
            ("a sheet", [.titled], [true, true, false, false, false]),
        ]
        for (name, style, expected) in kinds {
            let window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: style,
                                    backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            if style.contains(.resizable) { window.collectionBehavior = .fullScreenPrimary }
            app.editingWindow = window
            for item in items { item.menu?.update() }
            let native = items.map(\.isEnabled)
            app.editingWindow = nil
            let found = items.map { Menus.isAvailable($0, in: window) }
            // This process is never in front, so AppKit refuses Hide.
            try check(native == [false] + expected.dropFirst() && found == expected, "For \(name) AppKit enables \(native), and the host finds \(found).")
        }
    }

    /// On a Mac with a Globe key, AppKit gives Enter Full Screen Globe-F, and Control-Command-F
    /// to a hidden item beside it. F alone belongs to the app, and so does an arrow, whose events
    /// always say that Globe is held.
    private static func verifyGlobeKeys() throws {
        final class Chosen: MenuCommands {
            var items: [NSMenuItem] = []
            func isAvailable(_ item: NSMenuItem) -> Bool { item.action == #selector(NSWindow.toggleFullScreen(_:)) }
            func perform(_ item: NSMenuItem) -> Bool { items.append(item); return true }
        }
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        let bar = try require(app.mainMenu, "Missing the menu bar."), view = try require(bar.item(withTitle: "View")?.submenu, "Missing View.")
        let globe = try require(view.item(withTitle: "Enter Full Screen"), "Missing Enter Full Screen.")
        let hidden = NSMenuItem(title: globe.title, action: globe.action, keyEquivalent: "f")
        globe.keyEquivalentModifierMask = .function
        hidden.keyEquivalentModifierMask = [.control, .command]
        (hidden.isHidden, hidden.allowsKeyEquivalentWhenHidden) = (true, true)
        view.addItem(hidden)
        let arrow = "\u{F702}", tile = NSMenuItem(title: "Tile", action: globe.action, keyEquivalent: arrow)
        tile.keyEquivalentModifierMask = [.function, .control]
        view.addItem(tile)
        try check(globe.keyEquivalentModifierMask == .function && tile.keyEquivalentModifierMask == [.function, .control], "AppKit did not keep the Globe key of its own commands.")
        for (key, code, modifiers, items): (String, UInt16, NSEvent.ModifierFlags, [NSMenuItem]) in
            [("f", 3, [], []), ("f", 3, .command, []), ("f", 3, .function, [globe]), ("f", 3, [.control, .command], [hidden]),
             (arrow, 123, [.control, .function, .numericPad], [])] {
            let made = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                                                    keyCode: code), "Could not create a key event.")
            // As the keyboard's event, which AppKit reads more closely.
            let source = try require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true), "Could not make a system event.")
            source.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
            let native = try require(NSEvent(cgEvent: source), "Could not make a key event of a system event.")
            for (event, isCurrent) in [(made, false), (native, true)] {
                app.testCurrentEvent = isCurrent ? event : nil
                let chosen = Chosen()
                let isTaken = Menus.performKeyEquivalent(event, in: bar, using: chosen)
                try check(chosen.items == items && isTaken == !items.isEmpty,
                          "Key \(code) with modifiers \(modifiers.rawValue), current \(isCurrent), chose \(chosen.items), not \(items).")
            }
            app.testCurrentEvent = nil
        }

        let window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.titled, .resizable],
                                backing: .buffered, defer: false)
        window.collectionBehavior = .fullScreenPrimary
        let host = HostSplitTests.makeHost(window: window)
        defer { host.stop(); window.close() }
        for (id, map) in [(UInt32(1), "pa-----1:f"), (2, "paC---P1:f")] {
            host.apply([0] + AlertTests.elem("ui-shortcut", id, in: 0) + AlertTests.attr("keymap-down", map, at: id)
                       + listenForKey(at: id, handler: id, document: true))
        }
        try check(host.keyProblems == ["the shortcut \"ctrl+cmd+f\" runs the standard menu item \"Enter Full Screen\", so choose another key"],
                  "The app hears of these keys: \(host.keyProblems)")
    }

    /// An app is told of each key that it cannot have, until it chooses another.
    private static func verifyStandardKeys() throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        let window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        let host = HostSplitTests.makeHost(window: window)
        defer { host.stop(); window.close() }
        func shortcut(_ id: UInt32, _ map: String) -> [UInt8] {
            AlertTests.elem("ui-shortcut", id, in: 0) + AlertTests.attr("keymap-down", map, at: id)
                + listenForKey(at: id, handler: id, document: true)
        }
        func expect(_ problems: [String], _ what: String) throws {
            try check(host.keyProblems == problems, "\(what): \(host.keyProblems)")
        }
        func press(_ name: String, _ modifiers: NSEvent.ModifierFlags) throws -> Host.KeyDelivery {
            let flags = Menus.keyFlags(modifiers), key = Keymap.specKey(name, flags: flags)
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, characters: key.characters,
                                                     charactersIgnoringModifiers: key.ignoringModifiers, isARepeat: false,
                                                     keyCode: key.keyCode ?? .max), "Could not create a key event.")
            return host.routeKey(event, name: key.name, code: key.code, flags: flags, in: host.primaryWindow, from: window,
                                 modal: false, menu: NSApp.mainMenu, using: SpecMenuCommands(window: window))
        }
        let hide = "the shortcut \"cmd+h\" runs the standard menu item \(Host.quote("Hide \(Menus.appName)")), so choose another key"
        host.apply([0] + shortcut(1, "pa----P1:h"))
        try expect([hide], "A shortcut with the key of Hide")
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:j", at: 1))
        try expect([], "The same shortcut with another key")
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:h", at: 1))
        try expect([hide], "The first key again")
        app.refusesHide = true
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:j", at: 1))
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:h", at: 1))
        app.refusesHide = false
        try expect([hide], "The key of Hide, given while the app is not in front")
        host.apply([0] + AlertTests.remove(1))
        try expect([], "The removed shortcut")

        // This window has a fixed size and no toolbar, so neither command is there.
        host.apply([0] + shortcut(2, "paC---P1:f") + shortcut(3, "pa-A--P1:t"))
        try expect([], "Shortcuts with the keys of Enter Full Screen and Show Toolbar")

        // The command comes with the toolbar, and nothing asks about the shortcut until its key is pressed.
        let toolbarKey = "the shortcut \"opt+cmd+t\" runs the standard menu item \"Hide Toolbar\", so choose another key"
        host.apply([0] + AlertTests.elem("ui-toolbar", 4, in: 0))
        try check(!host.announcedKeyProblems.contains(toolbarKey), "The toolbar's command was reported before its key was pressed.")
        try check(try press("t", [.command, .option]) == .menu && host.announcedKeyProblems.contains(toolbarKey),
                  "No word of a shortcut under the command of a new toolbar: \(host.announcedKeyProblems)")
        host.apply([0] + AlertTests.remove(3))
        host.apply([0] + shortcut(3, "pa-A--P1:t"))
        try expect(["the shortcut \"opt+cmd+t\" runs the standard menu item \"Hide Toolbar\", so choose another key"],
                   "A shortcut with the key of the toolbar's command")
        host.apply([0] + AlertTests.remove(3))

        // AppKit takes the key from a menu item though the standard command is not there.
        host.apply(commandBatch(AlertTests.elem("ui-menu-bar", 5, in: 0), AlertTests.elem("ui-menu", 6, in: 5),
                                AlertTests.attr("title", "Commands", at: 6), AlertTests.elem("ui-menu-item", 7, in: 6),
                                AlertTests.attr("title", "Find", at: 7), AlertTests.attr("keymap-down", "paC---P1:f", at: 7)))
        try expect(["macOS removed the key \"ctrl+cmd+f\" from the menu item \"Find\", so choose another key"],
                   "A menu item with the key of Enter Full Screen")
        host.apply([0] + AlertTests.attr("keymap-down", "pa----P1:j", at: 7))
        try expect([], "The menu item with another key")

        host.apply(commandBatch(AlertTests.elem("ui-menu-item", 8, in: 6), AlertTests.attr("title", "Next", at: 8),
                                AlertTests.attr("keymap-down", "pa----P1:k", at: 8)))
        func keys() throws -> [String] {
            let menu = try require(NSApp.mainMenu?.item(withTitle: "Commands")?.submenu, "Missing the Commands menu.")
            return menu.items.map(\.keyEquivalent)
        }
        host.apply(commandBatch(AlertTests.attr("keymap-down", "pa----P1:k", at: 7),
                                AlertTests.attr("keymap-down", "pa----P1:j", at: 8)))
        try check(try keys() == ["k", "j"], "Two items did not swap their keys in one batch: \(try keys())")
        try expect([], "Two items that swapped keys")

        // A menu item can come to have the key of a shortcut, and let go of it.
        host.apply([0] + shortcut(9, "pa----P1:u") + shortcut(10, "pa----P1:y"))
        func shadowed(_ expected: [String], _ what: String) throws {
            let found = host.shadowedShortcuts.sorted { $0.key < $1.key }.map(\.value)
            try check(found == expected.map { "The document shortcut \($0)" }, "\(what): \(found)")
        }
        try shadowed([], "Shortcuts with keys of their own")
        host.apply(commandBatch(AlertTests.attr("keymap-down", "pa----P1:u", at: 7)))
        try shadowed(["\"cmd+u\" is shadowed by the menu item \"Find\""], "A menu item that took the key of a shortcut")
        host.apply(commandBatch(AlertTests.elem("ui-menu-item", 11, in: 6), AlertTests.attr("title", "Again", at: 11),
                                AlertTests.attr("keymap-down", "pa----P1:y", at: 11)))
        try shadowed(["\"cmd+u\" is shadowed by the menu item \"Find\"", "\"cmd+y\" is shadowed by the menu item \"Again\""],
                     "A new menu item with the key of a shortcut")
        host.apply(commandBatch(AlertTests.remove(11)))
        try shadowed(["\"cmd+u\" is shadowed by the menu item \"Find\""], "The second menu item left")
        host.apply(commandBatch(AlertTests.attr("keymap-down", "pa----P1:k", at: 7)))
        try shadowed([], "The first menu item with another key")

        try check(!window.isVisible, "The test showed its window.")
    }

    /// One press looks through the menu bar once.
    private static func verifyOneSearch(development: Bool) throws {
        _ = try require(MenuEditingApplication.shared as? MenuEditingApplication, "Missing test application.")
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: development ? .inPlace : nil))
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let menu = CountedMenu()
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: host.primaryWindow.window.windowNumber, context: nil,
                                                 characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
                                                 isARepeat: false, keyCode: 125), "Could not create an arrow key.")
        _ = host.dispatchKey(event, name: "ArrowDown", code: "ArrowDown", flags: 0, target: nil, inText: false,
                             in: host.primaryWindow, modal: false, menu: menu, using: AppKitMenuCommands())
        try check(menu.updates == 1, "One arrow key updated the menu bar \(menu.updates) times\(development ? " in a development session" : "").")
    }

    /// A key that the person chose for a menu item is not a fault of the app.
    private static func verifyUserKeys() throws {
        UserDefaults.standard.setVolatileDomain(["NSUserKeyEquivalents": ["Mine": "@k", "Taken": "@y", "Hide \(Menus.appName)": "@j"]],
                                                forName: UserDefaults.argumentDomain)
        _ = NSApplication.shared
        for (follows, key, hide) in [(true, "k", "j"), (false, "n", "h")] {
            NSMenuItem.usesUserKeyEquivalents = follows
            // An item takes the person's key only when it joins a menu.
            let menu = NSMenu(title: "Keys")
            let item = menu.addItem(withTitle: "Mine", action: nil, keyEquivalent: "n")
            let standard = menu.addItem(withTitle: "Hide \(Menus.appName)", action: nil, keyEquivalent: "h")
            try check(item.keyEquivalent == key && standard.keyEquivalent == hide,
                      "AppKit gave \(item.keyEquivalent) and \(standard.keyEquivalent), so the reason for this rule changed.")
        }
        NSMenuItem.usesUserKeyEquivalents = true
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        try AlertTests.withHost { host in
            host.apply(commandBatch(AlertTests.elem("ui-menu-bar", 1, in: 0), AlertTests.elem("ui-menu", 2, in: 1)))
            for (id, title, key) in [(3 as UInt32, "Mine", "n"), (4, "Taken", "h"), (5, "Free", "j")] {
                host.apply(commandBatch(AlertTests.elem("ui-menu-item", id, in: 2), AlertTests.attr("title", title, at: id),
                                        AlertTests.attr("keymap-down", "pa----P1:\(key)", at: id)))
            }
            try check(host.keyProblems.isEmpty, "The person's own keys were reported as the app's fault: \(host.keyProblems)")
        }
    }

    /// Each command finds its target from the spec's window, and only those
    /// that edit in it run.
    private static func verifySpecCommands() throws {
        _ = NSApplication.shared
        Menus.buildStandardBar(delegate: AppDelegate(spec: nil, reloadMode: nil))
        let window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        text.allowsUndo = true
        window.contentView?.addSubview(text)
        try check(window.makeFirstResponder(text), "Could not focus the text.")

        func run(_ item: NSMenuItem, refuses: Bool) throws {
            let commands = SpecMenuCommands(window: window)
            try check(commands.isAvailable(item), "\(item.title) is not available.")
            try check(commands.perform(item) && (commands.refused === item) == refuses,
                      "\(item.title) was \(refuses ? "run" : "refused").")
        }
        func isAvailable(_ item: NSMenuItem) -> Bool { SpecMenuCommands(window: window).isAvailable(item) }

        let undo = try standardItem("Edit", "Undo"), redo = try standardItem("Edit", "Redo")
        let copy = try standardItem("Edit", "Copy"), all = try standardItem("Edit", "Select All")
        try check(!isAvailable(undo) && !isAvailable(redo) && !isAvailable(copy), "An empty text can undo, redo or copy.")
        text.insertText("Draft", replacementRange: NSRange(location: 0, length: 0))
        text.breakUndoCoalescing()
        try check(Menus.target(of: all, in: window) === text && Menus.target(of: copy, in: window) === text,
                  "An Edit command did not find the focused text.")
        try run(all, refuses: false)
        try check(text.selectedRange() == NSRange(location: 0, length: 5), "Select All selected \(text.selectedRange()).")
        let clipboard = NSPasteboard.general.changeCount
        try run(copy, refuses: true)
        try check(NSPasteboard.general.changeCount == clipboard, "A spec's Copy changed the person's clipboard.")
        try run(undo, refuses: false)
        try check(text.string.isEmpty && !isAvailable(undo), "Undo left \(text.string).")
        try run(redo, refuses: false)
        try check(text.string == "Draft" && !isAvailable(redo), "Redo gave \(text.string).")

        let hide = try standardItem("app", "Hide \(Menus.appName)"), minimize = try standardItem("Window", "Minimize")
        try check(Menus.target(of: hide, in: window) === NSApp && Menus.target(of: minimize, in: window) === window,
                  "Hide or Minimize found another target.")
        try run(minimize, refuses: true)
        try check(!window.isMiniaturized, "A spec put the window in the Dock.")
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
        @objc func terminate(_ sender: NSMenuItem) { received.append(sender) }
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
        try check(view.items.map(\.title) == reloadTitles + ["Show Toolbar", "Show Sidebar", "Show Inspector", "Enter Full Screen"], "wrong View menu items")
        for title in ["Show Sidebar", "Show Inspector"] {
            let item = try require(view.item(withTitle: title), "missing \(title)")
            try check(item.isHidden && item.keyEquivalent.isEmpty, "\(title) is there without a pane.")
        }
        let toolbar = try require(view.item(withTitle: "Show Toolbar"), "missing Show Toolbar")
        try check(toolbar.action == #selector(NSWindow.toggleToolbarShown(_:))
                  && toolbar.keyEquivalent == "t" && toolbar.keyEquivalentModifierMask == [.command, .option],
                  "wrong Show Toolbar action or shortcut")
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

        // The key finds the item also in the menu bar of an app without a Dock icon, which nobody sees.
        editor.pasteboard.clearContents()
        let key = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                               windowNumber: 0, context: nil, characters: "c", charactersIgnoringModifiers: "c",
                                               isARepeat: false, keyCode: 8), "no key event")
        try check(app.mainMenu?.performKeyEquivalent(with: key) == true && editor.pasteboard.string(forType: .string) == "Swift",
                  "Command-C did not reach Copy")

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

@MainActor
private final class CountedMenu: NSMenu {
    nonisolated(unsafe) private(set) var updates = 0
    override func update() {
        updates += 1
        super.update()
    }
}

/// Gives AppKit a key window for responder lookup without ordering it onscreen.
private final class MenuEditingApplication: NSApplication {
    var editingWindow: NSWindow?
    override var keyWindow: NSWindow? { editingWindow }
    override var mainWindow: NSWindow? { editingWindow }
    var testCurrentEvent: NSEvent?
    override var currentEvent: NSEvent? { testCurrentEvent ?? super.currentEvent }

    /// AppKit's answer about Hide while the app is hidden or behind another.
    var refusesHide = false
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        refusesHide && item.action == #selector(NSApplication.hide(_:)) ? false : super.validateMenuItem(item)
    }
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
    let pasteboard = Clipboard.ownBoard()

    override func copy(_ sender: Any?) {
        let types = writablePasteboardTypes
        pasteboard.declareTypes(types, owner: nil)
        _ = writeSelection(to: pasteboard, types: types)
    }

    override func paste(_ sender: Any?) {
        _ = readSelection(from: pasteboard)
    }
}
