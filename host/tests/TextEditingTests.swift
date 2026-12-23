import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum TextEditingTests {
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
                    try check(editor.string == shown && editor.undoManager?.canUndo == (shown == "axybc"),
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
        Case("TextEditingTests.rewritePreservesStyleAndClearsUndo") {
            let f = try TextFieldFixture(kind: "ui-text-area", value: "abc", selection: nil)
            defer { f.stop() }
            let editor = try f.focus()
            let font = NSFont.boldSystemFont(ofSize: 21)
            let color = NSColor.systemRed
            editor.typingAttributes = [.font: font, .foregroundColor: color]
            f.respond(value: "abcd")
            editor.insertText("d", replacementRange: NSRange(location: 3, length: 0))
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
    ]
}
