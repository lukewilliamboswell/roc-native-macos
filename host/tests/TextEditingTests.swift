import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum TextEditingTests {
    /// Apps that change what is typed, by a text of the same length or another.
    private static let corrections: [(name: String, keys: [String], app: (String) -> String)] = [
        ("capitals", ["a", "b", "c"], { $0.uppercased() }),
        ("no digits", ["a", "1", "b"], { $0.filter { !$0.isNumber } }),
        ("groups of three", ["1", "2", "3", "4", "5"], { text in
            var grouped = ""
            for (index, digit) in text.filter({ $0 != "-" }).enumerated() {
                if index > 0, index % 3 == 0 { grouped += "-" }
                grouped.append(digit)
            }
            return grouped
        }),
        ("no space first", [" ", "a", "b"], { String($0.drop { $0 == " " }) }),
        ("emoji", ["🙃", ":", ")", "y"], { $0.replacingOccurrences(of: ":)", with: "🙂🙂") }),
    ]

    private static func type(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// An edit whose turn comes after its event. To wait for the end of the
    /// event would run the turn too, so the group is the test's.
    private static func inEvent(_ editor: NSTextView, _ edit: () -> Void) throws {
        let undo = try require(editor.undoManager, "The editor has no undo manager.")
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        edit()
        undo.endUndoGrouping()
        undo.groupsByEvent = true
    }

    /// Undo reaches the empty field and Redo the last text, and the app always
    /// has the text that the control shows.
    private static func undoGoesBackPastCorrections() throws {
        for kind in ["ui-text-field", "ui-text-area"] {
            for (name, keys, app) in corrections {
                let f = try TextFieldFixture(kind: kind, value: "", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                f.answer = app
                for (waits, steps, events) in [(false, false, true), (false, true, true), (true, false, true), (true, true, true), (false, false, false), (true, true, false)] {
                    // The app's own text drops the steps of the order before.
                    f.apply(value: "")
                    try check(editor.string == "" && editor.undoManager?.canUndo == false, "\(kind), \(name): the field kept its history.")
                    if waits { f.holdTurns() }
                    for key in keys {
                        // A key is an event of its own. An input method or a script can send several in one.
                        if events && waits { try inEvent(editor) { type(key, in: editor) } } else { type(key, in: editor) }
                        if steps { editor.breakUndoCoalescing() }
                        if events { try MainLoop.wait(until: { waits || editor.undoManager?.groupingLevel == 0 }) }
                    }
                    try f.settle()
                    let what = "\(kind), \(name), \(waits ? "late" : "at once"), \(steps ? "in steps" : "in one go"), \(events ? "an event each" : "one event")"
                    let typed = editor.string
                    try check(typed == app(keys.joined()), "\(what): the control shows \(typed) after \(f.events.map(\.payload)).")
                    let undo = try require(editor.undoManager, "\(what): no undo manager.")
                    for (direction, wanted) in [("Undo", ""), ("Redo", typed)] {
                        var count = 0
                        while direction == "Undo" ? undo.canUndo : undo.canRedo, count < 12 {
                            if direction == "Undo" { undo.undo() } else { undo.redo() }
                            try f.settle()
                            count += 1
                            let shown = editor.string
                            try check(shown == app(shown) && f.node.attrs["value"] == shown,
                                      "\(what): after \(direction) the control shows \(shown) and the app has \(f.node.attrs["value"] ?? "").")
                        }
                        try check(editor.string == wanted && count < 12, "\(what): \(direction) ends at \(editor.string) after \(count) steps.")
                    }
                }
            }
        }
    }

    /// Two controls of one window that send their edits, each with its id.
    private static func fields(_ controls: [(kind: String, id: UInt32)], in parent: UInt32 = 0) -> [UInt8] {
        var batch: [UInt8] = [0]
        for (kind, id) in controls {
            batch += AlertTests.elem(kind, id, in: parent) + AlertTests.attr("value", "", at: id) + [11]
            Wire.putU32(&batch, id)
            Wire.putU32(&batch, id)
            Wire.putStr(&batch, "input")
            batch.append(0)
            Wire.putU32(&batch, 64)
        }
        return batch
    }

    /// A step of a control that is gone would be an Undo that does nothing, or one
    /// that reaches a text which has been freed.
    private static func aRemovedControlTakesItsStepsAlong() throws {
        let stays: UInt32 = 10, leaves: UInt32 = 11, around: UInt32 = 12
        for (kind, inside) in [("ui-text-field", false), ("ui-text-area", false), ("ui-text-field", true), ("ui-text-area", true)] {
            // The control can leave in the event of the last edit or after it.
            // That event can have edited the control that stays too.
            for (order, open) in [([stays, leaves], []), ([leaves, stays], []), ([stays, leaves], [leaves]),
                                  ([stays, leaves], [stays, leaves]), ([leaves, stays], [leaves, stays])] {
                try AlertTests.withHost { host in
                    if inside { host.apply([0] + AlertTests.elem("ui-vstack", around, in: 0)) }
                    host.apply(fields([("ui-text-area", stays)]))
                    host.apply(fields([(kind, leaves)], in: inside ? around : 0))
                    for id in order {
                        try check(host.primaryWindow.focus(host.node(id)), "The control did not take the focus.")
                        let editor = try require(host.textEditing(host.node(id))?.editor, "The control has no editor.")
                        editor.insertText("typed", replacementRange: editor.selectedRange())
                        if open.contains(id) { continue }
                        try MainLoop.wait { host.pending.posted == 0 && editor.undoManager?.groupingLevel == 0 }
                    }
                    let area = try require(host.textEditing(host.node(stays))?.editor, "The area has no editor.")
                    host.apply([0] + AlertTests.remove(inside ? around : leaves))
                    let undo = try require(area.undoManager, "The area has no undo manager.")
                    try MainLoop.wait { host.pending.posted == 0 && undo.groupingLevel == 0 }
                    try check(undo.canUndo && area.string == "typed", "\(kind)\(inside ? " in a stack" : ""): the area that stays lost its history.")
                    undo.undo()
                    try MainLoop.wait { host.pending.posted == 0 }
                    try check(area.string == "" && !undo.canUndo,
                              "\(kind)\(inside ? " in a stack" : ""): after one Undo the area shows \(area.string), and more steps are \(undo.canUndo ? "left" : "gone").")
                }
            }
        }
    }

    /// A text goes with the view around it, a whole screen or section, with its
    /// row of a list or the list, or with its sheet, popover or window. The host
    /// takes each of these apart in another way, and the last three have a history
    /// of their own. A row that is scrolled away has left the window before. The
    /// person's only step can be an edit or, when the text `turns`, a new writing direction.
    private static func aTextTakesItsStepsAlong(_ kind: String, turns: Bool = false, by only: [String]? = nil) throws {
        let stays: UInt32 = 10, text: UInt32 = 11, outer: UInt32 = 20, inner: UInt32 = 21
        let stack = AlertTests.elem("ui-vstack", inner, in: outer)
        var list = AlertTests.elem("ui-list", outer, in: 0)
        for (name, value) in [("window-start", "0"), ("view-rows", "60"), ("view-order", "1"), ("height", "fixed:120")] {
            list += AlertTests.attr(name, value, at: outer)
        }
        for row in [inner] + (100..<159).map({ UInt32($0) }) {
            list += AlertTests.elem("ui-row", row, in: outer) + AlertTests.attr("kind", "item", at: row)
        }
        var popover = AlertTests.elem("ui-popover", outer, in: 0) + AlertTests.attr("presentation", "presented", at: outer)
        popover += AlertTests.elem("ui-popover-anchor", 22, in: outer) + AlertTests.elem("ui-button", 23, in: 22)
        // An app has either one window or a group of them from its start.
        let home: UInt32 = 32
        var windows = AlertTests.elem("ui-windows", 30, in: 0)
        for window in [31, outer] {
            windows += AlertTests.elem("ui-window", window, in: 30) + InputOrderTests.listen("close-request", at: window)
        }
        windows += AlertTests.elem("ui-vstack", home, in: 31)
        let ways: [(name: String, batch: [UInt8], leaves: UInt32)] = [
            ("section", AlertTests.elem("ui-vstack", outer, in: 0) + stack, outer),
            ("row", list, inner), ("row out of sight", list, inner), ("list", list, outer),
            ("sheet", AlertTests.elem("ui-sheet", outer, in: 0) + stack, outer),
            ("popover", popover + stack, outer),
            ("window", windows + stack, outer),
        ]
        for (name, batch, leaves) in ways where only?.contains(name) != false {
            try AlertTests.withHost(deferredWindow: false) { host in
                // A popover opens only from a window that is on the screen.
                if name != "window" {
                    host.primaryWindow.window.setFrame(NSRect(x: -2400, y: -1600, width: 360, height: 600), display: false)
                    host.primaryWindow.window.orderFront(nil)
                }
                host.apply([0] + batch)
                host.apply(fields([("ui-text-area", stays)], in: name == "window" ? home : 0))
                host.apply(fields([(kind, text)], in: inner))
                // An empty text has nothing to turn, and no step comes of it.
                if turns { host.apply([0] + AlertTests.attr("value", "given", at: text)) }
                let what = "\(kind) in a \(name)\(turns ? ", with a new direction" : "")"
                @MainActor func type(in id: UInt32) throws -> UndoManager {
                    let node = host.node(id), owner = try require(host.window(of: node), "\(what): no window.")
                    node.view?.window?.layoutIfNeeded()
                    // `focus` keeps to the document's window. A click reaches a popover too.
                    let view = try require(owner.focusView(node), "\(what): no view.")
                    try check(view.window?.makeFirstResponder(view) == true, "\(what): the text did not take the focus.")
                    let editor = try require(host.textEditing(node)?.editor, "\(what): no editor.")
                    if turns && id == text {
                        editor.makeBaseWritingDirectionRightToLeft(nil)
                    } else {
                        editor.insertText("typed", replacementRange: editor.selectedRange())
                    }
                    let undo = try require(editor.undoManager, "\(what): no undo manager.")
                    try MainLoop.wait { host.pending.posted == 0 && undo.groupingLevel == 0 }
                    try check(undo.canUndo, "\(what): typing left no step.")
                    return undo
                }
                // The text is freed with the pool, as it is after an event in the app.
                let (shown, left) = try autoreleasepool {
                    let histories = try (type(in: stays), type(in: text))
                    if name == "row out of sight" { try scrollAway(host, list: outer, text: text, focus: stays) }
                    host.apply([0] + AlertTests.remove(leaves))
                    try MainLoop.wait { host.pending.posted == 0 }
                    return histories
                }
                shown.undo()
                try MainLoop.wait { host.pending.posted == 0 }
                let area = try require(host.textEditing(host.node(stays))?.editor, "The area has no editor.")
                try check(area.string == "" && !shown.canUndo,
                          "\(what): after one Undo the area shows \(area.string), and more steps are \(shown.canUndo ? "left" : "gone").")
                // The history of a field also answers for that of its window.
                try check(!left.canUndo, "\(what): its own history still has its step.")
            }
        }
    }

    /// A popover has a window, a focus and a history of its own.
    private static func withPopover(_ controls: [(kind: String, id: UInt32)], _ body: (Host, NSWindow) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            // A popover opens only from a window that is on the screen.
            host.primaryWindow.window.setFrame(NSRect(x: -2400, y: -1600, width: 360, height: 600), display: false)
            host.primaryWindow.window.orderFront(nil)
            var popover = AlertTests.elem("ui-popover", 20, in: 0) + AlertTests.attr("presentation", "presented", at: 20)
            popover += AlertTests.elem("ui-popover-anchor", 22, in: 20) + AlertTests.elem("ui-button", 23, in: 22)
            host.apply([0] + popover + AlertTests.elem("ui-vstack", 21, in: 20))
            host.apply(fields(controls, in: 21))
            let shown = try require(host.primaryWindow.popover(host.node(20))?.nativeWindow, "The popover did not attach.")
            shown.layoutIfNeeded()
            try body(host, shown)
        }
    }

    private static func take(_ id: UInt32, in host: Host) throws -> NSTextView {
        let node = host.node(id), view = try require(host.window(of: node)?.focusView(node), "No view.")
        try check(view.window?.makeFirstResponder(view) == true, "The text did not take the focus.")
        return try require(host.textEditing(node)?.editor, "No editor.")
    }

    private static func aDisabledTextInAPopoverIsHeard() throws {
        for kind in ["ui-text-field", "ui-combo-box", "ui-text-area"] {
            for composed in [true, false] {
                try withPopover([(kind, 10), ("ui-text-area", 11)]) { host, popover in
                    let editor = try take(10, in: host)
                    if composed { editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange()) }
                    else { type("に", in: editor) }
                    try check(editor.hasMarkedText() == composed, "\(kind): the text system did not compose.")
                    host.apply([0] + AlertTests.attr("enabled", "false", at: 10))
                    try MainLoop.wait { host.pending.posted == 0 }
                    let heard = AlertTests.events.map { String(decoding: $0.payload, as: UTF8.self) }
                    let shown = (host.node(10).view as? NSTextField)?.stringValue ?? editor.string
                    try check(heard == ["に"] && shown == "に", "\(kind): the app heard \(heard), and the control shows \(shown).")
                    let focus = popover.firstResponder as? NSView
                    try check(focus?.isDescendant(of: try require(host.node(10).view, "No view.")) != true, "\(kind): the disabled control keeps the focus.")
                }
            }
        }
    }

    /// The person was in an area that the app disables, such as while it saves, and
    /// goes on in another. Undo waits for the first area and loses nothing.
    private static func aStepWaitsForItsDisabledArea() throws {
        let one: UInt32 = 10, other: UInt32 = 11, areas = [("ui-text-area", one), ("ui-text-area", other)]
        @MainActor func run(_ host: Host, _ window: NSWindow, _ place: String) throws {
            let undoItem = NSMenuItem(title: "Undo", action: #selector(EditAnswers.undo(_:)), keyEquivalent: "z")
            let redoItem = NSMenuItem(title: "Redo", action: #selector(EditAnswers.redo(_:)), keyEquivalent: "Z")
            let undo = try require(try take(one, in: host).undoManager, "No history.")
            @MainActor func enable(_ on: Bool) { host.apply([0] + AlertTests.attr("enabled", on ? "true" : "false", at: one)) }
            @MainActor func settle() throws { try MainLoop.wait { host.pending.posted == 0 && undo.groupingLevel == 0 } }
            @MainActor func expect(_ first: String, _ second: String, undo canUndo: Bool, redo canRedo: Bool, _ when: String) throws {
                try settle()
                let texts = [one, other].map { host.textEditing(host.node($0))?.editor?.string }
                let can = [undoItem, redoItem].map { Menus.isAvailable($0, in: window, main: host.primaryWindow.window) }
                try check(texts == [first, second] && can == [canUndo, canRedo], "\(place), \(when): the areas show \(texts), and Undo and Redo are \(can).")
            }
            type("one", in: try take(one, in: host))
            try expect("one", "", undo: true, redo: false, "after typing")
            enable(false)
            type("two", in: try take(other, in: host))
            try expect("one", "two", undo: true, redo: false, "with a step in the other area")
            undo.undo()
            try expect("one", "", undo: false, redo: true, "with the next step in the disabled area")
            enable(true)
            try expect("one", "", undo: true, redo: true, "enabled again")
            undo.undo()
            try expect("", "", undo: false, redo: true, "after both steps")
            enable(false)
            try expect("", "", undo: false, redo: false, "with the next Redo in the disabled area")
            enable(true)
            undo.redo()
            undo.redo()
            try expect("one", "two", undo: true, redo: false, "after Redo")
            // One event can edit both, as a drag from one to the other does.
            let event = try require(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                       context: nil, subtype: 0, data1: 0, data2: 0), "No event.")
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
            type("1", in: try take(one, in: host))
            type("2", in: try take(other, in: host))
            try expect("one1", "two2", undo: true, redo: false, "after one event in both")
            enable(false)
            try expect("one1", "two2", undo: false, redo: false, "with a step in both areas")
        }
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            host.apply(fields(areas))
            try run(host, host.primaryWindow.window, "In a window")
        }
        try withPopover(areas) { try run($0, $1, "In a popover") }
    }

    /// A field has a history of its own, which AppKit drops when the field loses the focus.
    private static func undoLeavesADisabledFieldAlone() throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            host.apply(fields([("ui-text-field", 10), ("ui-text-area", 11), ("ui-text-field", 12)]))
            type("one", in: try take(10, in: host))
            try MainLoop.wait { host.pending.posted == 0 }
            host.apply([0] + AlertTests.attr("enabled", "false", at: 10))
            for id in [UInt32(11), 12] {
                try take(id, in: host).undoManager?.undo()
                try MainLoop.wait { host.pending.posted == 0 }
                let shown = (host.node(10).view as? NSTextField)?.stringValue
                try check(shown == "one", "Undo in \(id) left \(shown ?? "nothing") in the disabled field.")
            }
        }
    }

    private static func scrollAway(_ host: Host, list: UInt32, text: UInt32, focus: UInt32) throws {
        let shown = try require(host.node(text).view, "Missing text."), box = try require(host.node(list).view as? ListBox, "Missing list.")
        try check(host.primaryWindow.focus(host.node(focus)), "The other area did not take the focus.")
        box.table.scrollRowToVisible(box.table.numberOfRows - 1)
        try MainLoop.wait { host.pending.posted == 0 && shown.window == nil }
    }

    /// The app can write a text whose row is scrolled away. The steps from before
    /// don't fit the new text, and Undo would reach past its end. A page that is
    /// reloaded keeps its window, and the texts of the old page are gone.
    private static func aTextOutOfTheWindowDropsItsSteps() throws {
        let stays: UInt32 = 10, text: UInt32 = 11, list: UInt32 = 20, first: UInt32 = 100
        var history: UndoManager?
        try AlertTests.withHost(deferredWindow: false) { host in
            var batch = AlertTests.elem("ui-list", list, in: 0)
            for (name, value) in [("window-start", "0"), ("view-rows", "60"), ("view-order", "1"), ("height", "fixed:120")] {
                batch += AlertTests.attr(name, value, at: list)
            }
            for row in first..<first + 60 { batch += AlertTests.elem("ui-row", row, in: list) + AlertTests.attr("kind", "item", at: row) }
            host.apply(fields([("ui-text-area", stays)]))
            host.apply([0] + batch)
            host.apply(fields([("ui-text-area", text)], in: first))
            @MainActor func type(in id: UInt32) throws -> NSTextView {
                host.primaryWindow.window.layoutIfNeeded()
                try check(host.primaryWindow.focus(host.node(id)), "The text did not take the focus.")
                let editor = try require(host.textEditing(host.node(id))?.editor, "No editor.")
                editor.insertText("typed", replacementRange: editor.selectedRange())
                try MainLoop.wait { host.pending.posted == 0 && editor.undoManager?.groupingLevel == 0 }
                return editor
            }
            let kept = try type(in: stays), away = try type(in: text), undo = try require(kept.undoManager, "No history.")
            try scrollAway(host, list: list, text: text, focus: stays)
            host.apply([0] + AlertTests.attr("value", "", at: text))
            try check(away.string == "" && undo.canUndo, "The write gave \(away.string), and the other area \(undo.canUndo ? "kept" : "lost") its step.")
            undo.undo()
            try MainLoop.wait { host.pending.posted == 0 }
            try check(away.string == "" && kept.string == "" && !undo.canUndo, "Undo left \(away.string) and \(kept.string).")
            _ = try type(in: stays)
            try check(undo.canUndo, "Typing left no step.")
            history = undo
        }
        try check(history?.canUndo == false, "The steps of a page that has gone are still in the window's history.")
    }

    /// The text areas of a window share one history. A late correction finds
    /// another area's step last, and an app's own text drops only its area's. One
    /// event can edit both.
    private static func aCorrectionLeavesTheOtherControlsHistory() throws {
        let first: UInt32 = 10, second: UInt32 = 11
        for (late, events, back) in [(true, true, false), (false, true, false), (true, false, false), (false, false, false),
                                     (true, true, true), (true, false, true)] {
            try AlertTests.withHost { host in
                host.apply(fields([("ui-text-area", first), ("ui-text-area", second)]))
                AlertTests.answer = { event in
                    event.node == first && late ? [0] + AlertTests.attr("value", "corrected", at: first) : []
                }
                @MainActor func area(_ id: UInt32) throws -> NSTextView {
                    try require((host.node(id).view as? NSScrollView)?.documentView as? NSTextView, "Missing text area.")
                }
                let one = try area(first), other = try area(second)
                try check(one.undoManager === other.undoManager, "The areas share no history.")
                if late { host.afterInput {} }
                let undo = try require(other.undoManager, "The area has no undo manager.")
                for (editor, text) in [(one, "one"), (other, "other")] {
                    try check(host.primaryWindow.window.makeFirstResponder(editor), "The area did not take the focus.")
                    if events { try inEvent(editor) { type(text, in: editor) } } else { type(text, in: editor) }
                }
                // Undo is only tried in the control that the person is in.
                if back { try check(host.primaryWindow.window.makeFirstResponder(one), "The area did not take the focus.") }
                if late || events { try MainLoop.wait { host.pending.posted == 0 } }
                if !late { host.apply([0] + AlertTests.attr("value", "corrected", at: first)) }
                try check(one.string == "corrected" && other.string == "other", "The areas show \(one.string) and \(other.string).")
                try MainLoop.wait { undo.groupingLevel == 0 && host.pending.posted == 0 }
                try check(one.string == "corrected" && other.string == "other", "Later the areas show \(one.string) and \(other.string).")
                try check(undo.canUndo, "The other area lost its history.")
                undo.undo()
                try MainLoop.wait { host.pending.posted == 0 }
                try check(one.string == "corrected" && other.string == "" && !undo.canUndo,
                          "Undo left \(one.string) and \(other.string).")
                let heard = AlertTests.events.map { "\($0.node) " + String(decoding: $0.payload, as: UTF8.self) }
                try check(heard == ["10 one", "11 other", "11 "], "The app heard \(heard).")
            }
        }
    }

    /// The person can be in another area when a late correction comes. The caret
    /// and a composition there stay as they are.
    private static func aLateCorrectionLeavesTheOtherControlAlone() throws {
        let first: UInt32 = 10, second: UInt32 = 11
        for composes in [false, true] {
            for typed in ["", "other text"] {
                try AlertTests.withHost { host in
                    host.apply(fields([("ui-text-area", first), ("ui-text-area", second)]))
                    AlertTests.answer = { $0.node == first ? [0] + AlertTests.attr("value", "corrected", at: first) : [] }
                    let one = try require(host.textEditing(host.node(first))?.editor, "Missing text area.")
                    let other = try require(host.textEditing(host.node(second))?.editor, "Missing text area.")
                    host.afterInput {}
                    try check(host.primaryWindow.focus(host.node(first)), "The area did not take the focus.")
                    try inEvent(one) { type("one", in: one) }
                    try check(host.primaryWindow.focus(host.node(second)), "The area did not take the focus.")
                    if typed != "" { try inEvent(other) { type(typed, in: other) } }
                    let caret = NSRange(location: min(3, typed.utf16.count), length: 0)
                    other.setSelectedRange(caret)
                    if composes { other.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: caret) }
                    let (text, range, marked) = (other.string, other.selectedRange(), other.markedRange())
                    try MainLoop.wait { host.pending.posted == 0 }
                    let what = "\(composes ? "composing" : "a caret") in \"\(typed)\""
                    try check(one.string == "corrected", "\(what): the first area shows \(one.string).")
                    try check(other.string == text && other.selectedRange() == range && other.markedRange() == marked,
                              "\(what): the correction left \(other.string), \(other.selectedRange()) and the mark \(other.markedRange()).")
                }
            }
        }
    }

    static let cases: [Case] = [
        Case("TextEditingTests.scalarAndUTF16Boundaries") {
            let text = "a😀e\u{0301}b"
            let cursor = ScalarSelection(range: NSRange(location: 2, length: 0), in: text)
            try check(cursor.word == "1,1", "A split surrogate must round down.")
            let tail = ScalarSelection(range: NSRange(location: 3, length: Int.max), in: text)
            try check(tail.word == "2,5", "Bound the end before adding a range length.")
            let range = ScalarSelection(3, 1).range(in: text)
            try check(range == NSRange(location: 1, length: 4), "Include the entire composed accent.")
            try check(ScalarSelection(3, 3).range(in: text) == NSRange(location: 5, length: 0),
                      "A caret inside a sequence should follow it.")
            try check(ScalarSelection(4, UInt64.max).range(in: "") == NSRange(location: 0, length: 0),
                      "Clamp large offsets even in an empty string.")
            try check(ScalarSelection(0, UInt64.max).range(in: text) == NSRange(location: 0, length: 6),
                      "Clamp a large scalar endpoint before converting it to UTF-16.")
            let family = "👨‍👩‍👧‍👦"
            try check(ScalarSelection(1, 2).range(in: family) == NSRange(location: 0, length: family.utf16.count),
                      "A selection must not split a joined emoji.")
        },
        Case("TextEditingTests.refusedEditsRestoreAllControls") {
            for kind in ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-text-area"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil)
                defer { f.stop() }
                let editor = try f.focus()
                editor.setSelectedRange(NSRange(location: 1, length: 0))
                editor.insertText("x", replacementRange: editor.selectedRange())
                try check(f.events.count == 1 && f.events[0].payload == "axbc", "\(kind) must report one edit.")
                try check(editor.string == "abc" && f.window.firstResponder === editor,
                          "\(kind) must correct an edit refused by an empty batch without losing focus.")
                f.respond(value: "aXbc")
                editor.setSelectedRange(NSRange(location: 1, length: 0))
                editor.insertText("x", replacementRange: editor.selectedRange())
                try check(editor.string == "aXbc" && editor.selectedRange().location == 2,
                          "\(kind) must preserve the caret on a same-length rewrite.")
            }
        },
        Case("TextEditingTests.silenceAcceptsAnEditedAttribute") {
            for kind in ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-text-area"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                try f.type("x", at: 1)
                try f.type("y", at: 2)
                try check(f.events.map(\.payload) == ["axbc", "axybc"] && editor.string == "axybc"
                    && editor.selectedRange().location == 3, "\(kind) must keep each edit answered with nothing.")
                try check(editor.undoManager?.canUndo == true, "\(kind) must keep Undo when an edit is accepted.")
                f.respond(value: "axybc")
                try f.type("z", at: 3)
                try check(editor.string == "axybc" && editor.selectedRange().location == 3,
                          "\(kind) must restore the text of a refused edit.")
                f.respond(value: "axyb")
                try f.type("z", at: 5)
                try check(editor.string == "axyb" && f.window.firstResponder === editor, "\(kind) must show the limited text.")
                f.respond()
                try f.type("w", at: 1)
                f.apply(value: "awxyb!")
                try check(editor.string == "awxyb!" && editor.selectedRange().location == 3,
                          "\(kind) must show the app's last value and keep the caret by the same text.")
                try check(f.events.count == 5, "A host rewrite must not send input.")
            }
        },
        Case("TextEditingTests.aWaitingEditKeepsItsText") {
            for kind in ["ui-text-field", "ui-text-area"] {
                for (replies, shown) in [(["abc", nil], "axybc"), ([nil, "axbc"], "axbc"), (["A", "AXY"], "AXY")] as [([String?], String)] {
                    let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil, edited: true)
                    defer { f.stop() }
                    let editor = try f.focus()
                    f.holdTurns()
                    try f.type("x", at: 1)
                    try f.type("y", at: 2)
                    f.respondInTurn(replies)
                    f.apply(value: "from a worker")
                    try check(f.events.isEmpty && editor.string == "axybc", "\(kind) lost text that the app had not heard.")
                    try f.settle()
                    try check(f.events.map(\.payload) == ["axbc", "axybc"], "\(kind) must send each edit in its own turn.")
                    try check(editor.string == shown && editor.undoManager?.canUndo == true,
                              "\(kind) shows \(editor.string) and not \(shown).")
                }
            }
        },
        Case("TextEditingTests.anEditWithoutATurnShowsTheAppsText") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "abc", selection: nil, edited: true)
            defer { f.stop() }
            let editor = try f.focus()
            f.holdTurns()
            try f.type("x", at: 1)
            f.host.apply([0] + AlertTests.attr("value", "new", at: 1) + TextFieldFixture.listener("input", id: 3, policies: 64))
            try check(editor.string == "axbc", "The edit still waits.")
            try f.settle()
            try check(editor.string == "new", "The handler of the edit was gone, so the field must show the app's text.")
        },
        Case("TextEditingTests.aBatchThatEndsACompositionSendsIt") {
            for selection in [nil, "3,3"] as [String?] {
                let f = try TextFieldFixture(kind: "ui-text-field", value: "abc", selection: selection, edited: true)
                defer { f.stop() }
                _ = try f.focus()
                try f.compose("に", at: 3)
                f.host.apply([0] + AlertTests.attr("value", "from a worker", at: 1) + AlertTests.attr("enabled", "false", at: 1))
                try f.settle()
                let field = try require(f.node.view as? NSTextField, "Expected a field.")
                try check(f.events.map(\.payload) == [(selection == nil ? "" : "4,4\n") + "abcに"],
                          "Disabling the field dropped the composed text: \(f.events).")
                try check(field.stringValue == "abcに" && !field.isEnabled, "The field shows \(field.stringValue).")
            }
        },
        Case("TextEditingTests.disabledFieldKeepsTheEditedText") {
            for kind in ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                editor.insertText("d", replacementRange: NSRange(location: 3, length: 0))
                try f.settle()
                f.host.apply([0] + AlertTests.attr("enabled", "false", at: 1))
                try f.settle()
                let field = try require(f.node.view as? NSTextField, "Expected a field.")
                try check(f.events.map(\.payload) == ["abcd"], "\(kind): the app heard \(f.events).")
                try check(field.stringValue == "abcd" && !field.isEnabled, "\(kind) shows \(field.stringValue) after the app had abcd.")
            }
        },
        Case("TextEditingTests.disabledAreaKeepsTheEditedText") {
            for (typing, composed) in [("に", true), ("d", false)] {
                let f = try TextFieldFixture(kind: "ui-text-area", value: "abc", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                if composed { try f.compose(typing, at: 3) }
                else { editor.insertText(typing, replacementRange: NSRange(location: 3, length: 0)) }
                f.host.apply([0] + AlertTests.attr("enabled", "false", at: 1))
                try f.settle()
                try check(f.events.map(\.payload) == ["abc" + typing], "The app heard \(f.events).")
                try check(editor.string == "abc" + typing && !editor.isEditable && !editor.isSelectable && !editor.isAccessibilityEnabled()
                    && editor.textColor == .disabledControlTextColor, "The area shows \(editor.string).")
                try check(f.window.firstResponder !== editor, "The disabled area keeps the focus.")
                f.host.apply([0] + AlertTests.attr("enabled", "true", at: 1))
                try f.settle()
                try check(editor.isEditable && editor.isSelectable && editor.isAccessibilityEnabled() && editor.textColor == .textColor
                    && f.window.makeFirstResponder(editor), "The area can't be edited again.")
            }
        },
        Case("TextEditingTests.quittingInATurnSendsTheComposedText") {
            for kind in ["ui-text-field", "ui-text-area"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                try f.compose("に", at: 3)
                f.host.turnQueue.beginApply()
                f.host.finishInput()
                f.host.turnQueue.endApply()
                f.host.post {}
                try f.settle()
                try check(f.events.map(\.payload) == ["abcに"] && editor.string == "abcに", "\(kind) dropped the composed text.")
            }
        },
        Case("TextEditingTests.editedAttributeAndComposition") {
            for kind in ["ui-text-field", "ui-text-area"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                try f.compose("に", at: 3)
                f.apply(value: "later")
                try f.settle()
                try check(editor.hasMarkedText() && editor.string == "abcに" && f.events.isEmpty,
                          "\(kind) must leave an unfinished composition alone.")
                editor.unmarkText()
                try f.settle()
                try check(f.events.map(\.payload) == ["abcに"] && editor.string == "abcに",
                          "\(kind) must keep a committed composition that the app accepts.")
            }
        },
        Case("TextEditingTests.editedAttributeWithASelection") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "abc", selection: "1,1", edited: true)
            defer { f.stop() }
            let editor = try f.focus()
            f.respond(selection: "2,2")
            editor.insertText("x", replacementRange: NSRange(location: 1, length: 0))
            try check(f.events.last?.name == "edit" && f.events.last?.payload == "2,2\naxbc", "Expected one edit.")
            try check(editor.string == "axbc" && editor.selectedRange() == NSRange(location: 2, length: 0),
                      "An accepted edit needs only the new selection.")
        },
        Case("TextEditingTests.takingBackIsAnEdit") {
            for kind in ["ui-text-field", "ui-text-area"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil, edited: true)
                defer { f.stop() }
                let editor = try f.focus()
                try f.type("x", at: 3)
                let undo = try require(editor.undoManager, "\(kind) needs an undo manager.")
                undo.undo()
                try f.settle()
                try check(editor.string == "abc" && f.events.map(\.payload) == ["abcx", "abc"],
                          "\(kind): the app did not hear Undo: \(f.events).")
                undo.redo()
                try f.settle()
                try check(editor.string == "abcx" && f.events.last?.payload == "abcx" && f.events.count == 3,
                          "\(kind): the app did not hear Redo: \(f.events).")
            }
        },
        Case("TextEditingTests.undoGoesBackPastCorrections") { try undoGoesBackPastCorrections() },
        Case("TextEditingTests.aCorrectionLeavesTheOtherControlsHistory") { try aCorrectionLeavesTheOtherControlsHistory() },
        Case("TextEditingTests.aLateCorrectionLeavesTheOtherControlAlone") { try aLateCorrectionLeavesTheOtherControlAlone() },
        Case("TextEditingTests.aRemovedControlTakesItsStepsAlong") { try aRemovedControlTakesItsStepsAlong() },
        Case("TextEditingTests.aFieldTakesItsStepsAlongEveryWayOut") { try aTextTakesItsStepsAlong("ui-text-field") },
        Case("TextEditingTests.anAreaTakesItsStepsAlongEveryWayOut") { try aTextTakesItsStepsAlong("ui-text-area") },
        Case("TextEditingTests.theStepsOfANewDirectionGoAlong") {
            try aTextTakesItsStepsAlong("ui-text-area", turns: true, by: ["section", "sheet"])
        },
        Case("TextEditingTests.aDisabledTextInAPopoverIsHeard") { try aDisabledTextInAPopoverIsHeard() },
        Case("TextEditingTests.aStepWaitsForItsDisabledArea") { try aStepWaitsForItsDisabledArea() },
        Case("TextEditingTests.undoLeavesADisabledFieldAlone") { try undoLeavesADisabledFieldAlone() },
        Case("TextEditingTests.aTextOutOfTheWindowDropsItsSteps") { try aTextOutOfTheWindowDropsItsSteps() },
        Case("TextEditingTests.rewritePreservesStyleAndClearsUndo") {
            let f = try TextFieldFixture(kind: "ui-text-area", value: "abc", selection: nil)
            defer { f.stop() }
            let editor = try f.focus()
            let font = NSFont.boldSystemFont(ofSize: 21)
            let color = NSColor.systemRed
            editor.typingAttributes = [.font: font, .foregroundColor: color]
            f.respond(value: "abcd")
            editor.insertText("d", replacementRange: NSRange(location: 3, length: 0))
            try MainLoop.wait { editor.undoManager?.groupingLevel == 0 }
            try check(editor.undoManager?.canUndo == true, "Accepting a native edit should leave Undo intact.")
            for text in ["", "other"] {
                f.apply(value: text)
                try check(editor.string == text && editor.undoManager?.canUndo == false, "A rewrite must clear the rejected edit.")
                let attrs = editor.typingAttributes
                try check(attrs[.font] as? NSFont == font && attrs[.foregroundColor] as? NSColor == color,
                          "A rewrite must preserve the typing font and color.")
                try check(f.events.count == 1, "A host rewrite must not send input.")
            }
        },
        Case("TextEditingTests.searchClearStaysInSync") {
            let f = try TextFieldFixture(kind: "ui-search-field", value: "A", selection: nil)
            defer { f.stop() }
            let editor = try f.focus()
            let field = try require(f.node.view as? NSSearchField, "Expected a search field.")
            let cell = try require(field.cell as? NSSearchFieldCell, "Expected a search cell.")
            for text in ["", "B", ""] {
                f.apply(value: text)
                try check(editor.string == text && cell.stringValue == text && field.currentEditor() === editor,
                          "The search cell and its clear button must follow a host write.")
                try check(f.events.isEmpty, "The clear button sent a feedback edit.")
            }
        },
        Case("TextEditingTests.rejectedComboDoesNotInvalidateNativeSelection") {
            let f = try TextFieldFixture(kind: "ui-combo-box", value: "Old", selection: nil)
            defer { f.stop() }
            f.host.setAttr(f.node, "suggestions", "Paris\nRome")
            let combo = try require(f.node.view as? NSComboBox, "Expected a combo box.")
            combo.selectItem(at: 1)
            try MainLoop.wait { f.host.pending.posted == 0 }
            try check(combo.indexOfSelectedItem == -1 && combo.stringValue == "Old",
                      "A refused selection must restore the old value after AppKit finishes selecting.")
            try check(f.events.count == 1 && f.events[0].payload == "Rome", "Expected one selection event.")
        },
        Case("TextEditingTests.nativeCompositionCallbacks") {
            for kind in ["ui-text-field", "ui-text-area"] {
                let f = try TextFieldFixture(kind: kind, value: "abc", selection: nil)
                defer { f.stop() }
                let editor = try f.focus()
                let selection = NSRange(location: 1, length: 1)
                editor.setSelectedRange(selection)
                for next in ["abc", "updated"] {
                    editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                         replacementRange: editor.selectedRange())
                    try MainLoop.wait { f.host.pending.posted == 0 }
                    try check(editor.hasMarkedText() && editor.string == "aにc" && f.events.isEmpty,
                              "\(kind) reported or replaced an unfinished composition.")
                    if next != "abc" {
                        f.apply(value: "intermediate")
                        f.apply(value: next)
                    }
                    editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                         replacementRange: editor.markedRange())
                    try MainLoop.wait { f.host.pending.posted == 0 }
                    try check(editor.string == next && f.events.isEmpty && !f.editing.waiting,
                              "\(kind) did not restore the latest value after a quiet cancellation.")
                    if next == "abc" {
                        try check(editor.selectedRange() == selection, "\(kind) lost the replaced selection.")
                    }
                }
                editor.setSelectedRange(NSRange(location: 7, length: 0))
                editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: editor.selectedRange())
                f.apply(value: "deferred")
                f.respond(value: "updatedに")
                editor.unmarkText()
                try MainLoop.wait { f.host.pending.posted == 0 }
                try check(f.events.count == 1 && f.events[0].payload == "updatedに" && editor.string == "updatedに",
                          "\(kind) lost a commit or sent it twice.")
            }
        },
        Case("TextEditingTests.nativeFocusBoundRange") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "a😀bc", selection: "1,2")
            defer { f.stop() }
            let field = try require(f.node.view as? NSTextField, "Expected a caret field.")
            try check(f.window.makeFirstResponder(field), "The field must accept first responder.")
            let editor = try require(f.editor, "The field editor must be active.")
            try check(editor.selectedRange() == NSRange(location: 1, length: 2) && f.events.isEmpty,
                      "AppKit focus must select the requested scalars without sending an event.")
        },
        Case("TextEditingTests.tabIntoBoundRange") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "a😀bc", selection: "1,2")
            defer { f.stop() }
            f.host.apply([0] + AlertTests.elem("ui-text-field", 2, in: 0))
            let before = try require(f.host.node(2).view as? NSTextField, "Expected a sibling field.")
            let field = try require(f.node.view as? NSTextField, "Expected a caret field.")
            f.host.sync()
            f.window.recalculateKeyViewLoop()
            before.nextKeyView = field
            field.nextKeyView = before
            try check(field.window === f.window && before.window === f.window, "Both inputs must be mounted.")
            try check(f.window.makeFirstResponder(before) && before.currentEditor() != nil,
                      "The preceding input must support Tab.")
            let previous = try require(before.currentEditor() as? NSTextView, "The preceding input needs its editor.")
            try check(before.nextValidKeyView === field,
                      "The field must be the next valid key view.")
            previous.insertTab(nil)
            try MainLoop.wait { f.host.pending.posted == 0 }
            let editor = try require(f.editor, "Tab did not enter the native field.")
            try check(editor.selectedRange() == NSRange(location: 1, length: 2) && f.events.isEmpty,
                      "Tab into the field must apply its bound range without sending an edit or selection.")
        },
        Case("TextEditingTests.blurAfterQuietCancellation") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "abc", selection: "1,2")
            defer { f.stop() }
            let editor = try f.focus()
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: editor.selectedRange())
            f.apply(value: "pending", selection: "0,2")
            f.apply(value: "latest", selection: "2,3")
            try check(f.editing.waiting && editor.hasMarkedText(), "The marked text must defer app writes.")
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                 replacementRange: editor.markedRange())
            f.blur()
            try MainLoop.wait { f.host.pending.posted == 0 }
            let field = try require(f.node.view as? NSTextField, "Expected a field after blur.")
            try check(f.editor == nil && field.stringValue == "latest" && !f.editing.waiting && f.events.isEmpty,
                      "Blur before the deferred callback should keep the app value without reporting a cancelled mark.")
            let again = try f.focus()
            try check(again.selectedRange() == NSRange(location: 2, length: 1), "The last selection should win.")
        },
        Case("TextEditingTests.blurWithActiveMark") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "abc", selection: "1,2")
            defer { f.stop() }
            let editor = try f.focus()
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: editor.selectedRange())
            f.apply(value: "pending", selection: "0,2")
            try check(f.editing.waiting && editor.hasMarkedText() && f.events.isEmpty,
                      "The marked text must defer app writes.")
            f.blur()
            try MainLoop.wait { f.host.pending.posted == 0 }
            let field = try require(f.node.view as? NSTextField, "Expected a field after blur.")
            try check(f.editor == nil && field.stringValue == "pending" && !f.editing.waiting,
                      "Leaving the field should reconcile its latest value.")
            try check(f.events.count == 1 && f.events[0].name == "edit" && f.events[0].payload == "2,2\naにc",
                      "AppKit's commit on focus loss should produce a single edit.")
        },
        Case("TextEditingTests.refocusBeforeCompositionCleanup") {
            for cancel in [true, false] {
                let f = try TextFieldFixture(kind: "ui-text-field", value: "abc", selection: "1,2")
                defer { f.stop() }
                let editor = try f.focus()
                editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: editor.selectedRange())
                f.apply(value: "pending", selection: "0,2")
                if cancel {
                    editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                         replacementRange: editor.markedRange())
                }
                f.blur()
                let field = try require(f.node.view as? NSTextField, "Expected a field after blur.")
                try check(f.window.makeFirstResponder(field), "The field must accept immediate refocus.")
                try MainLoop.wait { f.host.pending.posted == 0 }
                let active = try require(f.editor, "The field must still be focused.")
                try check(active.string == "pending" && active.selectedRange() == NSRange(location: 0, length: 2)
                          && !f.editing.waiting && f.events.count == (cancel ? 0 : 1),
                          "Refocus after a \(cancel ? "cancellation" : "commit") shows \(active.string) at \(active.selectedRange()), and the app heard \(f.events).")
            }
        },
        Case("TextEditingTests.canonicalSpellingChangesOffsets") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "é", selection: "1,1")
            defer { f.stop() }
            let editor = try f.focus()
            f.apply(value: "e\u{0301}", selection: "2,2", selectionFirst: true)
            try check(editor.string.utf16.count == 2 && editor.selectedRange().location == 2,
                      "An equivalent spelling can still change the number of scalars.")
            try check(f.events.isEmpty, "A batch should not leak selection events.")
        },
        Case("TextEditingTests.aNewTextAreaShowsItsSelection") {
            let text = (0..<60).map { "Line \($0)" }.joined(separator: "\n")
            for (selection, isEnd) in [("0,0", false), ("400,400", true)] {
                let host = HostSplitTests.makeHost(deferredWindow: true)
                defer { host.stop() }
                var batch = [UInt8(0)] + AlertTests.elem("ui-text-area", 1, in: 0)
                for (name, value) in [("height", "fixed:100"), ("value", text), ("selection", selection)] { batch += AlertTests.attr(name, value, at: 1) }
                host.apply(batch)
                let scroll = try require(host.node(1).view as? NSScrollView, "Expected a text area.")
                try check((scroll.documentVisibleRect.minY > 200) == isEnd && host.unseenText.isEmpty,
                          "A new text area with its selection at \(selection) shows \(scroll.documentVisibleRect).")
            }
        },
    ]
}
