import AppKit

@MainActor
enum KeyDispatchModelTests {
    static let model = "key_dispatch"

    private static let chords: [(name: String, modifier: NSEvent.ModifierFlags)] = [
        ("n", .command), ("q", .command), (" ", []), ("Escape", []),
    ]

    @MainActor private struct Binding {
        let node: Int
        let chord: Int
        let prevent: Bool

        var state: ItfValue {
            .record(["node": .int(node), "chord": .int(chord), "prevent": .bool(prevent)])
        }

        var keymap: String {
            let key = chords[chord].name
            let modifiers = chords[chord].modifier.isEmpty ? "-----" : "----P"
            return "\(prevent ? "p" : "k")a\(modifiers)\(key.utf8.count):\(key)"
        }
    }

    @MainActor private final class Actions: NSObject {
        var received: [Int] = []

        @objc func run(_ item: NSMenuItem) {
            if let chord = item.representedObject as? Int { received.append(chord) }
        }
    }

    @MainActor private final class BlockableWindow: NSWindow {
        var blockingSheet: NSWindow?
        override var attachedSheet: NSWindow? { blockingSheet ?? super.attachedSheet }
    }

    @MainActor private final class Replay {
        let primary: BlockableWindow
        let host: Host
        let foreign: NSWindow
        let menu = HostMenuBar()
        let actions = Actions()
        let elements = (0..<3).map { _ in Node(.element("ui-vstack")) }
        let shortcuts = (0..<3).map { _ in Node(.element("ui-shortcut")) }
        let items: [NSMenuItem]
        var keys: [Int: Binding] = [:]
        var document: [Binding] = []
        var focused = 0
        var inText = false
        var surface = 0
        var chord = -1
        var down = false
        var driven = false
        var engineReceipts: [QueuedEvent] = []
        var delivery: Host.KeyDelivery?

