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

    private static func button(_ id: UInt32, _ title: String, _ attrs: [String: String] = [:]) -> [UInt8] {
        var batch = AlertTests.elem("ui-button", id, in: part) + AlertTests.text(title, id + 1, in: id)
        for (name, value) in attrs { batch += AlertTests.attr(name, value, at: id) }
        return batch + InputOrderTests.listen("click", at: id)
    }

    /// Mounts the part and a button behind it, gives a control the focus, and builds the part again.
    private static func rebuild(_ old: [UInt8], focus: UInt32 = field, before: (Host, NSWindow) throws -> Void = { _, _ in }, _ new: [UInt8],
                                then: (Host, NSWindow) throws -> Void) throws {
        try AlertTests.withHost { host in
            host.primaryWindow.sheetPresenter = QueuedSheets()
            let shell = AlertTests.elem("ui-vstack", part, in: page)
            var mount: [UInt8] = [0] + AlertTests.elem("ui-vstack", page, in: 0)
            mount += shell
            mount += old
            mount += control("ui-text-field", behind, "Behind", "", in: 0)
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

    static let cases: [Case] = [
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
                    try check(AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) } == ["Pack 日本tea"], "\(kind): the app missed the text.")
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
            for (value, same) in [("Harbour", true), ("Quay", false)] {
                var gesture: InputStep?
                try rebuild(control("ui-text-field", field, "Name", "Harbour"), before: { host, window in
                    let editor = try text(window)
                    editor.setSelectedRange(NSRange(location: 7, length: 0))
                    gesture = host.keepPlace(of: try require(host.node(field).view, "No field.")) {}
                    for (letter, code) in [("x", 7), ("y", 16)] as [(String, UInt16)] {
                        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                                 context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code), "No key.")
                        try check(host.keepKey(event, in: host.primaryWindow), "The key did not wait.")
                    }
                }, control("ui-text-field", field, "Name", value)) { host, _ in
                    host.release(try require(gesture, "The gesture did not wait."))
                    try MainLoop.wait { host.pending.posted == 0 }
                    let heard = AlertTests.events.filter { $0.node == field }.map { String(decoding: $0.payload, as: UTF8.self) }
                    try check(heard == (same ? ["Harbourx", "Harbourxy"] : []), "The waiting keys came as \(heard).")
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
