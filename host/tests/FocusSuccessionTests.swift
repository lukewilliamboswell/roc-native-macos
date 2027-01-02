import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// A part of the page is built again, and the control with the keyboard in it.
@MainActor
enum FocusSuccessionTests {
    private static let page: UInt32 = 6, part: UInt32 = 8, field: UInt32 = 10, other: UInt32 = 20, behind: UInt32 = 30

    private static func control(_ kind: String, _ id: UInt32, _ label: String, _ value: String = "", _ attrs: [String: String] = [:],
                                in parent: UInt32 = part) -> [UInt8] {
        var batch = AlertTests.elem(kind, id, in: parent) + AlertTests.attr("label", label, at: id) + AlertTests.attr("value", value, at: id)
        for (name, value) in attrs.sorted(by: { $0.key < $1.key }) { batch += AlertTests.attr(name, value, at: id) }
        return batch + InputOrderTests.listen("input", at: id, policies: Host.editedPolicy)
    }

    private static func button(_ id: UInt32, _ title: String, _ attrs: [String: String] = [:], in parent: UInt32 = part) -> [UInt8] {
        var batch = AlertTests.elem("ui-button", id, in: parent) + AlertTests.text(title, id + 1, in: id)
        for (name, value) in attrs { batch += AlertTests.attr(name, value, at: id) }
        return batch + InputOrderTests.listen("click", at: id)
    }

    /// Mounts the part and a control behind it, gives a control the focus, and builds the part again.
    private static func rebuild(_ old: [UInt8], next: [UInt8]? = nil, focus: UInt32 = field, before: (Host, NSWindow) throws -> Void = { _, _ in }, _ new: [UInt8],
                                then: (Host, NSWindow) throws -> Void) throws {
        try AlertTests.withHost { host in
            host.primaryWindow.sheetPresenter = QueuedSheets()
            let shell = AlertTests.elem("ui-vstack", part, in: page)
            var mount: [UInt8] = [0] + AlertTests.elem("ui-vstack", page, in: 0)
            mount += shell
            mount += old
            mount += next ?? control("ui-text-field", behind, "Behind", in: 0)
            host.apply(mount)
            let window = host.primaryWindow.window
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try check(host.primaryWindow.focus(host.node(focus)), "The old control took no focus.")
            try before(host, window)
            var again: [UInt8] = [0] + AlertTests.remove(part)
            again += shell
            again += new
            host.apply(again)
            try then(host, window)
        }
    }

    private static func text(_ window: NSWindow) throws -> NSTextView {
        try require(window.firstResponder as? NSTextView, "No text has the focus, but \(String(describing: window.firstResponder)).")
    }

    private static func has(_ host: Host, _ id: UInt32) -> Bool {
        host.primaryWindow.focusResponder.flatMap { host.primaryWindow.focusNode($0) } === host.nodes[id]
    }

