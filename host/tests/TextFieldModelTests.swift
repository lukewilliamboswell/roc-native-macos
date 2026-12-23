import AppKit
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum TextFieldModelTests {
    static let model = "text_field"

    private struct Selection: Equatable {
        let start: Int
        let end: Int

        init(_ start: Int, _ end: Int? = nil) {
            self.start = start
            self.end = end ?? start
        }

        init(_ value: ItfValue?) throws {
            guard case .record(let fields) = value, fields.count == 2,
                  let start = fields["start"]?.int, let end = fields["end"]?.int,
                  start >= 0, end >= 0 else {
                throw ItfProblem("Expected a text selection with nonnegative start and end.")
            }
            self.init(start, end)
        }

        init(_ range: NSRange) {
            self.init(range.location, NSMaxRange(range))
        }

        var word: String { "\(start),\(end)" }
        var itf: ItfValue { .record(["start": .int(start), "end": .int(end)]) }

        func inText(_ text: String) -> NSRange {
            // The model alphabet is ASCII, so the scalar and UTF-16 offsets agree.
            let count = text.utf16.count
            let lower = min(count, min(start, end))
            let upper = min(count, max(start, end))
            return NSRange(location: lower, length: upper - lower)
        }
    }

    private struct State {
        let fields: [String: ItfValue]

        init(_ step: ItfTrace.State) throws {
            guard case .record(let envelope) = step.values, case .record(let fields) = envelope["state"] else {
                throw ItfProblem("Missing text field model state.")
            }
            self.fields = fields
        }

        func text(_ key: String) throws -> String {
            guard case .text(let value) = fields[key] else { throw ItfProblem("Expected text for \(key).") }
            return value
        }

        func integer(_ key: String) throws -> Int {
            guard let value = fields[key]?.int else { throw ItfProblem("Expected an integer for \(key).") }
            return value
        }
    }

    @MainActor
    private final class Run {
        let fixture: TextFieldFixture
        private var pendingValue: String?
        private var pendingSelection: Selection?
        private var selectionFirst = false
        private var reconciledDuringCallback = false
        private var beforeMark: String?

        init(value: String = "", selection: Selection? = Selection(0)) throws {
            fixture = try TextFieldFixture(kind: "ui-text-field", value: value, selection: selection?.word)
        }

        func editor() throws -> NSTextView {
            try require(fixture.editor, "Expected the active text field editor.")
        }

        func checkVisible(_ text: String, _ selection: Selection) throws {
            let editor = try editor()
            try check(editor.string == text, "Expected editor text \(String(reflecting: text)), got \(String(reflecting: editor.string)).")
            try check(Selection(editor.selectedRange()) == selection, "Expected selection \(selection.word), got \(Selection(editor.selectedRange()).word).")
            try check(fixture.window.firstResponder === editor, "The text editor lost first responder.")
        }

        func respond(_ text: String, _ selection: Selection) {
            fixture.respond(value: text, selection: selection.word)
        }

        func changeText(_ text: String) throws {
            let editor = try editor()
            let all = NSRange(location: 0, length: editor.string.utf16.count)
            // As AppKit does, so that Undo gets a step. `notifyChange` reports it.
            try check(editor.shouldChangeText(in: all, replacementString: text), "The editor refused the text.")
            editor.textStorage?.replaceCharacters(in: all, with: text)
            select(Selection(text.utf16.count), in: editor)
        }

        func select(_ selection: Selection, in editor: NSTextView) {
            editor.setSelectedRange(selection.inText(editor.string))
            fixture.editing.selected(editor, host: fixture.host)
        }

        func notifyChange() {
            fixture.editing.changed(host: fixture.host)
        }

        func mark() throws {
            let editor = try editor()
            beforeMark = editor.string
            editor.setMarkedText("~", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            try check(editor.hasMarkedText(), "AppKit did not keep the marked text.")
            notifyChange()
            try fixture.settle()
        }

        func commit(_ text: String) throws {
            let editor = try editor()
            let old = try require(beforeMark, "Expected a mark to commit.")
            try check(text.hasPrefix(old), "The model's commit must extend the text preceding the mark.")
            editor.insertText(String(text.dropFirst(old.count)), replacementRange: editor.markedRange())
            notifyChange()
            try fixture.settle()
            beforeMark = nil
        }

        func cancel() throws {
            let editor = try editor()
            _ = try require(beforeMark, "Expected a mark to cancel.")
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                 replacementRange: editor.markedRange())
            if editor.hasMarkedText() { editor.unmarkText() }
            try check(!editor.hasMarkedText(), "Cancelling composition left marked text active.")
            notifyChange()
            try fixture.settle()
            beforeMark = nil
        }

        func checkEvent(_ name: String, _ payload: String, at index: Int) throws {
            guard fixture.events.indices.contains(index) else {
                throw ItfProblem("No \(name) event at index \(index).")
            }
            let actual = fixture.events[index]
            try check(actual.name == name && actual.payload == payload,
                      "Expected \(name) \(String(reflecting: payload)), got \(actual.name) \(String(reflecting: actual.payload)).")
        }

        func checkEdit(_ text: String, _ selection: Selection, at index: Int) throws {
            try checkEvent("edit", "\(selection.word)\n\(text)", at: index)
        }

        func apply(_ text: String, _ selection: Selection) {
            fixture.apply(value: text, selection: selection.word)
        }

        private func stage(value: String? = nil, selection: Selection? = nil) {
            if let selection {
                if pendingValue == nil { selectionFirst = true }
                pendingSelection = selection
            }
            if let value { pendingValue = value }
        }

        private func reconcile() {
            if let value = pendingValue {
                fixture.apply(value: value, selection: pendingSelection?.word, selectionFirst: selectionFirst)
            } else if let selection = pendingSelection {
                fixture.apply(selection: selection.word)
            } else if !reconciledDuringCallback {
                fixture.editing.reconcile()
            }
            pendingValue = nil
            pendingSelection = nil
            selectionFirst = false
            reconciledDuringCallback = false
        }

        func perform(_ step: ItfTrace.State, dispatched: Bool, answeringWith response: State?) throws {
            if dispatched {
                if let response {
                    respond(try response.text("valueAttr"), try Selection(response.fields["selectionAttr"]))
                }
                reconciledDuringCallback = true
            }
            var picks = step.picks
            func text(_ name: String) throws -> String {
                guard case .text(let value) = picks.removeValue(forKey: name) else {
                    throw ItfProblem("Missing text pick \(name).")
                }
                return value
            }
            func selection(_ name: String) throws -> Selection {
                try Selection(picks.removeValue(forKey: name))
            }
            switch step.action {
            case "init", "removed", "engineAccepts", "engineIgnores": break
            case "applyValue": stage(value: try text("value"))
            case "applySelection": stage(selection: try selection("selection"))
            case "engineWrites":
                stage(value: try text("writtenValue"), selection: try selection("writtenSelection"))
            case "reconcile": reconcile()
            case "beginEditing": _ = try fixture.focus()
            case "endEditing": fixture.blur()
            case "userChangesText": try changeText(text("text"))
            case "controlTextDidChange": notifyChange()
            case "selectionDidChange":
                let selection = try selection("movedSelection")
                let editor = try editor()
                if editor.hasMarkedText() { fixture.editing.selected(editor, host: fixture.host) }
                else { select(selection, in: editor) }
            case "engineRewrites":
                _ = try text("rewrittenValue")
                _ = try selection("rewrittenSelection")
            case "setMarkedText": try mark()
            case "unmarkText": try commit(text("committedText"))
            case "cancelMarkedText":
                reconciledDuringCallback = fixture.editing.waiting
                try cancel()
            case "removeNode": fixture.remove()
            default: throw ItfProblem("Unknown text field model action \(step.action).")
            }
            try check(picks.isEmpty, "Unexpected model picks after \(step.action).")
        }

        var observed: [String: ItfValue] {
            let editor = fixture.editor
            let field = fixture.node.view as? NSTextField
            return [
                "editorText": .text(editor?.string ?? field?.stringValue ?? ""),
                "editorSel": editor.map { Selection($0.selectedRange()).itf } ?? Selection(0).itf,
                "editing": .bool(editor != nil),
                "hasMarkedText": .bool(editor?.hasMarkedText() ?? false),
                "waiting": .bool(fixture.editing.waiting),
                "told": .record([
                    "text": .text(fixture.editing.toldText),
                    "selection": Selection(editor == nil ? NSRange(location: 0, length: 0) : fixture.editing.toldRange).itf,
                ]),
                "eventsSent": .int(fixture.events.count),
            ]
        }

        func compare(_ expected: State, after action: String) throws {
            let count = try expected.integer("eventsSent")
            try check(count == fixture.events.count, "Expected \(count) events, got \(fixture.events.count) after \(action).")
            if count > 0 {
                guard case .record(let event) = expected.fields["event"], case .text(let name) = event["name"],
                      case .record(let buffer) = event["buffer"], case .text(let text) = buffer["text"] else {
                    throw ItfProblem("Missing text field event.")
                }
                let range = try Selection(buffer["selection"])
                try checkEvent(name, name == "edit" ? "\(range.word)\n\(text)" : range.word, at: count - 1)
            }
            let actual = observed
            for key in ["editing", "hasMarkedText"] {
                try check(expected.fields[key] == actual[key], "Text field \(key) differs after \(action).")
            }
            // Host dispatch runs the engine turn and the reconcile synchronously.
            // Quint exposes those intermediate states so it can check their ordering.
            if expected.fields["alive"] == .bool(true), !reconciledDuringCallback {
                for key in ["editorText", "editorSel", "waiting", "told"] {
                    try check(expected.fields[key] == actual[key], "Text field \(key) differs after \(action).")
                }
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = try Run()
        defer { run.fixture.stop() }
        for index in trace.states.indices {
            let step = try trace.state(at: index)
            let expected = try State(step)
            try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                           problem: "Swift stopped during \(step.action)", expected: step.values.description,
                                           observed: .record(run.observed), stopped: true).description))
            do {
                let dispatched = expected.fields["awaitingEngine"] == .bool(true)
                var response: State?
                if dispatched, index + 1 < trace.states.count {
                    // The next model action is the engine's answer. Configure it
                    // before running the native callback that starts the turn.
                    let reply = try trace.state(at: index + 1)
                    if reply.action != "engineIgnores" { response = try State(reply) }
                }
                try run.perform(step, dispatched: dispatched, answeringWith: response)
                try run.compare(expected, after: step.action)
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: step.values.description, observed: .record(run.observed))
            }
        }
        return trace.states.count - 1
    }
}

