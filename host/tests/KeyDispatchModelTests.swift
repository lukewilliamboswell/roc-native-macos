import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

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
            received.append(item.tag)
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
        private let appBar = Node(.element("ui-menu-bar"))
        private let appMenu = Node(.element("ui-menu"))
        private let mirror: Menus.Mirror
        private var menuNodes: [Int: Node] = [:]
        private(set) var items: [Int: NSMenuItem] = [:]
        var keys: [Int: Binding] = [:]
        var document: [Binding] = []
        var focused = 0
        var inText = false
        var surface = 0
        var chord = -1
        var down = false
        var engineReceipts: [QueuedEvent] = []
        var delivery: Host.KeyDelivery?

        init() throws {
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
            menu.autoenablesItems = false
            let application = NSMenu(title: "Application")
            application.autoenablesItems = false
            let header = menu.addItem(withTitle: "Application", action: nil, keyEquivalent: "")
            header.submenu = application
            let quit = application.addItem(withTitle: "Quit", action: #selector(Actions.run(_:)), keyEquivalent: "q")
            quit.keyEquivalentModifierMask = .command
            quit.target = actions
            quit.tag = 1
            items[1] = quit
            let labels = Dictionary(uniqueKeysWithValues: [header, quit].map { (ObjectIdentifier($0), MenuBarDump.Label($0)) })
            let standard = Menus.StandardBar(bar: menu, slots: [:], items: labels)
            mirror = Menus.Mirror(standard: standard, blocked: { [weak primary] _ in primary?.attachedSheet != nil },
                                  dispatch: { [actions] node, type, payload in
                guard let id = node.id, type == "select", payload.isEmpty else { return false }
                actions.received.append(Int(id))
                return true
            })
            appMenu.attrs["title"] = "Commands"
            appBar.append(appMenu)
            mirror.mount(appBar)
            mirror.mount(appMenu)
            mirror.item(appMenu)?.submenu?.autoenablesItems = false
            for id in [0, 2, 3] { try insertItem(id, chord: id) }
        }

        func close() {
            primary.blockingSheet = nil
            mirror.retire()
            appBar.walk { $0.parent = nil }
            host.stop()
            primary.close()
            foreign.close()
        }

        func clearOutput() {
            chord = -1
            down = false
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
            host.documentKeys.mounted(shortcut, asksMenu: true)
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

        private static func equivalent(_ chord: Int) -> String {
            let key = chords[chord]
            return Keymap.specKey(key.name, flags: Menus.keyFlags(key.modifier)).ignoringModifiers
        }

        private static func keymap(_ chord: Int) -> String {
            let key = chords[chord]
            let modifiers = key.modifier.isEmpty ? "-----" : "----P"
            return "pa\(modifiers)\(key.name.utf8.count):\(key.name)"
        }

        func insertItem(_ id: Int, chord: Int) throws {
            let node = Node(.element("ui-menu-item"))
            node.id = UInt32(id)
            node.attrs = ["title": "Command \(id)", "keymap-down": Self.keymap(chord)]
            appMenu.append(node)
            mirror.mount(node)
            let item = try require(mirror.item(node), "Missing declared menu item.")
            item.tag = id
            items[id] = item
            menuNodes[id] = node
            mirror.rebuildMarked()
        }

        func removeItem(_ id: Int) throws {
            let node = try require(menuNodes.removeValue(forKey: id), "Missing removable app item.")
            mirror.mark(node.parent)
            node.detach()
            mirror.forget(node)
            items.removeValue(forKey: id)
            mirror.rebuildMarked()
        }

        func setItemAttr(_ id: Int, chord: Int, active: Bool, hidden: Bool) throws {
            let item = try require(items[id], "Missing native item for attributes.")
            if let node = menuNodes[id] {
                node.attrs["enabled"] = String(active)
                node.attrs["keymap-down"] = Self.keymap(chord)
                mirror.attribute(node, "enabled")
                mirror.attribute(node, "keymap-down")
            } else {
                item.isEnabled = active
            }
            item.isHidden = hidden
        }

        func performKey(_ chord: Int, down: Bool = true) throws {
            self.chord = chord
            self.down = down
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
                                            menu: menu, using: AppKitMenuCommands()) {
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
            let menuState: [ItfValue] = menu.items.flatMap { $0.submenu?.items ?? [] }.map { item in
                let chord = chords.indices.first { Self.equivalent($0) == item.keyEquivalent &&
                    chords[$0].modifier == item.keyEquivalentModifierMask }
                return .record(["id": .int(item.tag), "chord": .int(chord ?? -1),
                                "enabled": .bool(item.isEnabled), "hidden": .bool(item.isHidden)])
            }
            return .record(["state": .record([
                "elements": .map(maps), "document": .list(document.map(\.state)), "menu": .list(menuState),
                "focused": .int(focused), "inText": .bool(inText), "surface": .int(surface),
                "chord": .int(chord), "down": .bool(down), "received": .list(receipts),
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
            case "setKeymap": try setKeymap(binding())
            case "listen": try listen(binding())
            case "forget": try forget(number("node"))
            case "focus": try focus(number("node"), inText: boolean("inText"), surface: number("surface"))
            case "insertItem": try insertItem(number("id"), chord: number("chord"))
            case "removeItem": try removeItem(number("id"))
            case "setItemAttr": try setItemAttr(number("id"), chord: number("chord"),
                                                active: boolean("active"), hidden: boolean("hidden"))
            default: throw ItfProblem("Unknown key dispatch action \(step.action).")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = try Replay()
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
        let run = try Replay()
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
                let shadow = Menus.KeyedItems(in: run.menu).shadowing(Keymap(run.document[0].keymap).entries,
                                                                      window: run.primary)
                try check(shadow?.0 === run.items[0], "A Primary chord did not report its matching menu item.")
            }
        },
        Case("KeyDispatchModelTests.disabledItemLetsShortcutHearTest") {
            try withReplay { run in
                run.listen(Binding(node: 0, chord: 0, prevent: true))
                for (active, hidden) in [(false, false), (true, true)] {
                    run.clearOutput()
                    try run.setItemAttr(0, chord: 0, active: active, hidden: hidden)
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
                try run.performKey(3)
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
        Case("KeyDispatchModelTests.pressStopsAtSystemItemTest") {
            try withReplay { run in
                let previous = NSApp.mainMenu
                NSApp.mainMenu = run.menu
                defer { NSApp.mainMenu = previous }
                run.listen(Binding(node: 0, chord: 1, prevent: true))
                guard case .failed(let reason) = run.host.press("cmd+q"), reason.contains("menu item \"Quit\"") else {
                    throw ItfProblem("A press of Command-Q did not name the Quit item that a person would choose.")
                }
                guard case .delivered(true) = run.host.press("cmd+n") else { throw ItfProblem("Could not press Command-N.") }
                try check(run.actions.received == [0], "A press ran Quit or the shortcut behind it, or missed the app command.")
            }
        },
        Case("KeyDispatchModelTests.pressNeverOpensSystemPanelTest") {
            try withReplay { run in
                for (chord, name) in [("ctrl+cmd+Space", "Character Viewer"), ("cmd+ctrl+d", "Look Up")] {
                    guard case .failed(let reason) = run.host.press(chord), reason.contains(name) else {
                        throw ItfProblem("A press of \(chord) did not say that it opens \(name).")
                    }
                }
            }
        },
        Case("KeyDispatchModelTests.unclaimedCommandReachesTheViewTest") {
            try withReplay { run in
                final class Listener: NSView {
                    var heard: [String] = []
                    override var acceptsFirstResponder: Bool { true }
                    override func keyDown(with event: NSEvent) { heard.append("down") }
                    override func keyUp(with event: NSEvent) { heard.append("up") }
                    override func performKeyEquivalent(with event: NSEvent) -> Bool {
                        heard.append("equivalent")
                        return event.charactersIgnoringModifiers == "y"
                    }
                }
                let view = Listener(frame: NSRect(x: 0, y: 0, width: 40, height: 30))
                run.primary.contentView?.addSubview(view)
                try check(run.primary.makeFirstResponder(view), "The test could not focus the view.")
                for (chord, heard) in [("cmd+j", ["equivalent", "down"]), ("cmd+y", ["equivalent"]), ("j", ["down", "up"])] {
                    view.heard = []
                    guard case .delivered(false) = run.host.press(chord) else { throw ItfProblem("Could not press \(chord).") }
                    try check(view.heard == heard, "Press \(chord) reached the view as \(view.heard), expected \(heard).")
                }
            }
        },
        Case("KeyDispatchModelTests.firstEnabledItemRunsTest") {
            try withReplay { run in
                let previous = NSApp.mainMenu
                NSApp.mainMenu = run.menu
                defer { NSApp.mainMenu = previous }
                @MainActor func press(_ chord: String, _ id: Int) throws {
                    run.clearOutput()
                    guard case .delivered(true) = run.host.press(chord) else { throw ItfProblem("Could not press \(chord).") }
                    try check(run.actions.received == [id], "Press \(chord) dispatched \(run.actions.received), expected [\(id)].")
                }
                try run.insertItem(4, chord: 0)
                try run.insertItem(5, chord: 0)
                try press("cmd+n", 0)
                try run.setItemAttr(0, chord: 0, active: false, hidden: false)
                try press("cmd+n", 4)
                try run.removeItem(4)
                try press("cmd+n", 5)
                try run.setItemAttr(5, chord: 1, active: true, hidden: false)
                run.clearOutput()
                try run.performKey(1)
                try check(run.delivery == .menu && run.actions.received == [1],
                          "Quit, which comes first, did not get its own key.")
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
                    item.tag = 42
                    run.menu.addItem(item)
                    try check(run.host.key(key, menu: run.menu) === key && run.actions.received.isEmpty,
                              "The menu took a sheet key from its responder chain.")
                }
            }
        },
        Case("KeyDispatchModelTests.manyKeymapsOfOneChordChangeTogetherTest") {
            try withReplay { run in
                let keys = DocumentKeys(), owner = run.host.primaryWindow, size = 1024
                let nodes = (0..<size).map { _ in
                    let node = Node(.element("ui-shortcut"))
                    node.attrs["keymap-down"] = "pa----P1:u"
                    node.listeners["keydown"] = (1, 4, 16)
                    keys.mounted(node, asksMenu: true)
                    return node
                }
                keys.file { _ in owner }
                try check(keys.takeVisits() == Int64(size), "Mounting \(size) shortcuts of one chord went over others.")
                // The last ones first, so that the order of the writes does not help.
                for node in nodes.reversed() {
                    node.attrs["keymap-down"] = "ka----P1:u"
                    keys.changed(node, asksMenu: true)
                }
                keys.file { _ in owner }
                let visits = keys.takeVisits()
                try check(visits <= Int64(5 * size), "Changing \(size) keymaps of one chord went over \(visits) shortcuts.")
                var heard: [Node] = []
                let chords = Keymap.chords(hearing: "u", code: "KeyU", flags: 8, down: true)
                _ = owner.shortcuts.newest(of: chords) { order in
                    if let node = keys[order]?.node { heard.append(node) }
                    return false
                }
                try check(heard.map(ObjectIdentifier.init) == nodes.reversed().map(ObjectIdentifier.init),
                          "The changed shortcuts are not in the order in which they were mounted.")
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
                    let id = pick(7)
                    switch pick(8) {
                    case 0: run.setKeymap(binding)
                    case 1:
                        if !run.document.contains(where: { $0.node == binding.node }) { run.listen(binding) }
                    case 2: run.forget(binding.node)
                    case 3: run.focus(binding.node, inText: pick(2) == 0, surface: pick(4))
                    case 4:
                        if run.items[id] != nil {
                            try run.setItemAttr(id, chord: id == 1 ? 1 : binding.chord,
                                                active: pick(2) == 0, hidden: pick(2) == 0)
                        }
                    case 5:
                        if run.items[id] == nil { try run.insertItem(id, chord: binding.chord) }
                    case 6:
                        if id != 1 && run.items[id] != nil { try run.removeItem(id) }
                    default:
                        try run.performKey(binding.chord, down: pick(2) == 0)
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