        init() {
            _ = NSApplication.shared
            primary = BlockableWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            foreign = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            foreign.isReleasedWhenClosed = false
            host = HostSplitTests.makeHost(window: primary)
            for (id, element) in elements.enumerated() {
                element.id = UInt32(id + 1)
                element.parent = id == elements.count - 1 ? host.root : elements[id + 1]
                shortcuts[id].id = UInt32(id + 4)
            }
            items = chords.enumerated().map { id, chord in
                let key = Keymap.specKey(chord.name, flags: Menus.keyFlags(chord.modifier)).ignoringModifiers
                let item = id == 1
                    ? NSMenuItem(title: "Quit", action: #selector(Actions.run(_:)), keyEquivalent: key)
                    : AppMenuItem(title: chord.name, action: #selector(Actions.run(_:)), keyEquivalent: key)
                item.keyEquivalentModifierMask = chord.modifier
                item.representedObject = id
                return item
            }
            menu.autoenablesItems = false
            let submenu = NSMenu(title: "Commands")
            submenu.autoenablesItems = false
            let header = NSMenuItem(title: "Commands", action: nil, keyEquivalent: "")
            header.submenu = submenu
            menu.addItem(header)
            for item in items {
                item.target = actions
                submenu.addItem(item)
            }
        }

        func close() {
            primary.blockingSheet = nil
            host.stop()
            primary.close()
            foreign.close()
        }

        func clearOutput() {
            chord = -1
            down = false
            driven = false
            engineReceipts = []
            actions.received = []
            delivery = nil
        }

        func setKeymap(_ binding: Binding) {
            keys[binding.node] = binding
            attach(binding, to: elements[binding.node], document: false)
        }

        func listen(_ binding: Binding) {
            document.append(binding)
            let shortcut = shortcuts[binding.node]
            attach(binding, to: shortcut, document: true)
            host.documentKeys.append(shortcut)
        }

        private func attach(_ binding: Binding, to node: Node, document: Bool) {
            for direction in ["down", "up"] {
                node.attrs["keymap-" + direction] = binding.keymap
                node.listeners["key" + direction] = (UInt32(binding.node), 4, document ? 16 : 0)
            }
        }

        func forget(_ id: Int) {
            keys.removeValue(forKey: id)
            elements[id].listeners.removeAll()
            document.removeAll { $0.node == id }
            host.forget(shortcuts[id])
        }

        func focus(_ node: Int, inText: Bool, surface: Int) {
            self.focused = node
            self.inText = inText
            self.surface = surface
            primary.blockingSheet = surface == 3 ? foreign : nil
        }

        func setEnabled(_ chord: Int, active: Bool, hidden: Bool) {
            items[chord].isEnabled = active
            items[chord].isHidden = hidden
        }

        func performKey(_ chord: Int, down: Bool = true, driven: Bool = false) throws {
            self.chord = chord
            self.down = down
            self.driven = driven
            let key = chords[chord]
            let event = try KeyDispatchModelTests.event(key.name, key.modifier, down: down,
                                                        window: surface == 2 ? foreign : primary)
            host.turnQueue.beginApply()
            if surface >= 2 {
                delivery = host.key(event, menu: menu) === event ? .appKit : .prevented
            } else {
                let owner = host.primaryWindow
                let code = Keymap.keyCode(event.keyCode)
                let flags = Menus.keyFlags(key.modifier)
                owner.responderShortcut = nil
                delivery = host.dispatchKey(event, name: key.name, code: code, flags: flags, target: elements[focused],
                                            inText: inText, in: owner, modal: surface == 1,
                                            menu: menu, driven: driven) {
                    // These synthetic targets leave key-downs unhandled
                    // except for a text view typing Space.
                    guard down, !(inText && key.name == " ") else { return }
                    owner.responderShortcut = ResponderShortcut(event, name: key.name, code: code,
                                                                flags: flags, inText: inText)
                }
                if owner.hearAfterResponder(event) { delivery = .prevented }
            }
            host.turnQueue.endApply()
            while let receipt = host.turnQueue.drain() { engineReceipts.append(receipt) }
        }

        var receipts: [ItfValue] {
            let engine = engineReceipts.map { event in
                .record(["phase": .text(event.node <= 3 ? "element" : "document"), "id": .int(Int(event.handler))]) as ItfValue
            }
            return engine + actions.received.map { .record(["phase": .text("menu"), "id": .int($0)]) }
        }

        var state: ItfValue {
            let maps = Dictionary(uniqueKeysWithValues: keys.map { (ItfValue.int($0.key), $0.value.state) })
            let menuState: [ItfValue] = items.map { .record(["enabled": .bool($0.isEnabled), "hidden": .bool($0.isHidden)]) }
            return .record(["state": .record([
                "elements": .map(maps), "document": .list(document.map(\.state)), "menu": .list(menuState),
                "focused": .int(focused), "inText": .bool(inText), "surface": .int(surface),
                "chord": .int(chord), "down": .bool(down), "driven": .bool(driven), "received": .list(receipts),
                "prevented": .bool(delivery == .prevented), "taken": .bool(delivery == .menu),
                "appKit": .bool(delivery == .appKit),
            ])])
        }

        func perform(_ step: ItfTrace.State) throws {
            func number(_ name: String) throws -> Int {
                try require(step.picks[name]?.int, "Missing \(name) in \(step.action).")
            }
            func boolean(_ name: String) throws -> Bool {
                guard case .bool(let value) = step.picks[name] else { throw ItfProblem("Missing \(name) in \(step.action).") }
                return value
            }
            func binding() throws -> Binding {
                try Binding(node: number("node"), chord: number("chord"), prevent: boolean("prevent"))
            }
            clearOutput()
            switch step.action {
            case "init": break
            case "key": try performKey(number("chord"), down: boolean("down"))
            case "press": try performKey(number("chord"), driven: true)
            case "setKeymap": try setKeymap(binding())
            case "listen": try listen(binding())
            case "forget": try forget(number("node"))
            case "focus": try focus(number("node"), inText: boolean("inText"), surface: number("surface"))
            case "setEnabled": try setEnabled(number("chord"), active: boolean("active"), hidden: boolean("hidden"))
            default: throw ItfProblem("Unknown key dispatch action \(step.action).")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Replay()
        defer { run.close() }
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state, stopped: true).description))
                try run.perform(step)
                try check(run.state == step.values, "State differs after \(step.action).")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: run.state)
            }
        }
        return trace.states.count - 1
    }

    private static func event(_ name: String, _ modifiers: NSEvent.ModifierFlags = [], down: Bool = true,
                              window: NSWindow? = nil) throws -> NSEvent {
        let key = Keymap.specKey(name, flags: Menus.keyFlags(modifiers))
        return try require(NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: modifiers,
                                            timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                                            characters: key.characters, charactersIgnoringModifiers: key.ignoringModifiers,
                                            isARepeat: false, keyCode: key.keyCode ?? UInt16.max), "Could not create key event.")
    }

    private static func withReplay(_ body: (Replay) throws -> Void) throws {
        let run = Replay()
        defer { run.close() }
        try body(run)
    }

    static let cases: [Case] = [
        Case("KeyDispatchModelTests.shortcutShadowedByMenuItemTest") {
            try withReplay { run in
                run.listen(Binding(node: 0, chord: 0, prevent: true))
                try run.performKey(0)
                try check(run.delivery == .menu && run.actions.received == [0] && run.engineReceipts.isEmpty,
                          "The menu and document shortcut both heard Command-N.")
                let shadow = Menus.shadowingItem(in: run.menu, entries: Keymap(run.document[0].keymap).entries)
                try check(shadow?.0 === run.items[0], "A Primary chord did not report its matching menu item.")
            }
        },
        Case("KeyDispatchModelTests.disabledItemLetsShortcutHearTest") {
            try withReplay { run in
                run.listen(Binding(node: 0, chord: 0, prevent: true))
                for (active, hidden) in [(false, false), (true, true)] {
                    run.clearOutput()
                    run.setEnabled(0, active: active, hidden: hidden)
                    try run.performKey(0)
                    try check(run.delivery == .prevented && run.actions.received.isEmpty && run.engineReceipts.count == 1,
                              "An unavailable menu item shadowed the shortcut.")
                }
            }
        },
        Case("KeyDispatchModelTests.focusedKeymapBeatsMenuItemTest") {
            try withReplay { run in
                run.setKeymap(Binding(node: 1, chord: 0, prevent: true))
                run.setKeymap(Binding(node: 0, chord: 0, prevent: true))
                try run.performKey(0)
                try check(run.delivery == .prevented && run.actions.received.isEmpty && run.engineReceipts.map(\.node) == [1],
                          "The nearest Primary keymap was not the only receiver.")
                try check(run.engineReceipts.first?.payload.first == 8, "The event did not carry Command.")
            }
        },
        Case("KeyDispatchModelTests.unclaimedEscapeReachesShortcutTest") {
            try withReplay { run in
                run.focus(0, inText: false, surface: 1)
                run.listen(Binding(node: 1, chord: 3, prevent: true))
                try run.performKey(3, driven: true)
                try check(run.delivery == .prevented && run.engineReceipts.map(\.handler) == [1],
                          "An unclaimed Escape missed its document shortcut.")
                run.clearOutput()
                try run.performKey(3, down: false)
                try check(run.delivery == .appKit && run.receipts.isEmpty, "Escape key-up repeated the shortcut.")
                run.focus(0, inText: true, surface: 0)
                run.listen(Binding(node: 2, chord: 2, prevent: true))
                run.clearOutput()
                try run.performKey(2)
                try check(run.delivery == .appKit && run.receipts.isEmpty, "A document shortcut took typed Space.")
            }
        },
        Case("KeyDispatchModelTests.spaceInTextFieldIsTypedTest") {
            try withReplay { run in
                let previous = NSApp.mainMenu
                NSApp.mainMenu = run.menu
                defer { NSApp.mainMenu = previous }
                let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 40, height: 30))
                run.primary.contentView?.addSubview(editor)
                try check(run.primary.makeFirstResponder(editor), "The test could not focus the editor.")
                guard case .delivered(false) = run.host.press(" ") else {
                    throw ItfProblem("The editor's Space was prevented.")
                }
                try check(editor.string == " " && run.actions.received.isEmpty,
                          "Space ran a menu item instead of typing.")
            }
        },
        Case("KeyDispatchModelTests.keptDefaultReachesAppKitTest") {
            try withReplay { run in
                let previous = NSApp.mainMenu
                NSApp.mainMenu = run.menu
                defer { NSApp.mainMenu = previous }
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 40, height: 30))
                run.primary.contentView?.addSubview(view)
                try check(run.primary.makeFirstResponder(view), "The test could not focus the editor.")
                run.host.byView[ObjectIdentifier(view)] = run.elements[0]
                run.setKeymap(Binding(node: 0, chord: 0, prevent: false))
                run.listen(Binding(node: 0, chord: 0, prevent: true))
                let key = try event("n", .command, window: run.primary)
                run.host.turnQueue.beginApply()
                let passed = run.host.key(key)
                run.host.turnQueue.endApply()
                try check(passed === key && run.host.turnQueue.queued.map(\.node) == [1],
                          "The keep-default handler did not pass the original event onward.")
                try check(!run.menu.performKeyEquivalent(with: key) && run.actions.received.isEmpty,
                          "AppKit's menu pass handled the kept-default event again.")
            }
        },
        Case("KeyDispatchModelTests.pressSkipsQuitTest") {
            try withReplay { run in
                let previous = NSApp.mainMenu
                NSApp.mainMenu = run.menu
                defer { NSApp.mainMenu = previous }
                guard case .delivered(false) = run.host.press("cmd+q") else { throw ItfProblem("Could not press Command-Q.") }
                guard case .delivered(false) = run.host.press("cmd+n") else { throw ItfProblem("Could not press Command-N.") }
                try check(run.actions.received == [0], "A driven press ran Quit or missed the app command.")
            }
        },
        Case("KeyDispatchModelTests.systemPanelPassesThroughUntouchedTest") {
            try withReplay { run in
                run.listen(Binding(node: 0, chord: 1, prevent: true))
                for panel in [NSAlert().window, NSOpenPanel(), NSSavePanel(), NSColorPanel.shared, run.foreign] {
                    let key = try event("q", .command, window: panel)
                    try check(run.host.key(key, menu: run.menu) === key, "A foreign panel lost its key.")
                }
                let noWindow = try event("q", .command)
                try check(run.host.key(noWindow, menu: run.menu) === noWindow, "A windowless event changed.")
                run.focus(0, inText: false, surface: 3)
                try run.performKey(1)
                try check(run.delivery == .appKit && run.receipts.isEmpty, "The blocked window heard a key.")
            }
        },
        Case("KeyDispatchModelTests.sheetCancelBypassesMenuBarTest") {
            try withReplay { run in
                let sheet = Node(.element("ui-sheet"))
                sheet.parent = run.host.root
                run.host.mountSheet(sheet)
                let owner = try require(sheet.sheetWindow, "Sheet was not registered.")
                for (name, mods) in [("Enter", NSEvent.ModifierFlags()), ("Escape", []), (".", .command)] {
                    let key = try event(name, mods, window: owner.window)
                    let item = AppMenuItem(title: name, action: #selector(Actions.run(_:)),
                                           keyEquivalent: key.charactersIgnoringModifiers ?? "")
                    item.keyEquivalentModifierMask = mods
                    item.target = run.actions
                    item.representedObject = 42
                    run.menu.addItem(item)
                    try check(run.host.key(key, menu: run.menu) === key && run.actions.received.isEmpty,
                              "The menu took a sheet key from its responder chain.")
                }
            }
        },
        Case("KeyDispatchModelTests.seededWalk") {
            try withReplay { run in
                var seed: UInt64 = 107
                func pick(_ bound: UInt64) -> Int {
                    seed = seed &* 6364136223846793005 &+ 1
                    return Int((seed >> 32) % bound)
                }
                for _ in 0..<300 {
                    run.clearOutput()
                    let binding = Binding(node: pick(3), chord: pick(4), prevent: pick(2) == 0)
                    switch pick(6) {
                    case 0: run.setKeymap(binding)
                    case 1:
                        if !run.document.contains(where: { $0.node == binding.node }) { run.listen(binding) }
                    case 2: run.forget(binding.node)
                    case 3: run.focus(binding.node, inText: pick(2) == 0, surface: pick(4))
                    case 4: run.setEnabled(binding.chord, active: pick(2) == 0, hidden: pick(2) == 0)
                    default:
                        try run.performKey(binding.chord, down: pick(2) == 0, driven: pick(2) == 0)
                        try check(run.receipts.count <= 1, "A key ran multiple handlers.")
                        if run.surface >= 2 {
                            try check(run.receipts.isEmpty && run.delivery == .appKit, "A foreign or blocked surface heard a key.")
                        }
                    }
                }
            }
        },
    ]
}