    private static func key(_ window: NSWindow, _ type: NSEvent.EventType = .keyDown, isRepeat: Bool) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: " ", charactersIgnoringModifiers: " ", isARepeat: isRepeat, keyCode: 49), "No key event.")
    }

    private static func now() -> Double { HostClock.seconds(HostClock.now()) }

    private static func event(_ letter: String, at time: Double, in window: NSWindow) throws -> NSEvent {
        let codes: [String: UInt16] = ["x": 7, "y": 16, "z": 6, " ": 49, "\r": 36, "\t": 48, "\u{7F}": 51, "\u{F702}": 123]
        let isArrow = letter == "\u{F702}"
        return try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: isArrow ? [.function, .numericPad] : [], timestamp: time,
                                            windowNumber: window.windowNumber, context: nil, characters: letter, charactersIgnoringModifiers: letter,
                                            isARepeat: false, keyCode: try require(codes[letter], "No key code.")), "No key event.")
    }

    /// A key that waits behind a gesture.
    private static func type(_ letter: String, _ host: Host, _ window: NSWindow) throws {
        try check(host.keepKey(try event(letter, at: now(), in: window), in: host.primaryWindow), "The key did not wait.")
    }

    /// A key that comes now, and was typed then.
    private static func press(_ letter: String, at time: Double, _ host: Host, _ window: NSWindow) throws {
        if let event = host.key(try event(letter, at: time, in: window)) { window.sendEvent(event) }
    }

    /// A gesture that waits for its row, with the insertion point at the end of the text.
    private static func hold(_ host: Host) throws -> InputStep {
        let editor = try text(host.primaryWindow.window)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        return try require(host.keepPlace(of: try require(host.node(field).view, "No field.")) {}, "The gesture did not wait.")
    }

    private static func letGo(_ gesture: InputStep?, _ host: Host) throws {
        host.release(try require(gesture, "The gesture did not wait."))
        try MainLoop.wait { host.pending.posted == 0 }
    }

    private static func focus(_ id: UInt32) -> [UInt8] {
        var batch: [UInt8] = [18, 1]
        Wire.putU32(&batch, id)
        return batch
    }

    private static func heard(_ id: UInt32) -> [String] {
        AlertTests.events.filter { $0.node == id }.map { String(decoding: $0.payload, as: UTF8.self) }
    }

    static let cases: [Case] = [
        Case("FocusSuccessionTests.heldTypingForAHiddenStackIsRecoveredWithoutRetargeting") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                let owner = host.primaryWindow, window = owner.window
                owner.sheetPresenter = QueuedSheets()
                let stack = AlertTests.elem("ui-vstack", part, in: 0)
                host.apply([0] + stack + control("ui-text-field", field, "Draft", "Harbour")
                    + control("ui-text-field", behind, "Outside", "Outside", in: 0))
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                try check(owner.focus(host.node(field)), "The field did not take focus.")
                // Settling earlier input at the press must not release this gesture.
                host.requests.begin(901, kind: 0, handler: nil, allowsUpdates: false)
                let loads = Set(host.requests.open(since: 0))
                host.loads[field] = loads
                let gesture = try hold(host)
                let view = try require(host.node(field).view, "No field.")
                let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                let down = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                          timestamp: now(), windowNumber: window.windowNumber,
                                                          context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Missing press.")
                try check(down.window === window, "The press does not name the fixture window.")
                let press = try require(host.beginPress(down), "The press did not wait for the gesture.")
                try text(window).setSelectedRange(NSRange(location: 0, length: 0))
                host.endPress(press)
                try check(owner.presses.contains { $0 === press } && press.place?.view === host.node(field).view,
                          "The queued press did not capture the field it will try to restore.")
                for letter in ["x", "y"] { try type(letter, host, window) }
                host.apply([0] + AlertTests.attr("visibility", "hidden", at: part))
                try check(has(host, behind), "Hiding did not move focus outside.")
                for request in loads { host.requests.finish(request) }
                try letGo(gesture, host)
                try check(AlertTests.events.isEmpty && host.lostEdits.map(\.draft.text) == ["xyHarbour"],
                          "A held key was lost or sent to the fallback instead of the original draft.")
            }
        },
        Case("FocusSuccessionTests.hidingAStackMovesFocusWithoutReplacingTheField") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-vstack", part, in: 0) + control("ui-text-field", field, "Draft", "Tea")
                    + control("ui-text-field", behind, "Outside", in: 0))
                let owner = host.primaryWindow, window = owner.window
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                let input = try require(host.node(field).view as? NSTextField, "Missing draft field.")
                try check(owner.focus(host.node(field)), "The retained field never got focus.")
                AlertTests.answer = { event in
                    guard event.node == field else { return [] }
                    return [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: field)
                }
                let editor = try text(window)
                editor.insertText("!", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
                let draft = editor.string
                let hidden = AlertTests.attr("visibility", "hidden", at: part)
                let shown = AlertTests.attr("visibility", "visible", at: part)
                host.apply([0] + hidden)
                try check(has(host, behind) && !owner.keyViewLoop().contains(input), "Focus or a Tab stop stayed in the hidden stack.")
                try check(host.node(field).view === input && input.stringValue == draft, "Hiding replaced the field or lost the typed draft.")
                host.apply([0] + focus(field))
                host.apply([0] + shown)
                try check(has(host, behind) && owner.keyViewLoop().contains(input), "A hidden focus request took effect on reveal.")
                host.apply([0] + hidden)
                host.apply([0] + focus(field) + shown)
                let returned = try text(window).string
                try check(has(host, field) && returned == draft, "Same-turn reveal and focus did not restore editing.")
            }
        },
        Case("FocusSuccessionTests.hiddenDefaultButtonDoesNotHandleReturn") {
            try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                host.apply([0] + AlertTests.elem("ui-vstack", part, in: 0)
                    + button(field, "Inside", ["role": "default"]))
                let window = host.primaryWindow.window
                window.makeKeyAndOrderFront(nil)
                defer { window.orderOut(nil) }
                let enter = try event("\r", at: 0, in: window)
                let view = try require(host.node(field).view as? InputButton, "Missing default button.")
                try check(window.performKeyEquivalent(with: enter) && AlertTests.events.map(\.node) == [field],
                          "The default button did not handle Return before hiding.")
                AlertTests.events.removeAll()
                host.apply([0] + AlertTests.attr("visibility", "hidden", at: part))
                try check(!window.performKeyEquivalent(with: enter) && !view.performKeyEquivalent(with: enter)
                          && !view.sendAction(view.action, to: view.target)
                          && AlertTests.events.isEmpty, "A hidden button handled Return or sent an action.")
                host.apply([0] + AlertTests.attr("visibility", "visible", at: part))
                try check(window.performKeyEquivalent(with: enter) && AlertTests.events.map(\.node) == [field],
                          "The visible default button did not handle Return.")
            }
        },
        Case("FocusSuccessionTests.typingGoesOnInAnotherLook") {
            for kind in ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-text-area"] {
                try rebuild(control(kind, field, "Name", "Harbour"), before: { try text($1).setSelectedRange(NSRange(location: 3, length: 2)) },
                            control(kind, field, "Name", "Harbour", ["size": "large"])) { host, window in
                    try check(has(host, field), "\(kind) lost the focus.")
                    let editor = try text(window)
                    try check(editor.selectedRange() == NSRange(location: 3, length: 2), "\(kind) selects \(editor.selectedRange()).")
                    try check(AlertTests.events.isEmpty, "\(kind): the app heard of the change.")
                    for letter in ["x", "y"] { editor.insertText(letter, replacementRange: NSRange(location: NSNotFound, length: 0)) }
                    try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["Harxur", "Harxyur"],
                              "\(kind): the letters came as \(AlertTests.events.count) other edits.")
                }
            }
        },
        Case("FocusSuccessionTests.compositionGoesOnInAnotherLook") {
            for kind in ["ui-text-field", "ui-text-area"] {
                try rebuild(control(kind, field, "Name", "Pack tea"), before: {
                    try text($1).setMarkedText("にほ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 5, length: 0))
                }, control(kind, field, "Name", "Pack tea", ["size": "large"])) { host, window in
                    let editor = try text(window)
                    try check(host.lostEdits.isEmpty && editor.string == "Pack にほtea" && editor.markedRange() == NSRange(location: 5, length: 2)
                              && editor.selectedRange() == NSRange(location: 6, length: 0), "\(kind): the composition ended with \(editor.string).")
                    editor.insertText("日本", replacementRange: editor.markedRange())
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["Pack 日本tea"], "\(kind): the app heard \(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) }), and the field shows \(editor.string).")
                }
            }
        },
        Case("FocusSuccessionTests.anotherRecordIsNotTheSame") {
            // The contacts case: the same form for the next person.
            let ada = control("ui-text-field", field, "Name", "Ada")
            try rebuild(ada, control("ui-text-field", field, "Name", "Grace")) { host, _ in
                try check(!has(host, field), "The next person's name took the focus.")
            }
            // Both have no phone number, and the rest tells them apart.
            for rest in [("ui-text-field", "Name"), ("ui-text", "")] {
                @MainActor func form(_ who: String) -> [UInt8] {
                    let phone = control("ui-text-field", field, "Phone")
                    guard rest.0 == "ui-text" else { return phone + control(rest.0, other, rest.1, who) }
                    let text = AlertTests.elem("ui-text", other, in: part)
                    return phone + text + AlertTests.text(who, other + 1, in: other)
                }
                try rebuild(form("Ada"), form("Grace")) { host, _ in
                    try check(!has(host, field), "The next person's empty number took the focus beside a \(rest.0).")
                }
            }
            try rebuild(button(field, "Delete", ["role": "destructive"]), button(field, "Delete", ["role": "destructive"])) { host, _ in
                try check(!has(host, field), "A button that destroys took the focus.")
            }
            let twice = control("ui-text-field", field, "Name") + control("ui-text-field", other, "Name")
            try rebuild(twice, twice) { host, _ in try check(!has(host, field) && !has(host, other), "One of two equal fields took the focus.") }
        },
        Case("FocusSuccessionTests.aNameDecides") {
            @MainActor func named(_ name: String, _ value: String) -> [UInt8] { control("ui-text-field", field, "Name", value, ["focus-name": name]) }
            try rebuild(named("name", "Ada"), named("name", "Grace")) { host, window in
                try check(has(host, field), "The field with the same name has no focus.")
                try check(try text(window).selectedRange() == NSRange(location: 5, length: 0), "The next key would replace the other text.")
            }
            try rebuild(named("ada", ""), named("grace", "")) { host, _ in try check(!has(host, field), "A field with another name took the focus.") }
        },
        Case("FocusSuccessionTests.settingAndButton") {
            let on = AlertTests.attr("checked", "true", at: field)
            var toggle = AlertTests.elem("ui-labeled", other, in: part) + AlertTests.elem("ui-text", other + 1, in: other)
            toggle += AlertTests.text("Snap", other + 2, in: other + 1)
            toggle += AlertTests.elem("ui-switch", field, in: other) + on
            var checkbox = AlertTests.elem("ui-checkbox", field, in: part) + on
            checkbox += AlertTests.text("Snap", field + 1, in: field)
            try rebuild(toggle, checkbox) { host, _ in try check(has(host, field), "The checkbox did not take over from the switch.") }
            // Space is still down when the button is another one.
            try rebuild(button(field, "Next"), button(field, "Next")) { host, window in
                try check(has(host, field), "The button lost the focus.")
                let held = try key(window, isRepeat: true)
                try check(host.key(held) == nil, "A key that was held pressed the new button.")
                window.sendEvent(try key(window, .keyUp, isRepeat: false))
                try check(AlertTests.events.isEmpty, "Letting go of the key pressed the new button.")
                let next = try key(window, isRepeat: false)
                try check(host.key(next) === next, "The next press did not reach the button.")
            }
        },
        Case("FocusSuccessionTests.keysThatWaitFollow") {
            var gesture: InputStep?
            try rebuild(control("ui-text-field", field, "Name", "Harbour"), before: { host, window in
                gesture = try hold(host)
                for letter in ["x", "y"] { try type(letter, host, window) }
            }, control("ui-text-field", field, "Name", "Harbour")) { host, _ in
                try letGo(gesture, host)
                try check(heard(field) == ["Harbourx", "Harbourxy"], "The waiting keys came as \(heard(field)).")
            }
        },
        Case("FocusSuccessionTests.keysForAnotherRecordComeInASheet") {
            let left = "\u{F702}", back = "\u{7F}"
            for (keys, shown) in [(["x"], "Harbourx"), ([back], "Harbou"), (["x", "y", back], "Harbourx"), ([left, "x"], "Harbouxr"),
                                  (["x", back], nil), ([left], nil), (["\r"], nil), ([" "], "Harbour "), (["x", "\t", "y"], "Harbourx")] as [([String], String?)] {
                var gesture: InputStep?
                try rebuild(control("ui-text-field", field, "Name", "Harbour"), before: { host, window in
                    gesture = try hold(host)
                    for letter in keys { try type(letter, host, window) }
                }, control("ui-text-field", field, "Name", "Quay")) { host, _ in
                    try letGo(gesture, host)
                    let tabs = keys.contains("\t")
                    try check(heard(field).isEmpty && heard(behind) == (tabs ? ["y"] : []), "\(keys): the fields heard \(heard(field)) and \(heard(behind)).")
                    try check(host.lostEdits.map(\.draft.text) == [shown].compactMap { $0 }, "\(keys): the sheets show \(host.lostEdits.map(\.draft.text)).")
                    try check(host.lostEdits.allSatisfy { $0.sheet != nil }, "\(keys): no sheet opened.")
                }
            }
        },
        Case("FocusSuccessionTests.keysDuringALongTurn") {
            // The person typed them before the page changed, and no gesture holds them.
            for (kind, shown) in [("ui-text-field", "Harbourxy"), ("ui-text-area", "Harbourxy"), ("ui-secure-field", nil), ("ui-button", nil)] as [(String, String?)] {
                let isButton = kind == "ui-button"
                var early = 0.0
                try rebuild(isButton ? button(field, "Next") : control(kind, field, "Name", "Harbour"), before: { host, window in
                    early = now()
                    if !isButton { try text(window).setSelectedRange(NSRange(location: 7, length: 0)) }
                }, isButton ? button(other, "Other") : control(kind, field, "Name", "Quay")) { host, window in
                    let ignored = host.primaryWindow.work.inputIgnored
                    for letter in ["x", "y"] { try press(letter, at: early, host, window) }
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(AlertTests.events.isEmpty && host.lostEdits.map(\.draft.text) == [shown].compactMap { $0 },
                              "\(kind): the app heard \(AlertTests.events.count) edits, and the sheets show \(host.lostEdits.map(\.draft.text)).")
                    try check(host.primaryWindow.work.inputIgnored - ignored == (shown == nil ? 2 : 0), "\(kind): the keys left a wrong trace.")
                    guard shown == nil else { return }
                    // Without a time nobody can tell, so it goes where the focus is, as a later key does.
                    for time in [0, now()] { try press("z", at: time, host, window) }
                    try check(try text(window).string == "zz", "\(kind): later keys did not come to the field.")
                }
            }
        },
        Case("FocusSuccessionTests.recoveredButtonIsNotPressed") {
            for gone in [control("ui-text-field", field, "Name", "Harbour"), button(field, "Next")] {
                var early = 0.0
                try rebuild(gone, next: button(behind, "Delete", in: 0), before: { _, _ in early = now() }, []) { host, window in
                    try check(has(host, behind), "The next button has no focus.")
                    try press("\r", at: early, host, window)
                    if gone == button(field, "Next") { try press(" ", at: early, host, window) }
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(AlertTests.events.isEmpty && host.lostEdits.isEmpty && has(host, behind), "An older key pressed the button.")
                }
            }
        },
        Case("FocusSuccessionTests.typingFlowsIntoTheLineThatTheAppOpens") {
            // To-Do: Return adds the item, and the app opens the next line and gives it the focus.
            try AlertTests.withHost { host in
                host.primaryWindow.sheetPresenter = QueuedSheets()
                let shell = AlertTests.elem("ui-vstack", part, in: page)
                host.apply([0] + AlertTests.elem("ui-vstack", page, in: 0) + shell + control("ui-text-field", field, "Item", "Tea")
                           + control("ui-text-field", behind, "Behind", in: 0))
                let owner = host.primaryWindow, window = owner.window
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                try check(owner.focus(host.node(field)), "The field took no focus.")
                let early = now()
                var batch: [UInt8] = [0] + AlertTests.remove(field)
                batch += control("ui-text-field", other, "Item", "Next")
                batch += focus(other)
                host.apply(batch)
                try check(has(host, other), "The new line has no focus.")
                for letter in ["x", "y"] { try press(letter, at: early, host, window) }
                try MainLoop.wait { host.pending.posted == 0 }
                try check(heard(other).last?.contains("xy") == true && host.lostEdits.isEmpty, "The new line heard \(heard(other)), and \(host.lostEdits.count) texts are in a sheet.")
            }
        },
        Case("FocusSuccessionTests.aLetterRightAfterReturn") {
            // Return commits, and the app removes the field in that turn. The person has typed on by then.
            try rebuild(control("ui-text-field", field, "Name", "Harbour") + InputOrderTests.listen("submit", at: field),
                        control("ui-text-field", field, "Name", "Harbour") + InputOrderTests.listen("submit", at: field)) { host, window in
                var early = 0.0
                AlertTests.answer = { _ in
                    early = now()
                    return [0] + AlertTests.remove(field)
                }
                defer { AlertTests.answer = nil }
                try press("\r", at: now(), host, window)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(early > 0 && has(host, behind), "Return did not remove the field.")
                AlertTests.answer = nil
                try press("x", at: early, host, window)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(heard(behind).isEmpty && host.lostEdits.map(\.draft.text) == ["x"], "The sheets show \(host.lostEdits.map(\.draft.text)).")
            }
        },
        Case("FocusSuccessionTests.aClickChooses") {
            var early = 0.0
            try rebuild(control("ui-text-field", field, "Name", "Harbour"), before: { _, _ in early = now() }, []) { host, window in
                let view = try require(host.node(behind).view, "No field.")
                try check(has(host, behind), "The next field has no focus.")
                let place = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                let click = try require(NSEvent.mouseEvent(with: .leftMouseDown, location: place, modifierFlags: [], timestamp: early, windowNumber: window.windowNumber,
                                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "No click.")
                _ = host.receive(click)
                try press("x", at: early, host, window)
                try check(heard(behind) == ["x"], "The field that the person clicked heard \(heard(behind)).")
            }
        },
        Case("FocusSuccessionTests.dictatedTextBeforeAComposition") {
            for value in ["Harbour", "Quay"] {
                var gesture: InputStep?
                try rebuild(control("ui-text-field", field, "Name", "Harbour"), before: { host, window in
                    gesture = try hold(host)
                    let editor = try text(window)
                    editor.insertText(" wall", replacementRange: NSRange(location: 7, length: 0))
                    editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 12, length: 0))
                }, control("ui-text-field", field, "Name", value)) { host, window in
                    try letGo(gesture, host)
                    let same = value == "Harbour"
                    try check(host.lostEdits.map(\.draft.text) == (same ? [] : ["Harbour wallにほ"]), "\(value): the sheets show \(host.lostEdits.map(\.draft.text)).")
                    guard same else { return }
                    let editor = try text(window)
                    try check(editor.string == "Harbour wallにほ" && editor.markedRange() == NSRange(location: 12, length: 2), "The field shows \(editor.string).")
                    try check(heard(field).last == "Harbour wall", "The app heard \(heard(field)).")
                }
            }
        },
        Case("FocusSuccessionTests.dictatedTextIsKept") {
            for (kind, value, same) in [("ui-text-field", "Harbour", true), ("ui-text-field", "Quay", false), ("ui-secure-field", "Quay", false)] {
                var gesture: InputStep?
                var ignored = 0
                try rebuild(control(kind, field, "Name", "Harbour"), before: { host, window in
                    gesture = try hold(host)
                    let end = NSRange(location: 7, length: 0)
                    try text(window).insertText(" wall", replacementRange: end)
                    ignored = Int(host.primaryWindow.work.inputIgnored)
                }, control(kind, field, "Name", value)) { host, _ in
                    try letGo(gesture, host)
                    let secure = kind == "ui-secure-field"
                    try check(heard(field) == (same ? ["Harbour wall"] : []), "\(kind), \(value): the field heard \(heard(field)).")
                    try check(host.lostEdits.map(\.draft.text) == (same || secure ? [] : ["Harbour wall"]), "\(kind), \(value): \(host.lostEdits.count) texts are in a sheet.")
                    try check((Int(host.primaryWindow.work.inputIgnored) > ignored) == secure, "\(kind), \(value): the edit left a wrong trace.")
                }
            }
        },
        Case("FocusSuccessionTests.draftsGoOnInAnotherLook") {
            for kind in ["ui-token-field", "ui-editable-text"] {
                let isLabel = kind == "ui-editable-text"
                let old = control(kind, field, "Tags", isLabel ? "Poster" : "", isLabel ? [:] : ["tokens": "Print"])
                try rebuild(old, before: { try text($1).insertText("we", replacementRange: NSRange(location: 1, length: 0)) }, old) { host, window in
                    let shown = try text(window).string
                    try check(has(host, field) && host.lostEdits.isEmpty && shown.contains("we") && shown.hasSuffix(isLabel ? "Pweoster" : "we"),
                              "\(kind) shows \(shown.debugDescription), and \(host.lostEdits.count) texts are in a sheet.")
                }
            }
        },
        Case("FocusSuccessionTests.openerUnderASheet") {
            try AlertTests.withHost { host in
                let shell = AlertTests.elem("ui-vstack", part, in: page), name = control("ui-text-field", field, "Name", "Harbour")
                host.apply([0] + AlertTests.elem("ui-vstack", page, in: 0) + shell + name)
                let owner = host.primaryWindow
                owner.window.orderFrontRegardless()
                defer { owner.window.orderOut(nil) }
                try check(owner.focus(host.node(field)), "The field took no focus.")
                try text(owner.window).setSelectedRange(NSRange(location: 2, length: 0))
                owner.beginFocusSheet()
                for _ in 0..<2 { host.apply([0] + AlertTests.remove(part) + shell + name) }
                owner.endFocusSheet()
                try check(has(host, field), "The focus did not come back to the field.")
                try check(try text(owner.window).selectedRange() == NSRange(location: 2, length: 0), "The insertion point moved.")
            }
        },
    ]
}
