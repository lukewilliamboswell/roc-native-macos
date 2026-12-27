import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum KeyOrderTests {
    static let cases: [Case] = [
        Case("KeyOrderTests.searchFieldHasOneStop") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-search-field", 1, in: 0) + AlertTests.elem("ui-button", 2, in: 0))
                let field = try require(host.node(1).view, "Missing search field.")
                let next = try require(host.node(2).view, "Missing control after the search field.")
                let stops = host.primaryWindow.keyViewLoop()
                try check(stops.count == 2 && stops.first === field && stops.last === next,
                          "The search field and its accessory formed separate Tab stops.")
            }
        },
        Case("KeyOrderTests.documentScopesPartitionEveryChord") { try partition() },
        Case("KeyOrderTests.nativeResponderMatrix") { try nativeResponderMatrix() },
        Case("KeyOrderTests.colorWellOwnsSpaceAndYieldsUnrelatedKeys") { try colorWell() },
        Case("KeyOrderTests.modifiedNativeControlGesturesYieldOnlyUnusedKeys") { try modifiedControlGestures() },
        Case("KeyOrderTests.switchKeepsOnlyNativeGestures") { try switchGestures() },
        Case("KeyOrderTests.tabWithoutDrivenFocusMoveReachesResponders") { try nativeTab() },
        Case("KeyOrderTests.composingTabFollowsNativeEditing") { try composingTab() },
        Case("KeyOrderTests.sheetEscapeYieldsToEditorAndCancelButton") { try sheetEscape() },
        Case("KeyOrderTests.keptElementDefaultDoesNotRunDocumentShortcut") { try keptDefault() },
    ]

    private static func partition() throws {
        for mods in UInt8(0)...31 {
            let entry = Keymap.Entry(prevent: true, outside: false, mods: KeyModifiers(rawValue: mods), key: "x")
            for inText in [false, true] {
                let flags = entry.commandModifiers
                let immediate = flags & 8 != 0 || (flags & 1 != 0 && !inText)
                try check(entry.shortcutScope(inText: inText) == (immediate ? .immediate : .afterResponder),
                          "Wrong shortcut phase for modifiers \(mods), inText \(inText).")
                var map = Keymap("")
                map.entries = [entry]
                try check((map.match(key: "x", code: "KeyX", flags: flags, inText: inText,
                                     shortcutScope: .immediate) != nil) == immediate,
                          "The monitor must match only the immediate phase.")
                try check((map.match(key: "x", code: "KeyX", flags: flags, inText: inText,
                                     shortcutScope: .afterResponder) != nil) == !immediate,
                          "The window must match only the responder phase.")
            }
        }
    }

    private static let shortcut: UInt32 = 50

    private static func listen(at id: UInt32, handler: UInt32, policies: UInt32 = 0,
                               event: String = "keydown", kind: UInt8? = nil) -> [UInt8] {
        var result: [UInt8] = [11]
        Wire.putU32(&result, id)
        Wire.putU32(&result, handler)
        Wire.putStr(&result, event)
        result.append(kind ?? (event == "keydown" ? 4 : 0))
        Wire.putU32(&result, policies)
        return result
    }

    private static func mountShortcut(_ host: Host, map: String) {
        host.apply(commandBatch(AlertTests.elem("ui-shortcut", shortcut, in: 0),
                                AlertTests.attr("keymap-down", map, at: shortcut),
                                listen(at: shortcut, handler: shortcut, policies: 16)))
    }

    private static func nativeResponderMatrix() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let window = host.primaryWindow.window
            var batch: [UInt8] = [0]
            let controls: [(UInt32, String)] = [(1, "ui-button"), (2, "ui-slider"), (3, "ui-text-field"),
                                                (4, "ui-secure-field"), (5, "ui-text-area"), (6, "ui-list")]
            for (id, kind) in controls {
                batch += AlertTests.elem(kind, id, in: 0)
                batch += AlertTests.attr("label", kind, at: id)
            }
            batch += AlertTests.text("Play", 11, in: 1)
            batch += AlertTests.attr("value", "50", at: 2)
            batch += AlertTests.elem("ui-row", 12, in: 6) + AlertTests.text("First", 13, in: 12)
            batch += AlertTests.elem("ui-row", 14, in: 6) + AlertTests.text("Second", 15, in: 14)
            host.apply(batch)
            window.contentView?.layoutSubtreeIfNeeded()
            mountShortcut(host, map: "pa-----10:ArrowRightpa-----9:ArrowDownpa--S--1:xpa-----1: pa-----6:Escape"
                          + "pa----P1:lpaC----1:apaC----1:epaC----1:kpaC----1: paC---P1:l")

            let chords = ["ArrowRight", "ArrowDown", "shift+x", " ", "Escape", "cmd+l",
                          "ctrl+a", "ctrl+e", "ctrl+k", "ctrl+space", "cmd+ctrl+l"]
            let all = Set(chords)
            let editorShortcuts: Set<String> = ["Escape", "cmd+l", "cmd+ctrl+l", "ctrl+space"]
            let button = try require(host.node(1).view, "Expected a button.")
            let slider = try require(host.node(2).view as? NSSlider, "Expected a slider.")
            let field = try require(host.node(3).view as? NSTextField, "Expected a text field.")
            let secure = try require(host.node(4).view as? NSSecureTextField, "Expected a secure field.")
            let area = try require(host.primaryWindow.focusView(host.node(5)) as? NSTextView, "Expected a text view.")
            let table = try require(host.primaryWindow.focusView(host.node(6)) as? NSTableView, "Expected a table.")
            let scenarios: [(String, NSView?, Set<String>)] = [
                ("none", nil, all), ("button", button, all.subtracting([" "])),
                ("slider", slider, all.subtracting(["ArrowRight", "ArrowDown"])),
                ("field", field, editorShortcuts), ("secure field", secure, editorShortcuts),
                ("text view", area, editorShortcuts), ("table", table, all.subtracting(["ArrowDown", "Escape"])),
            ]
            var failures: [String] = []
            for (name, view, heard) in scenarios {
                try check(window.makeFirstResponder(view), "Could not focus \(name).")
                if let field = view as? NSTextField {
                    try check((window.firstResponder as? NSTextView)?.isFieldEditor == true, "Missing \(name) field editor.")
                    try check((window.firstResponder as? NSTextView)?.delegate as? NSView === field,
                              "The editor must belong to the focused field.")
                }
                for chord in chords {
                    let shouldHear = heard.contains(chord)
                    do {
                        try press(chord, with: host, expected: shouldHear, name: name)
                    } catch let error as CheckFailure {
                        failures.append(error.message)
                    }
                }
            }

            try check(window.makeFirstResponder(field), "Could not focus the composing field.")
            let editor = try require(window.firstResponder as? NSTextView, "Expected a field editor.")
            for chord in chords {
                editor.setMarkedText("語", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: editor.hasMarkedText() ? editor.markedRange() : editor.selectedRange())
                try check(editor.hasMarkedText(), "The input method did not set marked text.")
                do {
                    try press(chord, with: host, expected: false, name: "composing field")
                } catch let error as CheckFailure {
                    failures.append(error.message)
                }
            }
            try check(failures.isEmpty, failures.joined(separator: "\n"))
        }
    }

    private static func press(_ chord: String, with host: Host, expected: Bool, name: String) throws {
        AlertTests.events.removeAll()
        guard case .delivered(let heard) = host.press(chord) else { throw ItfProblem("The spec refused \(chord).") }
        let hits = AlertTests.events.filter { $0.handler == shortcut }.count
        try check(heard == expected && hits == (expected ? 1 : 0),
                  "\(name), \(chord): expected shortcut \(expected), got heard \(heard == true) and \(hits) turns.")
    }

    private static let gestureModifiers: [(prefix: String, flags: NSEvent.ModifierFlags, wire: String)] = [
        ("", [], "-----"), ("shift+", .shift, "--S--"), ("opt+", .option, "-A---"),
        ("shift+opt+", [.shift, .option], "-AS--"),
    ]

    private static let arrows = ["ArrowLeft", "ArrowRight", "ArrowDown", "ArrowUp"]

    private static func gestureShortcuts(_ host: Host) {
        let keys = [" "] + arrows
        mountShortcut(host, map: gestureModifiers.flatMap { modifier in
            keys.map { key in "pa\(modifier.wire)\(key.utf8.count):\(key)" }
        }.joined())
    }

    private static func sendNative(_ key: String, modifiers: NSEvent.ModifierFlags = [], to host: Host) throws {
        let window = host.primaryWindow.window
        let spec = Keymap.specKey(key, flags: Menus.keyFlags(modifiers))
        let code = try require(spec.keyCode, "Expected a native key code for \(key).")
        let arrow = key.hasPrefix("Arrow")
        let flags = arrow ? modifiers.union([.function, .numericPad]) : modifiers
        let characters = key == " " && modifiers.contains(.option) ? "\u{a0}" : spec.characters
        AlertTests.events.removeAll()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     characters: characters, charactersIgnoringModifiers: spec.ignoringModifiers,
                                                     isARepeat: false, keyCode: code), "Could not create a native key event.")
            try check(host.key(event, menu: nil) === event, "The monitor must yield \(key) to AppKit.")
            window.sendEvent(event)
        }
    }

    private static func colorWell() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            host.apply([0] + AlertTests.elem("ui-color-well", 1, in: 0))
            let owner = host.primaryWindow
            let well = try require(host.node(1).view as? InputColorWell, "Expected a native color well.")
            owner.window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            owner.window.makeKeyAndOrderFront(nil)
            defer { owner.window.orderOut(nil) }
            well.driven = true
            try check(owner.setFocus(well), "Could not focus the color well.")
            gestureShortcuts(host)
            for modifier in gestureModifiers {
                try press(modifier.prefix + "ArrowRight", with: host, expected: true, name: "driven color well")
                try press(modifier.prefix + " ", with: host, expected: false, name: "driven color well")
                try check(!well.isActive, "A driven \(modifier.prefix)Space activated the color panel.")
            }

            well.driven = false
            for modifier in gestureModifiers {
                defer {
                    if well.isActive {
                        well.deactivate()
                        NSColorPanel.shared.orderOut(nil)
                    }
                }
                try sendNative("ArrowRight", modifiers: modifier.flags, to: host)
                try check(AlertTests.events.map(\.handler) == [shortcut] && !well.isActive,
                          "\(modifier.prefix)Right Arrow should reach the shortcut once.")
                try sendNative(" ", modifiers: modifier.flags, to: host)
                try check(AlertTests.events.isEmpty && well.isActive,
                          "\(modifier.prefix)Space should activate the native color well with no shortcut.")
            }
        }
    }

    private static func modifiedControlGestures() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            var batch = [0] + AlertTests.elem("ui-button", 1, in: 0) + AlertTests.text("Run", 4, in: 1)
            batch += listen(at: 1, handler: 21, event: "click")
            batch += AlertTests.elem("ui-slider", 2, in: 0) + AlertTests.attr("value", "50", at: 2)
            batch += listen(at: 2, handler: 22, event: "input")
            batch += AlertTests.elem("ui-segmented", 3, in: 0) + AlertTests.attr("value", "1", at: 3)
            batch += AlertTests.attr("choices", ChoiceControlsTests.indexed("Left", "Center", "Right"), at: 3) + listen(at: 3, handler: 23, event: "change")
            host.apply(batch)
            gestureShortcuts(host)
            let owner = host.primaryWindow
            let button = try require(host.node(1).view, "Expected a native button.")
            let slider = try require(host.node(2).view as? NSSlider, "Expected a native slider.")
            let segments = try require(host.node(3).view as? NSSegmentedControl, "Expected a native segmented control.")
            owner.window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            owner.window.makeKeyAndOrderFront(nil)
            defer { owner.window.orderOut(nil) }

            try check(owner.setFocus(button), "Could not focus the button.")
            for modifier in gestureModifiers {
                try sendNative(" ", modifiers: modifier.flags, to: host)
                try check(AlertTests.events.map(\.handler) == [21],
                          "\(modifier.prefix)Space should click the native button once.")
                try sendNative("ArrowRight", modifiers: modifier.flags, to: host)
                try check(AlertTests.events.map(\.handler) == [shortcut],
                          "\(modifier.prefix)Right Arrow should pass through a button.")
            }

            try check(owner.setFocus(slider), "Could not focus the slider.")
            for modifier in gestureModifiers {
                try sendNative(" ", modifiers: modifier.flags, to: host)
                try check(AlertTests.events.map(\.handler) == [shortcut],
                          "\(modifier.prefix)Space should pass through a slider.")
                for arrow in arrows {
                    try sendNative(arrow, modifiers: modifier.flags, to: host)
                    let increases = arrow == "ArrowRight" || arrow == "ArrowUp"
                    let value = AlertTests.events.first.flatMap { Int(String(decoding: $0.payload, as: UTF8.self)) } ?? 50
                    try check(AlertTests.events.map(\.handler) == [22] && (increases ? value > 50 : value < 50),
                              "\(modifier.prefix)\(arrow) should move the native slider once.")
                }
            }

            try check(owner.setFocus(segments), "Could not focus the segmented control.")
            for modifier in gestureModifiers {
                for (arrow, next) in [("ArrowLeft", "0"), ("ArrowRight", "2")] {
                    segments.selectedSegment = 1
                    try sendNative(arrow, modifiers: modifier.flags, to: host)
                    try check(AlertTests.events.isEmpty, "\(modifier.prefix)\(arrow) should only move segment focus.")
                    try sendNative(" ", to: host)
                    try check(AlertTests.events == [QueuedEvent(node: 3, handler: 23, payload: Array(next.utf8))],
                              "Space should select the segment focused by \(modifier.prefix)\(arrow).")
                }
                for arrow in ["ArrowUp", "ArrowDown"] {
                    try sendNative(arrow, modifiers: modifier.flags, to: host)
                    try check(AlertTests.events.map(\.handler) == [shortcut],
                              "\(modifier.prefix)\(arrow) should pass through a segmented control.")
                }
                if !modifier.flags.isEmpty {
                    try sendNative(" ", modifiers: modifier.flags, to: host)
                    try check(AlertTests.events.map(\.handler) == [shortcut],
                              "\(modifier.prefix)Space should pass through a segmented control.")
                }
            }
        }
    }

    private static func switchGestures() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            host.apply([0] + AlertTests.elem("ui-switch", 1, in: 0) + listen(at: 1, handler: 21, event: "change", kind: 5))
            gestureShortcuts(host)
            let owner = host.primaryWindow
            let node = host.node(1)
            let toggle = try require(node.view as? NSSwitch, "Expected a native switch.")
            owner.window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            owner.window.makeKeyAndOrderFront(nil)
            defer { owner.window.orderOut(nil) }
            try check(owner.setFocus(toggle), "Could not focus the switch.")
            for modifier in gestureModifiers {
                for (key, initial) in [("ArrowLeft", true), ("ArrowRight", false), (" ", false)] {
                    host.setAttr(node, "checked", initial ? "true" : "false")
                    try sendNative(key, modifiers: modifier.flags, to: host)
                    if key == " " && !modifier.flags.isEmpty {
                        try check(AlertTests.events.map(\.handler) == [shortcut],
                                  "\(modifier.prefix)Space should pass through a switch.")
                    } else {
                        let change = QueuedEvent(node: 1, handler: 21, payload: [initial ? 0 : 1])
                        try check(AlertTests.events == [change] && toggle.state == (initial ? .on : .off),
                                  "\(modifier.prefix)\(key) should change the switch once and restore its controlled state.")
                    }
                }
                for arrow in ["ArrowUp", "ArrowDown"] {
                    try sendNative(arrow, modifiers: modifier.flags, to: host)
                    try check(AlertTests.events.map(\.handler) == [shortcut],
                              "\(modifier.prefix)\(arrow) should pass through a switch.")
                }
            }
        }
    }

    private final class TabResponder: NSView {
        override var acceptsFirstResponder: Bool { true }
        var keys: [NSEvent.ModifierFlags] = []
        var consumes = false

        override func keyDown(with event: NSEvent) {
            keys.append(event.modifierFlags.intersection([.shift, .option]))
            if !consumes { super.keyDown(with: event) }
        }
    }

    private static func nativeTab() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let owner = host.primaryWindow
            let responder = TabResponder()
            owner.window.contentView?.addSubview(responder)
            try check(owner.window.makeFirstResponder(responder) && owner.keyViewLoop().isEmpty,
                      "The native responder should be outside the deterministic focus loop.")
            mountShortcut(host, map: "pa-----3:Tabpa-A---3:Tab")
            try press("Tab", with: host, expected: true, name: "empty tab loop")
            try press("opt+Tab", with: host, expected: true, name: "forwarded Option-Tab")
            responder.consumes = true
            try press("opt+Tab", with: host, expected: false, name: "consumed Option-Tab")
            try check(responder.keys == [[], .option, .option],
                      "AppKit did not send the plain and modified Tabs to the native responder.")
        }
    }

    private static func composingTab() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let owner = host.primaryWindow
            host.apply([0] + AlertTests.elem("ui-text-field", 1, in: 0) + AlertTests.elem("ui-text-field", 2, in: 0))
            mountShortcut(host, map: "pa-----3:Tab")
            let field = try require(host.node(1).view, "Expected a composing field.")
            let other = try require(host.node(2).view, "Expected a second focus target.")
            try check(owner.keyViewLoop().contains { $0 === other }, "The composing field needs a deterministic Tab destination.")

            @MainActor func compose() throws -> NSTextView {
                try check(owner.setFocus(field), "Could not focus the composing field.")
                let editor = try require(owner.window.firstResponder as? NSTextView, "Expected a field editor.")
                editor.string = ""
                editor.setMarkedText("語", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: 0))
                try check(editor.hasMarkedText(), "The field editor did not start composing.")
                return editor
            }

            let editor = try compose()
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: owner.window.windowNumber, context: nil,
                                                     characters: "\t", charactersIgnoringModifiers: "\t",
                                                     isARepeat: false, keyCode: 48), "Could not make a native Tab.")
            owner.window.sendEvent(event)
            let nativeFocus = owner.focusResponder
            let nativeText = editor.string
            let nativeMarked = editor.hasMarkedText()
            let drivenEditor = try compose()
            try press("Tab", with: host, expected: false, name: "composing field")
            try check(owner.focusResponder === nativeFocus && drivenEditor.hasMarkedText() == nativeMarked &&
                      drivenEditor.string == nativeText, "Driven Tab changed focus or text differently from native composition.")
        }
    }

    private static var searchReplies: [RocList] = []

    private static func sheetEscape() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            var stub = HostSplitTests.mountStub()
            defer {
                for reply in searchReplies { reply.releaseBytes() }
                searchReplies.removeAll()
                stub.keys.releaseBytes()
            }
            stub.eventCall = { node, handler, payload in
                MainActor.assumeIsolated {
                    AlertTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
                }
                payload.releaseBytes()
            }
            // Echo the search edit so the controlled editor keeps the cleared value.
            stub.eventCommands = { node, handler, payload, out in
                guard handler == 24 else { return }
                MainActor.assumeIsolated {
                    let value = String(decoding: payload.bytes, as: UTF8.self)
                    let reply = RocList.ownedBytes([0] + AlertTests.attr("value", value, at: node))
                    KeyOrderTests.searchReplies.append(reply)
                    out.pointee = reply
                }
            }
            roc_test_engine_set_results(stub)

            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-sheet", 1, in: 0) + listen(at: 1, handler: 21, event: "cancel")
            batch += AlertTests.elem("ui-vstack", 2, in: 1)
            batch += AlertTests.elem("ui-text-field", 3, in: 2)
            batch += AlertTests.elem("ui-search-field", 4, in: 2) + AlertTests.attr("value", "north", at: 4)
            batch += listen(at: 4, handler: 24, event: "input")
            batch += AlertTests.elem("ui-button", 5, in: 2) + AlertTests.text("Cancel", 6, in: 5)
            batch += AlertTests.attr("role", "cancel", at: 5) + listen(at: 5, handler: 25, event: "click")
            batch += AlertTests.elem("ui-shortcut", shortcut, in: 2)
            batch += AlertTests.attr("keymap-down", "pa-----6:Escape", at: shortcut)
            batch += listen(at: shortcut, handler: shortcut, policies: 16)
            host.apply(batch)
            let owner = try require(host.primaryWindow.drivenSheet?.content, "Expected a presented sheet.")
            let field = try require(host.node(3).view, "Expected a composing field.")
            try check(owner.setFocus(field), "Could not focus the sheet field.")
            let editor = try require(owner.window.firstResponder as? NSTextView, "Expected a sheet field editor.")
            editor.setMarkedText("語", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: editor.selectedRange())
            try check(editor.hasMarkedText(), "The sheet field editor did not start composing.")
            try press("Escape", with: host, expected: false, name: "composing sheet field")
            try check(AlertTests.events.isEmpty && owner.focusResponder === field,
                      "Escape left the composing field or reached a sheet action.")

            let search = try require(host.node(4).view as? NSSearchField, "Expected a search field.")
            try check(owner.setFocus(search) && search.stringValue == "north", "Could not focus the populated search field.")
            // The composition in the other field settles when AppKit has returned.
            try MainLoop.wait { host.pending.posted == 0 }
            try press("Escape", with: host, expected: false, name: "populated sheet search")
            try check(search.stringValue.isEmpty && owner.focusResponder === search &&
                      AlertTests.events == [QueuedEvent(node: 4, handler: 24, payload: [])],
                      "Escape should clear the search once before the sheet's visible Cancel button or shortcut.")
            try press("Escape", with: host, expected: false, name: "empty sheet search")
            try check(AlertTests.events.map(\.handler) == [25],
                      "The visible Cancel button should hear Escape once after the search is empty.")
        }
    }

    private static func keptDefault() throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            host.apply(commandBatch(AlertTests.elem("ui-button", 1, in: 0), AlertTests.text("Play", 2, in: 1),
                                    AlertTests.attr("keymap-down", "ka-----10:ArrowRight", at: 1),
                                    listen(at: 1, handler: 10, policies: 0)))
            mountShortcut(host, map: "pa-----10:ArrowRight")
            let button = try require(host.node(1).view, "Expected a keyboard target.")
            try check(host.primaryWindow.window.makeFirstResponder(button), "Could not focus the keyboard target.")
            try press("ArrowRight", with: host, expected: false, name: "element keeps default")
            try check(AlertTests.events.map(\.handler) == [10], "Only the focused element keymap should hear the key.")
        }
    }
}