extension TextFieldModelTests {
    static let cases: [Case] = [
        Case("TextFieldModelTests.acceptedEditWritesNothing") {
            try withReady { run in
                run.respond("abc", Selection(3))
                try run.changeText("abc")
                run.notifyChange()
                run.notifyChange()
                try run.checkVisible("abc", Selection(3))
                try run.checkEdit("abc", Selection(3), at: 0)
                try check(run.fixture.events.count == 1, "Accepted edits must dispatch once.")
            }
        },
        Case("TextFieldModelTests.rewriteSetsCaret") {
            try withReady { run in
                run.respond("abcd", Selection(1))
                try run.changeText("abc")
                run.notifyChange()
                try run.checkVisible("abcd", Selection(1))
                try run.checkEdit("abc", Selection(3), at: 0)
                try check(run.fixture.events.count == 1, "A host rewrite dispatched a second event.")
            }
        },
        Case("TextFieldModelTests.ignoredEditSnapsBack") {
            try withReady { run in
                try run.changeText("abc")
                run.notifyChange()
                try run.checkVisible("ab", Selection(2))
                try run.checkEdit("abc", Selection(3), at: 0)
                try check(run.fixture.events.count == 1, "An ignored edit dispatched more than once.")
            }
        },
        Case("TextFieldModelTests.selectionBeforeValueInBatch") {
            try withReady { run in
                run.fixture.apply(value: "abcd", selection: "4,4", selectionFirst: true)
                try run.checkVisible("abcd", Selection(4))
                try check(run.fixture.events.isEmpty, "A batch update dispatched an event.")
            }
        },
        Case("TextFieldModelTests.caretMoveCorrectedByApp") {
            try withReady { run in
                let editor = try run.editor()
                editor.setSelectedRange(Selection(0).inText(editor.string))
                NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: editor)
                try run.checkVisible("ab", Selection(2))
                try run.checkEvent("select", "0,0", at: 0)
                try check(run.fixture.events.count == 1, "An ignored selection dispatched more than once.")
            }
        },
        Case("TextFieldModelTests.writeWaitsForComposition") {
            try withReady { run in try deferClear(run) }
        },
        Case("TextFieldModelTests.commitIsHeardBeforeWaitingWrite") {
            try withReady { run in
                try deferClear(run)
                run.respond("abc", Selection(3))
                try run.commit("abc")
                try run.checkVisible("abc", Selection(3))
                try run.checkEdit("abc", Selection(3), at: 0)
                try check(run.fixture.events.count == 1 && !run.fixture.editing.waiting,
                          "Commit must dispatch once and settle the deferred update.")
            }
        },
        Case("TextFieldModelTests.cancelledCompositionAppliesWaitingWrite") {
            try withReady { run in
                try deferClear(run)
                try run.cancel()
                try run.checkVisible("", Selection(0))
                try check(run.fixture.events.isEmpty && !run.fixture.editing.waiting,
                          "Cancellation must apply the deferred update without dispatching an edit.")
            }
        },
        Case("TextFieldModelTests.timerWriteWhileEditing") {
            try withReady { run in
                run.apply("a", Selection(0))
                try run.checkVisible("a", Selection(0))
                try check(run.fixture.events.isEmpty, "A timer's write dispatched an event.")
            }
        },
        Case("TextFieldModelTests.removedWhileComposing") {
            try withReady { run in
                try deferClear(run)
                run.fixture.remove()
                try check(run.fixture.node.view?.window == nil && run.fixture.host.textEditing(run.fixture.node) == nil,
                          "Removing the field must discard pending reconciliation.")
                try check(run.fixture.events.isEmpty, "Removing the field dispatched a composition.")
            }
        },
        Case("TextFieldModelTests.seededWalk") { try seededWalk() },
    ]

    private static func withReady(_ body: (Run) throws -> Void) throws {
        let run = try Run(value: "ab", selection: Selection(2))
        defer { run.fixture.stop() }
        _ = try run.fixture.focus()
        try run.checkVisible("ab", Selection(2))
        try body(run)
    }

    private static func deferClear(_ run: Run) throws {
        try run.mark()
        run.notifyChange()
        try run.fixture.editing.selected(run.editor(), host: run.fixture.host)
        run.apply("", Selection(0))
        try run.checkVisible("ab~", Selection(3))
        try check(run.fixture.editing.waiting && run.fixture.events.isEmpty,
                  "A host write during composition must preserve the mark and dispatch nothing.")
    }

    private static func seededWalk() throws {
        var seed: UInt64 = 0x75ed_8263
        for caret in [false, true] {
            let run = try Run(value: "ab", selection: caret ? Selection(2) : nil)
            defer { run.fixture.stop() }
            let editor = try run.fixture.focus()
            var value = "ab"
            var walk = Coverage()
            for _ in 0..<50 {
                seed = seed &* 6364136223846793005 &+ 1
                let choice = Int((seed >> 24) % 6)
                walk.reach("choice \(choice)")
                let next = String((seed >> 32) % 1009)
                let count = run.fixture.events.count
                if choice == 0 {
                    value = next
                    run.fixture.apply(value: value, selection: caret ? Selection(value.count).word : nil)
                    try check(run.fixture.events.count == count, "An external write dispatched.")
                } else if choice == 1 || choice == 2 {
                    if caret { run.apply(value, Selection(value.count)) }
                    editor.setSelectedRange(Selection(value.count).inText(value))
                    try run.mark()
                    run.notifyChange()
                    run.fixture.apply(value: "", selection: caret ? "0,0" : nil)
                    try check(editor.string == value + "~" && run.fixture.editing.waiting,
                              "A write interrupted a marked edit.")
                    try check(run.fixture.events.count == count, "Marked text reached the engine.")
                    if choice == 1 {
                        try run.cancel()
                        value = ""
                    } else {
                        value += "c"
                        run.fixture.respond(value: value, selection: caret ? Selection(value.count).word : nil)
                        try run.commit(value)
                        if caret { try run.checkEdit(value, Selection(value.count), at: count) }
                        else { try run.checkEvent("input", value, at: count) }
                    }
                    try check(!run.fixture.editing.waiting, "Composition ended with an unreconciled write.")
                    try check(run.fixture.events.count == count + (choice == 2 ? 1 : 0),
                              "The editor dispatched an unexpected number of events while unmarking.")
                } else {
                    let typed = next == value ? next + "x" : next
                    if choice == 3 {
                        run.fixture.respond(value: typed, selection: caret ? Selection(typed.count).word : nil)
                        value = typed
                    } else if choice == 5 {
                        value = "rewritten"
                        run.fixture.respond(value: value, selection: caret ? "2,2" : nil)
                    }
                    try run.changeText(typed)
                    run.notifyChange()
                    run.notifyChange()
                    if caret { try run.checkEdit(typed, Selection(typed.count), at: count) }
                    else { try run.checkEvent("input", typed, at: count) }
                    try check(run.fixture.events.count == count + 1, "The delegate sent a duplicate edit.")
                }
                try check(editor.string == value && run.fixture.window.firstResponder === editor,
                          "The settled editor did not retain focus and show the engine value.")
            }
            try walk.requireAll((0..<6).map { "choice \($0)" })
        }
    }
}
