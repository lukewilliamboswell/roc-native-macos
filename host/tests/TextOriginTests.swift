import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// However the text of a control changes, the app gets it once, as an edit.
@MainActor
enum TextOriginTests {
    private static let control: UInt32 = 10, button: UInt32 = 20, other: UInt32 = 30
    private static let kinds = ["ui-text-field", "ui-secure-field", "ui-search-field", "ui-combo-box", "ui-text-area"]

    static let cases: [Case] = [
        Case("TextOriginTests.undoAndRedoAreEdits") {
            for kind in kinds {
                try with(kind) { host, editor in
                    type("x", in: editor)
                    try run("Undo", in: host)
                    try check(editor.string == "one two", "\(kind): Undo left \(editor.string).")
                    try settle(host)
                    try run("Redo", in: host)
                    try settle(host)
                    try expect(["one twox", "one two", "one twox"], "\(kind) hid Undo or Redo")
                }
            }
        },
        Case("TextOriginTests.everyOriginIsOneEdit") {
            for kind in kinds {
                try with(kind) { host, editor in
                    for (name, change) in origins where kind != "ui-secure-field" || name == "delete" {
                        host.apply([0] + AlertTests.attr("value", "one two", at: control))
                        editor.setSelectedRange(NSRange(location: 7, length: 0))
                        AlertTests.events.removeAll()
                        try change(editor)
                        try settle(host)
                        try check(editor.string != "one two", "\(kind): \(name) changed nothing.")
                        try expect([editor.string], "\(kind): \(name)")
                    }
                }
            }
        },
        // The caret stays, so AppKit announces no new selection.
        Case("TextOriginTests.aChangeThatNothingReportsIsAnEdit") {
            for kind in ["ui-text-field", "ui-text-area"] {
                try with(kind) { host, editor in
                    editor.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 3), with: "ONE")
                    try settle(host)
                    try expect(["ONE two"], "\(kind): a write to the storage")
                }
            }
        },
        Case("TextOriginTests.aClickFollowsUndo") {
            for kind in ["ui-text-field", "ui-text-area"] {
                try with(kind) { host, editor in
                    type("x", in: editor)
                    editor.undoManager?.undo()
                    try require(host.node(button).view as? NSButton, "Missing button.").performClick(nil)
                    try settle(host)
                    try expect(["one twox", "one two", "click"], "\(kind): a click after Undo")
                }
            }
        },
        Case("TextOriginTests.theAppsOwnTextIsNoEdit") {
            for kind in kinds {
                try with(kind) { host, editor in
                    host.apply([0] + AlertTests.attr("value", "from the app", at: control))
                    try settle(host)
                    try check(editor.string == "from the app", "\(kind) shows \(editor.string).")
                    try expect([], "\(kind): the app's text")
                }
            }
        },
        Case("TextOriginTests.aCorrectionIsNoEdit") {
            for kind in kinds {
                try with(kind) { host, editor in
                    let caps = { (event: QueuedEvent) in
                        event.node == control ? [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self).uppercased(), at: control) : []
                    }
                    AlertTests.answer = caps
                    type("x", in: editor)
                    try check(editor.string == "ONE TWOX", "\(kind) shows \(editor.string).")
                    try settle(host)
                    try expect(["one twox"], "\(kind): a correction in the edit's own turn")
                    // The app changes the text while an edit has not been heard.
                    AlertTests.events.removeAll()
                    AlertTests.answer = nil
                    editor.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 3), with: "two")
                    host.apply([0] + AlertTests.attr("value", "from the app", at: control))
                    try settle(host)
                    try check(!AlertTests.events.contains { $0.payload == Array("from the app".utf8) }, "\(kind) sent the app its own text.")
                    try expect(["two TWOX"], "\(kind): an edit that waited while the app changed the text")
                }
            }
        },
        Case("TextOriginTests.unfinishedCompositionIsNotHeard") {
            for kind in kinds where kind != "ui-secure-field" {
                try with(kind) { host, editor in
                    for text in ["n", "に", "にほ"] {
                        let marked = editor.markedRange()
                        editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                             replacementRange: marked.location == NSNotFound ? editor.selectedRange() : marked)
                        try settle(host)
                        try expect([], "\(kind): composing \(text)")
                    }
                    editor.insertText("日本", replacementRange: editor.markedRange())
                    try settle(host)
                    try expect(["one two日本"], "\(kind): the finished composition")
                }
            }
        },
        // The two fields share one editor.
        Case("TextOriginTests.anEditStaysWithItsField") {
            let other = control + 1
            let batch = [control, other].flatMap { id in
                AlertTests.elem("ui-text-field", id, in: 0) + AlertTests.attr("value", "one two", at: id) + listen("input", id, at: id)
            }
            try mounted(batch) { host, editor in
                type("x", in: editor)
                editor.undoManager?.undo()
                try check(host.primaryWindow.focus(host.node(other)), "The other field did not take focus.")
                let next = try require(host.primaryWindow.window.firstResponder as? NSTextView, "The other field has no editor.")
                next.insertText("y", replacementRange: NSRange(location: 7, length: 0))
                try settle(host)
                let seen = AlertTests.events.map { "\($0.node) " + String(decoding: $0.payload, as: UTF8.self) }
                try check(seen == ["10 one twox", "10 one two", "11 one twoy"], "The app heard \(seen).")
            }
        },
        // The turn of the first edit brings a value for the second control.
        Case("TextOriginTests.anAnswerLeavesAnotherEditAlone") {
            let other = control + 1
            let batch = [("ui-text-field", control), ("ui-text-area", other)].flatMap { kind, id in
                AlertTests.elem(kind, id, in: 0) + AlertTests.attr("value", "one two", at: id) + listen("input", id, at: id)
            }
            try mounted(batch) { host, editor in
                AlertTests.answer = { event in
                    [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: event.node)
                        + (event.node == control ? AlertTests.attr("value", "from the app", at: other) : [])
                }
                let area = try require((host.node(other).view as? NSScrollView)?.documentView as? NSTextView, "Missing text area.")
                editor.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 3), with: "ONE")
                area.textStorage?.replaceCharacters(in: NSRange(location: 4, length: 3), with: "TWO")
                try settle(host)
                let seen = AlertTests.events.map { "\($0.node) " + String(decoding: $0.payload, as: UTF8.self) }
                try check(seen == ["10 ONE two", "11 one TWO"] && area.string == "one TWO",
                          "The app heard \(seen), and the area shows \(area.string).")
            }
        },
        // What Undo left is told before an input method composes over it.
        Case("TextOriginTests.aCompositionFollowsUndo") {
            for kind in ["ui-text-field", "ui-text-area"] {
                for text in ["", "日本"] {
                    try with(kind) { host, editor in
                        type("x", in: editor)
                        try settle(host)
                        editor.undoManager?.undo()
                        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
                        try check(editor.hasMarkedText(), "\(kind): telling the app about Undo ended the composition.")
                        try settle(host)
                        try expect(["one twox", "one two"], "\(kind): Undo before a composition")
                        if text.isEmpty {
                            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.markedRange())
                        } else {
                            editor.insertText(text, replacementRange: editor.markedRange())
                        }
                        try settle(host)
                        try expect(["one twox", "one two"] + (text.isEmpty ? [] : ["one two日本"]), "\(kind): the end of the composition")
                        try check(editor.string == "one two" + text, "\(kind) shows \(editor.string).")
                    }
                }
            }
        },
        Case("TextOriginTests.aCompositionFollowsUndoInATokenField") {
            let batch = AlertTests.elem("ui-token-field", control, in: 0) + AlertTests.attr("tokens", "a\nb", at: control)
                + listen("typing", control, at: control)
            for text in ["", "日"] {
                try mounted(batch) { host, editor in
                    type("c", in: editor)
                    try settle(host)
                    editor.undoManager?.undo()
                    editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
                    try check(editor.hasMarkedText(), "Telling the app about Undo ended the composition.")
                    editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                         replacementRange: editor.markedRange())
                    if !text.isEmpty { editor.unmarkText() }
                    try settle(host)
                    try expect(["c", ""] + (text.isEmpty ? [] : [text]), "Undo before a composition")
                }
            }
        },
        // The first edit's turn lets AppKit take another click.
        Case("TextOriginTests.aClickFollowsEveryEditBeforeIt") { try aClickFollowsEveryEditBeforeIt() },
        // A grid drops the views of a tile that has scrolled away, and keeps its nodes.
        Case("TextOriginTests.anEditInAReleasedTileIsCounted") { try anEditInAReleasedTileIsCounted() },
        // No control answers for this note, so nothing else would ever take it.
        Case("TextOriginTests.aNoteWithoutAControlIsCounted") {
            try AlertTests.withHost { host in
                let before = host.primaryWindow.work.inputIgnored
                host.expectEdit(of: host.root)
                try settle(host)
                let ignored = host.primaryWindow.work.inputIgnored - before
                try check(host.unheardText.isEmpty && ignored == 1, "\(ignored) edits counted as ignored.")
            }
        },
        // An input method is leaving, and its text is not settled yet.
        Case("TextOriginTests.undoAfterACompositionLosesTheFocus") {
            for cancelled in [true, false] {
                try with("ui-text-area") { host, editor in
                    type("x", in: editor)
                    try settle(host)
                    editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
                    if cancelled {
                        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.markedRange())
                    }
                    _ = host.primaryWindow.window.makeFirstResponder(nil)
                    let before = editor.string, undo = try require(editor.undoManager, "The area has no undo manager.")
                    // The first Undo can take back only the text that was composed and cancelled.
                    for _ in 0..<2 where editor.string == before { undo.undo() }
                    let after = editor.string
                    try check(after != before, "Undo changed nothing in \(before).")
                    try settle(host)
                    let heard = AlertTests.events.last.map { String(decoding: $0.payload, as: UTF8.self) }
                    try check(heard == after && editor.string == after,
                              "Undo left \(after), the area shows \(editor.string), and the app heard \(heard ?? "nothing").")
                }
            }
        },
        // AppKit can change an editor to TextKit 1 at any time, for good.
        Case("TextOriginTests.anEditorWithTextKit1") {
            for kind in ["ui-text-field", "ui-text-area"] {
                try with(kind) { host, editor in
                    _ = editor.layoutManager
                    try check(editor.textLayoutManager == nil, "\(kind) still uses TextKit 2.")
                    editor.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 3), with: "ONE")
                    try settle(host)
                    try expect(["ONE two"], "\(kind): a write to the storage")
                    type("x", in: editor)
                    try settle(host)
                    try expect(["ONE two", "ONE twox"], "\(kind): a letter")
                    editor.undoManager?.undo()
                    try settle(host)
                    try expect(["ONE two", "ONE twox", "ONE two"], "\(kind): Undo")
                }
            }
        },
        // The app changes the tokens before it has heard that Undo brought one back.
        // Undo takes back what the person did, which was to delete the b, and not
        // what the app did.
        Case("TextOriginTests.undoKeepsTheNewTokensOfTheApp") {
            let batch = AlertTests.elem("ui-token-field", control, in: 0) + AlertTests.attr("tokens", "a\nb", at: control)
                + listen("change", control, at: control)
            for accepts in [true, false] {
                try mounted(batch) { host, editor in
                    let field = try require(host.node(control).view as? TokenField, "Missing token field.")
                    AlertTests.answer = { event in
                        [0] + AlertTests.attr("tokens", String(decoding: event.payload, as: UTF8.self), at: control)
                    }
                    editor.deleteBackward(nil)
                    try settle(host)
                    try expect(["a"], "Delete")
                    try check(field.committed == ["a"], "Delete left \(field.committed).")
                    // Tokens that the app refuses come back by themselves.
                    if !accepts { AlertTests.answer = { _ in [] } }
                    AlertTests.events.removeAll()
                    editor.undoManager?.undo()
                    try check(field.committed == ["a", "b"], "Undo left \(field.committed).")
                    host.apply([0] + AlertTests.attr("tokens", "x", at: control))
                    try settle(host)
                    try expect(["x\nb"], "Undo with new tokens")
                    let wanted = accepts ? ["x", "b"] : ["x"]
                    try check(field.committed == wanted, "The field shows \(field.committed) and not \(wanted).")
                }
            }
        },
        Case("TextOriginTests.anEditOfARemovedControlCountsInItsWindow") { try anEditOfARemovedControlCountsInItsWindow() },
        Case("TextOriginTests.anEditOfARemovedControlIsCounted") {
            for kind in ["ui-text-field", "ui-text-area", "ui-token-field"] {
                let batch = AlertTests.elem(kind, control, in: 0)
                    + AlertTests.attr(kind == "ui-token-field" ? "tokens" : "value", kind == "ui-token-field" ? "a" : "one two", at: control)
                    + listen(kind == "ui-token-field" ? "typing" : "input", control, at: control)
                for undone in [true, false] {
                    try mounted(batch) { host, editor in
                        type("x", in: editor)
                        try settle(host)
                        AlertTests.events.removeAll()
                        if undone { editor.undoManager?.undo() }
                        let before = host.primaryWindow.work.inputIgnored
                        host.apply([0] + AlertTests.remove(control))
                        try settle(host)
                        let ignored = host.primaryWindow.work.inputIgnored - before
                        try check(ignored == (undone ? 1 : 0) && AlertTests.events.isEmpty,
                                  "\(kind): \(ignored) edits counted as ignored, and the app heard \(AlertTests.events).")
                    }
                }
            }
        },
        Case("TextOriginTests.undoInATokenFieldIsHeard") {
            let batch = AlertTests.elem("ui-token-field", control, in: 0) + AlertTests.attr("tokens", "a\nb", at: control)
                + listen("typing", control, at: control) + listen("change", control + 1, at: control)
            try mounted(batch) { host, editor in
                editor.insertText("c", replacementRange: editor.selectedRange())
                try settle(host)
                editor.undoManager?.undo()
                try settle(host)
                try expect(["c", ""], "Undo of a draft")
            }
        },
        // A label sends its text when the edit ends, so Undo is part of that.
        Case("TextOriginTests.undoInALabelIsPartOfItsEdit") {
            let batch = AlertTests.elem("ui-editable-text", control, in: 0) + AlertTests.attr("value", "one two", at: control)
                + listen("commit", control, at: control)
            try mounted(batch) { host, editor in
                editor.insertText("three", replacementRange: NSRange(location: 0, length: 3))
                editor.breakUndoCoalescing()
                // AppKit groups what one pass of the run loop does.
                _ = RunLoop.main.run(mode: .default, before: .distantPast)
                editor.insertText("x", replacementRange: NSRange(location: 0, length: 0))
                editor.undoManager?.undo()
                _ = host.primaryWindow.window.makeFirstResponder(nil)
                try settle(host)
                try expect(["three two"], "The commit after Undo")
            }
        },
        // The test turns on what the person may have turned off on this Mac.
        Case("TextOriginTests.aTextStaysAsTyped") {
            for kind in ["ui-text-field", "ui-search-field", "ui-combo-box", "ui-token-field", "ui-text-area"] {
                try aTextStaysAsTyped(kind)
            }
        },
    ]

    private static func aTextStaysAsTyped(_ kind: String) throws {
        let tokens = kind == "ui-token-field", keys = "\"a\" -- b "
        let batch = AlertTests.elem(kind, control, in: 0) + AlertTests.attr(tokens ? "tokens" : "value", "", at: control)
            + listen(tokens ? "typing" : "input", control, at: control)
            + AlertTests.elem("ui-text-field", other, in: 0) + AlertTests.attr("value", "", at: other)
        try mounted(batch) { host, editor in
            editor.isAutomaticQuoteSubstitutionEnabled = true
            editor.isAutomaticDashSubstitutionEnabled = true
            let node = host.node(control), owner = try require(host.window(of: node), "The control has no window.")
            if editor.isFieldEditor {
                // The fields of a window share an editor, and each may complete words or not.
                try check(owner.focus(host.node(other)), "The other field did not take focus.")
            }
            let usual = editor.enabledTextCheckingTypes, spaces = editor.smartInsertDeleteEnabled
            try check(owner.focus(node), "The control did not take focus back.")
            try press(keys, in: editor)
            try MainLoop.wait { editor.string == "“a” — b " }
            host.setAttr(node, "substitutions", "off")
            editor.selectAll(nil)
            try press(keys, in: editor)
            try settle(host)
            for _ in 0..<10 { MainLoop.turn() }
            try check(editor.string == keys, "\(kind): the typed text became \(editor.string).")
            if editor.isFieldEditor {
                try check(owner.focus(host.node(other)), "The other field did not take focus.")
            } else {
                host.setAttr(node, "substitutions", nil)
            }
            try check(editor.enabledTextCheckingTypes == usual && editor.smartInsertDeleteEnabled == spaces,
                      "\(kind): the text has the checks \(editor.enabledTextCheckingTypes) \(editor.smartInsertDeleteEnabled), not \(usual) \(spaces).")
            guard editor.isFieldEditor else { return }
            try check(owner.focus(node), "The control did not take focus again.")
            let again = try require(owner.window.firstResponder as? NSTextView, "The control has no editor.")
            try check(again.enabledTextCheckingTypes == 0 && !again.smartInsertDeleteEnabled, "\(kind): a later edit has the person's settings.")
        }
    }

    /// Keys, because AppKit substitutes nothing in a text that a program inserts.
    private static func press(_ text: String, in editor: NSTextView) throws {
        for key in text.map(String.init) {
            editor.keyDown(with: try require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: editor.window?.windowNumber ?? 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 0), "No key event."))
        }
    }

    private static func anEditInAReleasedTileIsCounted() throws {
        for kind in ["ui-text-field", "ui-text-area", "ui-token-field"] {
            try AlertTests.withHost { host in
                let tokens = kind == "ui-token-field"
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-tiles", 1, in: 0) + AlertTests.attr("tile-size", "80 24", at: 1)
                batch += AlertTests.elem("ui-tile", 2, in: 1)
                batch += AlertTests.elem(kind, control, in: 2)
                batch += AlertTests.attr(tokens ? "tokens" : "value", tokens ? "a" : "one two", at: control)
                batch += listen(tokens ? "change" : "input", control, at: control)
                host.apply(batch, layout: false)
                host.realize(host.node(2))
                let node = host.node(control)
                if let area = (node.view as? NSScrollView)?.documentView as? NSTextView {
                    area.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 3), with: "ONE")
                } else {
                    // A field without the focus has no storage to observe.
                    try require(node.view as? NSTextField, "Missing field.").stringValue = "ONE two"
                    host.expectEdit(of: node)
                }
                let before = host.primaryWindow.work.inputIgnored
                host.releaseTileViews(host.node(2))
                try settle(host)
                let ignored = host.primaryWindow.work.inputIgnored - before
                try check(host.unheardText.isEmpty && ignored == 1 && AlertTests.events.isEmpty,
                          "\(kind): \(ignored) edits counted as ignored, and the app heard \(AlertTests.events).")
            }
        }
    }

    private static func anEditOfARemovedControlCountsInItsWindow() throws {
        let sheet: UInt32 = 40
        for kind in ["ui-text-field", "ui-text-area", "ui-token-field"] {
            let tokens = kind == "ui-token-field"
            var batch = AlertTests.elem("ui-sheet", sheet, in: 0)
            batch += AlertTests.elem("ui-vstack", sheet + 1, in: sheet)
            batch += AlertTests.elem(kind, control, in: sheet + 1)
            batch += AlertTests.attr(tokens ? "tokens" : "value", tokens ? "a" : "one two", at: control)
            batch += listen(tokens ? "typing" : "input", control, at: control)
            try mounted(batch) { host, editor in
                let owner = try require(host.window(of: host.node(control)), "The control has no window.")
                try check(owner !== host.primaryWindow, "The control is not in the sheet.")
                type("x", in: editor)
                try settle(host)
                editor.undoManager?.undo()
                let before = (owner.work.inputIgnored, host.primaryWindow.work.inputIgnored)
                host.apply([0] + AlertTests.remove(control))
                let counted = (owner.work.inputIgnored - before.0, host.primaryWindow.work.inputIgnored - before.1)
                try check(counted == (1, 0), "\(kind): the sheet counted \(counted.0) and the main window \(counted.1).")
            }
        }
    }

    private static func aClickFollowsEveryEditBeforeIt() throws {
        let other = control + 1, answer = control + 2
        var batch: [UInt8] = []
        for (kind, id) in [("ui-text-field", control), ("ui-text-area", other), ("ui-text-area", answer)] {
            batch += AlertTests.elem(kind, id, in: 0)
            batch += AlertTests.attr("value", "one two", at: id)
            batch += listen("input", id, at: id)
        }
        try mounted(batch) { host, editor in
            let area = try require((host.node(other).view as? NSScrollView)?.documentView as? NSTextView, "Missing text area.")
            let done = try require(host.node(button).view as? NSButton, "Missing button.")
            let written = try require((host.node(answer).view as? NSScrollView)?.documentView as? NSTextView, "Missing text area.")
            AlertTests.answer = { event in
                guard event.node != button else { return [] }
                return [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: event.node)
                    + (event.node == control ? AlertTests.attr("value", "written", at: answer) : [])
            }
            // The page takes the first edit's reply when this one is clicked.
            let clicks = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                                object: written.textStorage, queue: nil) { _ in
                MainActor.assumeIsolated { done.performClick(nil) }
            }
            defer { NotificationCenter.default.removeObserver(clicks) }
            editor.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 3), with: "ONE")
            area.textStorage?.replaceCharacters(in: NSRange(location: 4, length: 3), with: "TWO")
            try settle(host)
            try expect(["ONE two", "one TWO", "click"], "A click in the turn of the first edit")
            try check(written.string == "written", "The app's own text is \(written.string).")
        }
    }

    private static let origins: [(String, (NSTextView) throws -> Void)] = [
        ("transpose", { editor in
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            editor.transpose(nil)
        }),
        ("delete", { editor in editor.deleteBackward(nil) }),
        ("change of case", { editor in
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            editor.uppercaseWord(nil)
        }),
        ("spelling correction", { editor in
            editor.setSelectedRange(NSRange(location: 0, length: 3))
            editor.changeSpelling(NSButton(title: "won", target: nil, action: nil))
        }),
        // What an automatic substitution does.
        ("substitution", { editor in
            let range = NSRange(location: 0, length: 3)
            guard editor.shouldChangeText(in: range, replacementString: "1") else { return }
            editor.replaceCharacters(in: range, with: "1")
            editor.didChangeText()
        }),
        ("completion", { editor in
            editor.insertCompletion("only", forPartialWordRange: NSRange(location: 0, length: 3),
                                    movement: NSTextMovement.return.rawValue, isFinal: true)
        }),
        // What Paste and a drop from outside do with their pasteboard.
        ("pasteboard", { editor in
            let board = Clipboard.ownBoard()
            defer { board.releaseGlobally() }
            board.clearContents()
            board.setString("drop", forType: .string)
            try check(editor.readSelection(from: board, type: .string), "The editor refused plain text.")
        }),
        // Dictation and input methods.
        ("composition", { editor in
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
            editor.unmarkText()
        }),
    ]

    private static func with(_ kind: String, _ run: (Host, NSTextView) throws -> Void) throws {
        let batch = AlertTests.elem(kind, control, in: 0) + AlertTests.attr("value", "one two", at: control)
            + listen("input", control, at: control)
        try mounted(batch, run)
    }

    /// The app takes every text as it is.
    private static func mounted(_ batch: [UInt8], _ run: (Host, NSTextView) throws -> Void) throws {
        try AlertTests.withHost(deferredWindow: false) { host in
            AlertTests.answer = { event in
                guard event.node == control, host.node(control).attrs["value"] != nil else { return [] }
                return [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: control)
            }
            host.apply(commandBatch(batch, AlertTests.elem("ui-button", button, in: 0),
                                    AlertTests.text("Done", button + 1, in: button), listen("click", button, at: button)))
            let owner = try require(host.window(of: host.node(control)), "The control has no window.")
            try check(owner.focus(host.node(control)), "The control did not take focus.")
            try settle(host)
            let editor = try require(owner.window.firstResponder as? NSTextView, "The control has no editor.")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            AlertTests.events.removeAll()
            try run(host, editor)
        }
    }

    private static func type(_ text: String, in editor: NSTextView) {
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
    }

    private static func item(_ title: String) -> NSMenuItem {
        NSMenuItem(title: title, action: NSSelectorFromString(title.lowercased() + ":"), keyEquivalent: "")
    }

    /// The item of the Edit menu, sent to the window as AppKit does.
    private static func run(_ title: String, in host: Host) throws {
        let commands = SpecMenuCommands(window: host.primaryWindow.window), chosen = item(title)
        try check(commands.isAvailable(chosen) && commands.perform(chosen), "\(title) is not available.")
    }

    private static func settle(_ host: Host) throws { try MainLoop.wait { host.pending.posted == 0 } }

    private static func listen(_ event: String, _ handler: UInt32, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, event)
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    private static func expect(_ wanted: [String], _ message: String) throws {
        let seen = AlertTests.events.map { $0.node == button ? "click" : String(decoding: $0.payload, as: UTF8.self) }
        try check(seen == wanted, "\(message): the app heard \(seen) and not \(wanted).")
    }
}
