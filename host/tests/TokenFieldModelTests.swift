import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum TokenFieldModelTests {
    static let model = "token_field"

    private enum Presentation { case inline, labeled, labeledPopover, popover, sheet, statusBar, document }

    @MainActor
    private final class Fixture {
        private static weak var active: Fixture?
        let host: Host
        let node: Node
        let field: TokenField
        var delegate: TokenFieldKind {
            get throws { try require(field.delegate as? TokenFieldKind, "The token field lost its delegate.") }
        }
        var reply: (([String]) -> [UInt8])?
        var typingReply: ((String) -> [UInt8])?
        var requests: [[String]] = []
        var typing: [String] = []
        /// What a click on the button of `addButton` does to the page.
        var clickReply: [UInt8] = []
        /// How many token requests the app had heard at each click.
        var clicks: [Int] = []
        var submits = 0
        var cancellations = 0
        private var stub: EngineStubResults
        private var kept: [RocList] = []

        init(_ tokens: [String] = ["a", "b"], presentation: Presentation = .inline, edited: Bool = false) throws {
            host = HostSplitTests.makeHost(deferredWindow: presentation == .inline || presentation == .labeled)
            var batch: [UInt8] = [0]
            if presentation != .inline && presentation != .labeled && presentation != .document {
                let owner = host.primaryWindow
                owner.sheetPresenter = presentation == .sheet ? NativeSheets() : nil
                owner.window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
                owner.window.makeKeyAndOrderFront(nil)
            }
            switch presentation {
            case .inline, .labeled: break
            case .popover, .labeledPopover:
                batch += AlertTests.elem("ui-popover", 20, in: 0)
                batch += AlertTests.attr("presentation", "presented", at: 20)
                batch += AlertTests.elem("ui-popover-anchor", 21, in: 20)
                batch += AlertTests.elem("ui-button", 22, in: 21)
                batch += AlertTests.attr("width", "fixed:80", at: 22)
            case .sheet:
                batch += AlertTests.elem("ui-sheet", 20, in: 0)
                batch += Self.listener(20, "cancel", 4)
            case .statusBar, .document:
                if presentation == .document {
                    batch += AlertTests.elem("ui-windows", 28, in: 0)
                    batch += AlertTests.elem("ui-window", 30, in: 28)
                    batch += Self.listener(30, "close-request", 5)
                    batch += AlertTests.elem("ui-window", 40, in: 28)
                    batch += Self.listener(40, "close-request", 6)
                    batch += AlertTests.elem("ui-text", 41, in: 40)
                } else {
                    batch += AlertTests.elem("ui-window", 30, in: 0)
                }
                batch += AlertTests.elem("ui-text", 31, in: 30)
                batch += AlertTests.text("Page", 32, in: 31)
                batch += AlertTests.elem("ui-status-bar", 20, in: 30)
            }
            batch += AlertTests.elem("ui-form", 10, in: presentation == .inline || presentation == .labeled ? 0 : 20)
            let labeled = presentation == .labeled || presentation == .labeledPopover
            if labeled {
                // The label and field share a first baseline.
                batch += AlertTests.elem("ui-labeled", 11, in: 10)
                batch += AlertTests.attr("placement", "leading", at: 11)
                batch += AlertTests.elem("ui-text", 12, in: 11)
                batch += AlertTests.text("Tags", 13, in: 12)
            }
            batch += AlertTests.elem("ui-token-field", 1, in: labeled ? 11 : 10)
            batch += Self.tokens(tokens)
            batch += AlertTests.attr("label", "Tags", at: 1)
            batch += Self.listener(1, "change", 1, policies: edited ? 64 : 0)
            batch += Self.listener(1, "typing", 2)
            batch += Self.listener(10, "submit", 3)
            stub = HostSplitTests.mountStub(batch: batch)
            stub.eventCommands = { _, handler, payload, out in
                MainActor.assumeIsolated {
                    if let fixture = Fixture.active {
                        out.pointee = fixture.answer(handler, String(decoding: payload.bytes, as: UTF8.self))
                    }
                }
            }
            stub.eventCall = { _, _, payload in payload.releaseBytes() }
            roc_test_engine_set_results(stub)
            host.start()
            if presentation == .document {
                host.primaryWindow.window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
                host.primaryWindow.window.makeKeyAndOrderFront(nil)
            }
            node = host.node(1)
            field = try require(node.view as? TokenField, "Expected the mounted NSTokenField.")
            Self.active = self
        }

        /// The policy 64 pairs the tokens with their edits as `Engine.attr_edited` does.
        static func listener(_ node: UInt32, _ name: String, _ id: UInt32, kind: UInt8 = 0, policies: UInt32 = 0) -> [UInt8] {
            var bytes: [UInt8] = [11]
            Wire.putU32(&bytes, node)
            Wire.putU32(&bytes, id)
            Wire.putStr(&bytes, name)
            bytes.append(kind)
            Wire.putU32(&bytes, policies)
            return bytes
        }

        struct Button {
            let view: NSButton
            @MainActor func press() throws { try check(view.sendAction(view.action, to: view.target), "The button sent no action.") }
        }

        func addButton() throws -> Button {
            host.apply([0] + AlertTests.elem("ui-button", 25, in: 10) + Self.listener(25, "click", 7))
            return Button(view: try require(host.node(25).view as? NSButton, "Missing button."))
        }

        static func tokens(_ tokens: [String]) -> [UInt8] {
            AlertTests.attr("tokens", tokens.joined(separator: "\n"), at: 1)
        }

        private func answer(_ handler: UInt32, _ text: String) -> RocList {
            var cmds: [UInt8] = []
            switch handler {
            case 1:
                let requested = Host.suggestions(text)
                requests.append(requested)
                cmds = reply?(requested) ?? Self.tokens(requested)
            case 2:
                typing.append(text)
                if let typingReply { cmds = typingReply(text) }
                else if !text.isEmpty { cmds = AlertTests.attr("completions", "work\nworkshop", at: 1) }
            case 3: submits += 1
            case 4: cancellations += 1
            case 5:
                cancellations += 1
                cmds = AlertTests.remove(30)
            case 7:
                clicks.append(requests.count)
                cmds = clickReply
            default: break
            }
            let list = cmds.isEmpty ? RocList.empty : RocList.ownedBytes([0] + cmds)
            kept.append(list)
            return list
        }

        func stop() {
            host.stop()
            host.primaryWindow.window.orderOut(nil)
            Self.active = nil
            roc_test_engine_reset()
            for result in kept { result.releaseBytes() }
            stub.keys.releaseBytes()
            stub.`init`.cmds.releaseBytes()
        }

        /// A gesture that waits for its row holds back the later input.
        /// Posted work stands for the request that loads the row.
        /// The person presses a key while the gesture waits.
        func keep(_ key: @escaping @MainActor () throws -> Void) throws {
            try check(host.keepKey(named: "keydown", in: host.window(of: node) ?? host.primaryWindow) { [weak self] in
                do { try key() } catch { self?.keyFailure = error }
            }, "The key did not wait.")
        }
        var keyFailure: (any Error)?

        func hold() throws -> InputStep {
            defer { host.post {} }
            return try require(host.keepPlace(of: field) {}, "The gesture did not wait.")
        }

        func release(_ step: InputStep) throws {
            host.release(step)
            try finishPosted(self)
        }

        func focus() throws -> NSTextView {
            if let editor = field.editor { return editor }
            if let native = field.window, native !== host.primaryWindow.window {
                try check(native.makeFirstResponder(field), "The token field in the presentation should take focus.")
            } else {
                try check(host.primaryWindow.focus(node), "The token field should take focus.")
            }
            let editor = try require(field.editor, "Expected the field editor.")
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            return editor
        }

        func type(_ text: String, at index: Int? = nil) throws {
            let editor = try focus()
            if let index { editor.setSelectedRange(NSRange(location: index, length: 0)) }
            editor.insertText(text, replacementRange: editor.selectedRange())
        }

        func read(_ text: String) throws {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.clearContents()
            board.setString(text, forType: .string)
            let editor = try focus()
            try check(editor.readSelection(from: board), "The field editor should accept plain pasted text.")
        }

        func checkTokens(_ expected: [String], _ message: String) throws {
            try check(field.committed.elementsEqual(expected, by: TokenField.sameToken), "\(message) Expected \(expected); saw \(field.committed).")
        }
    }

    private static func withField(_ body: (Fixture) throws -> Void) throws {
        let fixture = try Fixture()
        defer { fixture.stop() }
        try body(fixture)
    }

    private static func finishPosted(_ f: Fixture) throws {
        try MainLoop.wait { f.host.pending.posted == 0 }
        try check(f.host.pending.posted == 0, "The posted token correction did not finish.")
    }

    static let cases: [Case] = [
        Case("TokenFieldModelTests.addAccepted") {
            try withField { f in
                try f.type("  c ")
                try f.checkTokens(["a", "b"], "Draft text is separate from native tokens.")
                try check(f.requests.isEmpty && f.typing == ["  c "], "Typing a draft must dispatch only typing.")
                try f.type(",")
                try f.checkTokens(["a", "b", "c"], "Comma commits a trimmed painted token.")
                try check(f.requests == [["a", "b", "c"]], "The native delegate requests one change.")
            }
        },
        Case("TokenFieldModelTests.editingSettlesInABaselineRow") {
            LayoutCounts.install()
            let f = try Fixture(presentation: .labeled)
            defer { f.stop() }
            f.typingReply = { text in AlertTests.attr("completions", text + "imbing", at: 1) }
            _ = try f.focus()
            f.host.syncWindows()
            for text in ["c", "l", ","] {
                let before = f.host.primaryWindow.work
                try f.type(text)
                let work = WorkCounters.delta(from: before, to: f.host.primaryWindow.work)
                // One edit changes the size at most a few times.
                try check(work.sizeRequest >= 1 && work.sizeRequest <= 32 && work.constraintPass <= 32,
                          "Typing \(text) took \(work.sizeRequest) size requests and \(work.constraintPass) constraint passes.")
            }
            try f.checkTokens(["a", "b", "cl"], "The edits still commit.")
        },
        Case("TokenFieldModelTests.everyTextControlSettlesInABaselineRow") {
            LayoutCounts.install()
            for name in ["ui-text-field", "ui-search-field", "ui-secure-field", "ui-combo-box", "ui-token-field"] {
                let host = HostSplitTests.makeHost(deferredWindow: true)
                defer { host.stop() }
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-labeled", 11, in: 0)
                batch += AlertTests.attr("placement", "leading", at: 11)
                batch += AlertTests.elem("ui-text", 12, in: 11)
                batch += AlertTests.text("Name", 13, in: 12)
                batch += AlertTests.elem(name, 1, in: 11)
                host.apply(batch)
                let window = host.primaryWindow
                try check(window.focus(host.node(1)), "\(name) should take focus.")
                let editor = try require((host.node(1).view as? NSTextField)?.currentEditor() as? NSTextView, "\(name) has no editor.")
                editor.insertText("a", replacementRange: editor.selectedRange())
                let before = window.work
                host.apply([0] + AlertTests.attr("weight", "bold", at: 12))
                let work = WorkCounters.delta(from: before, to: window.work)
                try check(work.viewMeasure > 0, "The \(name) row measured no view.")
                try check(work.constraintPass <= 32 && work.sizeRequest <= 32,
                          "The \(name) row took \(work.constraintPass) constraint passes and \(work.sizeRequest) size requests.")
            }
        },
        Case("TokenFieldModelTests.popoverFieldsCountForTheirWindow") {
            LayoutCounts.install()
            let f = try Fixture(presentation: .labeledPopover)
            defer { f.stop() }
            f.typingReply = { text in AlertTests.attr("completions", text + "imbing", at: 1) }
            _ = try f.focus()
            f.host.syncWindows()
            var requests: Int64 = 0
            for text in ["c", "l", ","] {
                let window = f.host.primaryWindow, before = window.work
                try f.type(text)
                let work = WorkCounters.delta(from: before, to: window.work)
                let found = WorkBudget.judge(work, changed: 1, views: window.work.liveViews, mount: false)
                try check(found.isEmpty, "Typing \(text) in a popover gave \(found).")
                requests += work.sizeRequest
            }
            try check(requests > 0, "The popover's size requests were not counted.")
        },
        Case("TokenFieldModelTests.changesAskForASize") {
            LayoutCounts.install()
            let f = try Fixture(["a"], presentation: .labeled)
            defer { f.stop() }
            _ = try f.focus()
            @MainActor func requests() -> Int64 {
                f.host.primaryWindow.sizeRequests.rows.filter { $0.view == "\(type(of: f.field))" }.reduce(0) { $0 + $1.count }
            }
            // The app writes its own tokens while the editor stays open.
            for tokens in [["a", "b", "c"], ["a"], ["d"]] {
                let before = requests()
                f.host.apply([0] + Fixture.tokens(tokens))
                try check(f.field.editor != nil, "The write should leave the editor open.")
                try f.checkTokens(tokens, "The write should show.")
                let asked = requests() - before
                try check(asked >= 1 && asked <= 4, "Writing \(tokens) made the field ask for \(asked) new sizes.")
            }
        },
        Case("TokenFieldModelTests.heightFollowsTheTokens") {
            let f = try Fixture(["a"], presentation: .labeled)
            defer { f.stop() }
            f.host.apply([0] + AlertTests.attr("width", "fixed:120", at: 1))
            @MainActor func height() -> CGFloat {
                f.host.syncWindows()
                return f.field.frame.height
            }
            let line = height()
            let many = (0..<12).map { "token\($0)" }
            f.host.apply([0] + Fixture.tokens(many))
            let closed = height()
            try check(closed > 3 * line, "Twelve tokens left the closed field \(closed) points high, and one line has \(line).")
            f.host.apply([0] + Fixture.tokens(["a"]))
            try check(height() == line, "One token left the closed field \(height()) points high.")
            let editor = try f.focus()
            try check(height() == line, "The open field is \(height()) points high, not \(line).")
            let manager = try require(editor.layoutManager, "The editor has no layout."), container = try require(editor.textContainer, "The editor has no container.")
            /// AppKit's own height of what the open editor shows.
            @MainActor func shown() -> CGFloat {
                manager.ensureLayout(for: container)
                return manager.usedRect(for: container).height
            }
            let around = line - shown()
            @MainActor func checkEditor(_ what: String) throws {
                let field = height(), wanted = shown() + around
                try check(field > line, "\(what) left the field \(field) points high.")
                try check(abs(field - wanted) < 1, "\(what) made the field \(field) points high, and its editor needs \(wanted).")
            }
            for word in ["several ", "longer ", "words ", "that ", "wrap"] { try f.type(word) }
            try checkEditor("Typing onto a second line")
            try f.type(",")
            f.host.apply([0] + Fixture.tokens(["a"]))
            try check(height() == line, "One token left the open field \(height()) points high, not \(line).")
            let composed = "a composition that needs a second line"
            editor.setMarkedText(composed, selectedRange: NSRange(location: composed.utf16.count, length: 0), replacementRange: editor.selectedRange())
            try check(editor.hasMarkedText(), "The editor should compose.")
            try checkEditor("A composition onto a second line")
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: editor.markedRange())
            try check(!editor.hasMarkedText() && height() == line, "The end of the composition left the field \(height()) points high.")
            // The app writes its own tokens while the editor stays open.
            f.host.apply([0] + Fixture.tokens(many))
            try check(f.field.editor === editor, "The write should leave the editor open.")
            try check(height() == closed, "Twelve tokens make the open field \(height()) points high and the closed one \(closed).")
            try checkEditor("Twelve tokens")
            f.host.apply([0] + Fixture.tokens(["a"]))
            try check(height() == line, "One token left the open field \(height()) points high, not \(line).")
        },
        Case("TokenFieldModelTests.oneEditLaysOutOneToken") {
            LayoutCounts.install()
            for open in [false, true] {
                var laid: [[Int64]] = []
                for count in [16, 64] {
                    let tokens = (0..<count).map { "tag\($0 % 10)" }
                    let f = try Fixture(tokens, presentation: .labeled)
                    defer { f.stop() }
                    f.host.apply([0] + AlertTests.attr("width", "fixed:120", at: 1))
                    if open { _ = try f.focus() }
                    f.host.syncWindows()
                    var counts: [Int64] = []
                    for edited in [tokens + ["extra"], tokens] {
                        let before = f.host.primaryWindow.work.textLayout
                        f.field.request(edited, node: f.node, host: f.host)
                        f.host.syncWindows()
                        try f.checkTokens(edited, "The edit should show.")
                        counts.append(f.host.primaryWindow.work.textLayout - before)
                    }
                    laid.append(counts)
                }
                try check(laid[0] == laid[1] && laid[0].allSatisfy { $0 > 0 },
                          "One token more and one less laid out \(laid[0]) characters in 16 tokens and \(laid[1]) in 64.")
            }
        },
        Case("TokenFieldModelTests.moreTokensCostNoMorePasses") {
            LayoutCounts.install()
            var passes: [Int64] = []
            for count in [1, 5, 10] {
                let f = try Fixture((0..<count).map { "token\($0)" }, presentation: .labeled)
                defer { f.stop() }
                f.host.apply([0] + AlertTests.attr("width", "fixed:120", at: 1))
                _ = try f.focus()
                f.host.syncWindows()
                let before = f.host.primaryWindow.work
                for text in ["c", "l", ","] {
                    try f.type(text)
                    f.host.syncWindows()
                }
                let work = WorkCounters.delta(from: before, to: f.host.primaryWindow.work)
                try check(work.sizeRequest <= 96, "A token after \(count) others took \(work.sizeRequest) size requests.")
                passes.append(work.constraintPass)
            }
            try check(passes.allSatisfy { $0 <= passes[0] }, "The constraint passes grow with the tokens: \(passes).")
        },
        Case("TokenFieldModelTests.acceptedEditNeedsNoReply") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            f.reply = { _ in [] }
            try f.type("c,")
            try finishPosted(f)
            try f.checkTokens(["a", "b", "c"], "No tokens back accept the edit.")
            try check(f.node.attrs["tokens"] == "a\nb\nc", "The node should record the accepted tokens.")
            // The reply to a refused edit holds the tokens that the app has.
            f.reply = { _ in Fixture.tokens(["a", "b", "c"]) }
            try f.type("d,")
            try finishPosted(f)
            try f.checkTokens(["a", "b", "c"], "A refused edit shows the app's tokens.")
            try f.type("e,")
            try finishPosted(f)
            try f.checkTokens(["a", "b", "c"], "The second refusal shows them too.")
            try check(f.requests == [["a", "b", "c"], ["a", "b", "c", "d"], ["a", "b", "c", "e"]], "Each edit is one request: \(f.requests).")
        },
        // The answers: nothing for an edit that stands, else the app's tokens.
        Case("TokenFieldModelTests.waitingEditsKeepEveryToken") {
            for edited in [true, false] {
                let f = try Fixture(edited: edited)
                defer { f.stop() }
                let step = try f.hold()
                if edited { f.reply = { _ in [] } }
                try f.type("c,")
                try f.checkTokens(["a", "b", "c"], "The field shows a token when it is entered.")
                try f.read("d,e")
                try f.type("f,", at: 0)
                let editor = try f.focus()
                editor.setSelectedRange(NSRange(location: 1, length: 1))
                editor.deleteBackward(nil)
                try f.checkTokens(["f", "b", "c", "d", "e"], "The field shows each edit that waits.")
                try check(f.requests.isEmpty, "The app heard \(f.requests) before the gesture.")
                try f.release(step)
                let last = ["f", "b", "c", "d", "e"]
                try check(f.requests == [["a", "b", "c"], ["a", "b", "c", "d", "e"], ["f", "a", "b", "c", "d", "e"], last],
                          "The app heard \(f.requests).")
                try f.checkTokens(last, "The turns of the edits changed the field.")
            }
        },
        Case("TokenFieldModelTests.waitingEditIsRefusedOrRewritten") {
            for (edited, answer, expected) in [(true, Fixture.tokens(["a", "b"]), ["a", "b"]), (false, [], ["a", "b"]),
                                               (true, Fixture.tokens(["C", "a", "b"]), ["C", "a", "b"])] {
                let f = try Fixture(edited: edited)
                defer { f.stop() }
                let step = try f.hold()
                f.reply = { _ in answer }
                try f.type("c,")
                try f.type("draft")
                try f.release(step)
                try f.checkTokens(expected, "The field keeps what the app did not take.")
                try check(f.field.editor?.string.hasSuffix("draft") == true && f.typing.last == "draft", "The correction lost the draft.")
            }
        },
        // The app's answer has a token that the field has yet to show.
        Case("TokenFieldModelTests.tokenAfterARewrittenOne") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            f.reply = { _ in Fixture.tokens(["a", "b", "C"]) }
            try f.type("c,")
            f.reply = { _ in [] }
            try f.type("d,")
            try f.type("e,", at: 0)
            try finishPosted(f)
            try check(f.requests == [["a", "b", "c"], ["a", "b", "C", "d"], ["e", "a", "b", "C", "d"]], "The app heard \(f.requests).")
            try f.checkTokens(["e", "a", "b", "C", "d"], "An edit after a rewrite lost a token.")
        },
        Case("TokenFieldModelTests.waitingTypingHoldsNoAnswer") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            f.reply = { _ in [] }
            try f.type("c,")
            let step = try f.hold()
            try f.type("d")
            try f.type(",")
            try f.release(step)
            try check(f.requests == [["a", "b", "c"], ["a", "b", "c", "d"]], "The app heard \(f.requests).")
            try f.checkTokens(["a", "b", "c", "d"], "A token after waiting text lost another.")
        },
        // The key has its turn before the paste, though the field shows the paste.
        Case("TokenFieldModelTests.keptKeyBeforeAWaitingPaste") {
            for edited in [true, false] {
                let f = try Fixture(edited: edited)
                defer { f.stop() }
                let step = try f.hold()
                if edited { f.reply = { _ in [] } }
                try f.keep { try f.type("x,") }
                try f.read("p")
                try f.checkTokens(["a", "b", "p"], "The field shows the paste at once.")
                try f.release(step)
                if let failure = f.keyFailure { throw failure }
                try check(f.requests == [["a", "b", "x"], ["a", "b", "x", "p"]], "The app heard \(f.requests).")
                try f.checkTokens(["a", "b", "x", "p"], "The key or the paste was lost.")
            }
        },
        Case("TokenFieldModelTests.appChangesTokensBesideADraft") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            try f.type("d")
            f.host.apply([0] + Fixture.tokens(["n", "a", "b"]))
            try f.checkTokens(["a", "b"], "A draft keeps the field as it is.")
            f.reply = { _ in [] }
            try f.type(",")
            try finishPosted(f)
            try check(f.requests == [["n", "a", "b", "d"]], "The app heard \(f.requests).")
            try f.checkTokens(["n", "a", "b", "d"], "The field lost the app's own token.")
        },
        // The person deletes a token before the field shows the app's answer.
        Case("TokenFieldModelTests.deletionBeforeAnAnswerShows") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            f.reply = { _ in Fixture.tokens(["C", "a", "b"]) }
            try f.type("c,")
            f.reply = { _ in [] }
            let editor = try f.focus()
            editor.setSelectedRange(NSRange(location: 0, length: 1))
            editor.deleteBackward(nil)
            try finishPosted(f)
            try check(f.requests == [["a", "b", "c"], ["C", "b"]], "The app heard \(f.requests).")
            try f.checkTokens(["C", "b"], "Another token was deleted.")
        },
        Case("TokenFieldModelTests.tokenGoneBeforeItsDeletion") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            let step = try f.hold(), editor = try f.focus()
            editor.setSelectedRange(NSRange(location: 1, length: 1))
            editor.deleteBackward(nil)
            try f.checkTokens(["a"], "The field shows the deletion at once.")
            f.host.apply([0] + Fixture.tokens(["a", "n"]))
            try f.checkTokens(["a", "n"], "The field shows the app's own change.")
            try f.release(step)
            try check(f.requests.isEmpty, "The app heard \(f.requests) about a token that it took out itself.")
        },
        Case("TokenFieldModelTests.waitingEditThatTheAppNeverHears") {
            let f = try Fixture(presentation: .sheet, edited: true)
            defer { f.stop() }
            let step = try f.hold()
            try f.type("c,")
            f.host.apply([0] + AlertTests.remove(20))
            try f.release(step)
            try check(f.requests.isEmpty, "A field that left asked for \(f.requests).")
        },
        Case("TokenFieldModelTests.addRefusedAndDuplicateDropped") {
            try withField { f in
                f.reply = { _ in [] }
                try f.type("c,")
                try f.type("a,")
                try f.checkTokens(["a", "b"], "Refused and duplicate requests leave the accepted tokens.")
                try check(f.requests == [["a", "b", "c"], ["a", "b", "a"]], "Each refusal sends exactly one request.")
            }
        },
        Case("TokenFieldModelTests.addRewrittenAndAppSortsOnAdd") {
            try withField { f in
                f.reply = { Fixture.tokens($0.map { $0.uppercased() }.sorted()) }
                try f.type("c,", at: 0)
                try f.checkTokens(["a", "b"], "A rewrite cannot run before AppKit returns.")
                try finishPosted(f)
                try f.checkTokens(["A", "B", "C"], "The posted correction applies the sorted rewrite.")
                try check(f.requests == [["c", "a", "b"]], "The request inserts before the first token.")
            }
        },
        Case("TokenFieldModelTests.pasteThree") {
            try withField { f in
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                try check(f.delegate.tokenField(f.field, writeRepresentedObjects: ["c", "d", "e"].map(TokenText.init), to: board),
                          "The delegate should write a transferable plain string.")
                try check(board.string(forType: .string) == "c,d,e", "The pasteboard must retain all three names.")
                f.reply = { _ in Fixture.tokens(["a", "c", "e", "b"]) }
                let editor = try f.focus()
                editor.setSelectedRange(NSRange(location: 1, length: 0))
                try f.read(" c , ,d,e ")
                try f.checkTokens(["a", "c", "e", "b"], "AppKit should insert the accepted subsequence in place.")
                try check(f.requests == [["a", "c", "d", "e", "b"]], "Paste requests one edit for all tokens.")
            }
        },
        Case("TokenFieldModelTests.clipboardUsesQuotedPlainText") {
            try withField { f in
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                let originals = ["Book, club", "She said \"read\"", "e\u{301}"]
                try check(f.delegate.tokenField(f.field, writeRepresentedObjects: originals.map(TokenText.init), to: board),
                          "The delegate should write a public plain-text record.")
                try check(board.string(forType: .string) == #""Book, club","She said ""read""",é"#,
                          "A comma or quote inside a name should be quoted in the pasteboard text.")
                let decoded = try f.delegate.tokenField(f.field, readFrom: board)?.compactMap { ($0 as? TokenText)?.text } ?? []
                try check(decoded.elementsEqual(originals, by: TokenField.sameToken), "Clipboard text must round trip exact names.")

                board.clearContents()
                board.setString(#" plain,  "Book, club", note "read", "unfinished"#, forType: .string)
                let foreign = try f.delegate.tokenField(f.field, readFrom: board)?.compactMap { ($0 as? TokenText)?.text }
                try check(foreign == ["plain", "Book, club", #"note "read""#, #""unfinished"#],
                          "Unquoted names and ordinary malformed quotes must remain usable.")
            }
        },
        Case("TokenFieldModelTests.pasteReplacesSelectedAttachment") {
            try withField { f in
                let editor = try f.focus()
                editor.setSelectedRange(NSRange(location: 1, length: 1))
                try f.read(#""Book, club","She said ""read""""#)
                try finishPosted(f)
                try f.checkTokens(["a", "Book, club", #"She said "read""#], "Paste should replace the selected token once.")
                try check(f.requests == [["a", "Book, club", #"She said "read""#]],
                          "Replacement paste should ask for a single edit. Saw \(f.requests).")
                f.reply = { _ in [] }
                editor.setSelectedRange(NSRange(location: 1, length: 1))
                try f.read("refused")
                try finishPosted(f)
                try f.checkTokens(["a", "Book, club", #"She said "read""#], "Refusing a paste should restore its selection.")
                try check(f.requests.count == 2 && f.requests.last == ["a", "refused", #"She said "read""#],
                          "A refused replacement should also ask once. Saw \(f.requests).")
            }
        },
        Case("TokenFieldModelTests.sameEditorClipboardTransfer") {
            let f = try Fixture(["Book, club", #"She said "read""#])
            defer { f.stop() }
            let editor = try f.focus()
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            editor.setSelectedRange(NSRange(location: 0, length: 1))
            // Use the native copy and delete halves of Cut with an isolated
            // pasteboard, so the user's general pasteboard stays intact.
            try check(editor.writeSelection(to: board, types: editor.writablePasteboardTypes),
                      "AppKit should copy its selected attachment.")
            editor.deleteBackward(nil)
            try f.checkTokens([#"She said "read""#], "The cut deletion should retain the second token.")
            editor.setSelectedRange(NSRange(location: 1, length: 0))
            try check(editor.readSelection(from: board), "AppKit should paste the cut token.")
            try finishPosted(f)
            try f.checkTokens([#"She said "read""#, "Book, club"], "Transferring a token in the same editor keeps its name.")
            try check(f.requests == [[#"She said "read""#], [#"She said "read""#, "Book, club"]],
                      "Cut and paste should each ask once. Saw \(f.requests).")
        },
        Case("TokenFieldModelTests.specUsesExactTokenIdentity") {
            let composed = "é"
            let decomposed = "e\u{301}"
            let f = try Fixture([composed, decomposed, "b"])
            defer { f.stop() }
            let target = ["1", "token-field", "Tags"]
            guard case .next = f.host.perform(.init(k: 1, verb: "move-token", fields: target + [decomposed, "2"])) else {
                throw ItfProblem("Could not move the token with a decomposed name.")
            }
            try f.checkTokens([composed, "b", decomposed], "Only the byte-identical source token may move.")
            guard case .next = f.host.perform(.init(k: 2, verb: "remove-token", fields: target + [decomposed])) else {
                throw ItfProblem("Could not remove the token with a decomposed name.")
            }
            try f.checkTokens([composed, "b"], "Removing a decomposed name keeps the precomposed token.")
            guard case .failed = f.host.perform(.init(k: 3, verb: "remove-token", fields: target + [decomposed])) else {
                throw ItfProblem("A visually equivalent name matched the wrong token.")
            }
            f.host.setAttr(f.node, "completions", composed)
            guard case .failed = f.host.perform(.init(k: 4, verb: "choose-at", fields: target + [decomposed])) else {
                throw ItfProblem("A visually equivalent name matched the wrong completion.")
            }
            f.host.setAttr(f.node, "completions", decomposed)
            guard case .next = f.host.perform(.init(k: 5, verb: "choose-at", fields: target + [decomposed])) else {
                throw ItfProblem("Could not choose the exact offered completion.")
            }
            try f.checkTokens([composed, "b", decomposed], "Choosing must insert the exact offered completion.")
        },
        Case("TokenFieldModelTests.removeAcceptedAndMove") {
            try withField { f in
                let editor = try f.focus()
                let moved = try require(editor.textStorage?.attributedSubstring(from: NSRange(location: 0, length: 1)),
                                        "Expected the first native attachment.")
                editor.setSelectedRange(NSRange(location: 0, length: 1))
                editor.deleteBackward(nil)
                try f.checkTokens(["b"], "Native Delete removes the token.")
                editor.textStorage?.insert(moved, at: 1)
                editor.didChangeText()
                try f.checkTokens(["b", "a"], "An attachment inserted in another position changes order.")
                try check(f.requests == [["b"], ["b", "a"]], "Native removal and reinsertion each report one list.")
            }
        },
        Case("TokenFieldModelTests.removeRefusedIsWrittenBack") {
            try withField { f in
                try f.type("draft")
                f.reply = { _ in [] }
                let editor = try f.focus()
                // Delete the attachment while retaining its neighboring draft.
                // Moving the native selection there first can tokenize that
                // draft as a separate edit before the delete.
                editor.textStorage?.deleteCharacters(in: NSRange(location: 0, length: 1))
                editor.didChangeText()
                try f.checkTokens(["b"], "AppKit keeps the native deletion until its current callback returns.")
                try finishPosted(f)
                try f.checkTokens(["a", "b"], "A refusal restores the removed token after AppKit returns.")
                try check(editor.string.hasSuffix("draft") && f.field.editor === editor,
                          "Refusing a delete should retain both the draft and focus.")
                try check(f.requests == [["b"]], "A refused delete sends one request.")
            }
        },
        Case("TokenFieldModelTests.tokenFollowsARefusedEditAtOnce") {
            try withField { f in
                f.reply = { _ in [] }
                let editor = try f.focus()
                editor.textStorage?.deleteCharacters(in: NSRange(location: 0, length: 1))
                editor.didChangeText()
                f.reply = nil
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: f.host.primaryWindow.window.windowNumber, context: nil,
                                           characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)
                _ = f.host.receive(try require(key, "Could not synthesize a key."))
                try f.type("c,")
                try finishPosted(f)
                try check(f.requests == [["b"], ["a", "b", "c"]], "The app saw \(f.requests).")
                try f.checkTokens(["a", "b", "c"], "A token typed right after a refused edit was lost.")
            }
        },
        Case("TokenFieldModelTests.anUnreportedEditSurvivesACorrection") {
            try withField { f in
                try f.type("draft")
                f.reply = { _ in [] }
                let editor = try f.focus(), storage = try require(editor.textStorage, "The editor has no storage.")
                storage.deleteCharacters(in: NSRange(location: 0, length: 1))
                editor.didChangeText()
                // Like Undo, this tells nobody. The refused deletion is still shown.
                storage.replaceCharacters(in: (editor.string as NSString).range(of: "draft"), with: "other")
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: f.host.primaryWindow.window.windowNumber, context: nil,
                                           characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)
                _ = f.host.receive(try require(key, "Could not synthesize a key."))
                try check(f.typing == ["draft", "other"], "Before the next key the app heard \(f.typing).")
                try finishPosted(f)
                try f.checkTokens(["a", "b"], "The refused deletion was not corrected.")
                try check(f.typing == ["draft", "other"] && editor.string.hasSuffix("other"),
                          "After the correction the field shows \(editor.string), and the app heard \(f.typing).")
            }
        },
        Case("TokenFieldModelTests.quitDuringABatchKeepsTheHalfTypedToken") {
            try withField { f in
                _ = try f.focus()
                try f.type("c")
                f.host.turnQueue.beginApply()
                f.host.finishInput()
                f.host.turnQueue.endApply()
                try check(f.requests.isEmpty, "A token was added during a batch.")
                f.host.finishInput()
                try check(f.requests == [["a", "b", "c"]], "Quitting during a batch lost a token that was being typed. The app saw \(f.requests).")
            }
        },
        Case("TokenFieldModelTests.disabledFieldKeepsTheHalfTypedToken") {
            for composed in [false, true] {
                try withField { f in
                    let editor = try f.focus()
                    if composed {
                        editor.setMarkedText("c", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
                    } else {
                        try f.type("c")
                    }
                    f.host.apply([0] + AlertTests.attr("enabled", "false", at: 1))
                    try finishPosted(f)
                    try check(f.requests == [["a", "b", "c"]], "Composed \(composed): the app saw \(f.requests) and heard \(f.typing).")
                    try f.checkTokens(["a", "b", "c"], "The disabled field doesn't show the token.")
                    try check(!f.field.isEnabled, "The field is not disabled.")
                }
            }
        },
        Case("TokenFieldModelTests.aClickHearsTheHalfTypedTokenFirst") {
            for removes in [false, true] {
                try withField { f in
                    let button = try f.addButton()
                    if removes { f.clickReply = AlertTests.remove(10) }
                    try f.type("c")
                    try button.press()
                    try finishPosted(f)
                    try check(f.requests == [["a", "b", "c"]] && f.clicks == [1] && f.host.lostEdits.isEmpty,
                              "Removes \(removes): the app saw \(f.requests), and \(f.clicks) of them before the click.")
                    guard !removes else { return }
                    try f.checkTokens(["a", "b", "c"], "The field doesn't show the token.")
                    let editor = try require(f.field.editor, "The click took the focus from the field.")
                    try check(editor.string.utf16.count == 3, "The text stayed beside its token: \(editor.string.debugDescription).")
                    try f.type("d")
                    try button.press()
                    try finishPosted(f)
                    try check(f.requests.last == ["a", "b", "c", "d"] && f.clicks == [1, 2], "The next tag: \(f.requests), \(f.clicks).")
                }
            }
        },
        Case("TokenFieldModelTests.aShortcutHearsTheHalfTypedTokenFirst") {
            for removes in [false, true] {
                try withField { f in
                    f.host.apply([0] + AlertTests.elem("ui-shortcut", 30, in: 10) + AlertTests.attr("keymap-down", "pa----P1:5", at: 30)
                                 + Fixture.listener(30, "keydown", 7, kind: 4, policies: 16))
                    if removes { f.clickReply = AlertTests.remove(1) }
                    try f.type("c")
                    guard case .delivered(true) = f.host.press("cmd+5") else { throw ItfProblem("The app did not hear Command-5.") }
                    try finishPosted(f)
                    try check(f.requests == [["a", "b", "c"]] && f.clicks == [1] && f.host.lostEdits.isEmpty,
                              "Removes \(removes): the app saw \(f.requests), and \(f.clicks) of them before the key.")
                }
            }
        },
        // A turn can reorder the rows that a gesture is about to read.
        Case("TokenFieldModelTests.aGestureRunsTheTurnOfTheHalfTypedTokenFirst") {
            try withField { f in
                try f.type("c")
                f.host.finishEdit()
                try check(f.requests == [["a", "b", "c"]], "Before the gesture the app saw \(f.requests).")
            }
        },
        Case("TokenFieldModelTests.aRefusedHalfTypedTokenGoes") {
            try withField { f in
                let button = try f.addButton()
                f.reply = { _ in [] }
                try f.type("c")
                try button.press()
                try finishPosted(f)
                try check(f.requests == [["a", "b", "c"]] && f.field.editor?.string.utf16.count == 2, "The app refused the token, and the text stayed.")
            }
        },
        Case("TokenFieldModelTests.halfTypedTokenAndAKeyBehindAGesture") {
            let f = try Fixture(edited: true)
            defer { f.stop() }
            f.reply = { _ in [] }
            let button = try f.addButton()
            try f.type("c")
            let step = try f.hold()
            try button.press()
            try f.keep { try f.type("x") }
            try button.press()
            try f.release(step)
            if let failure = f.keyFailure { throw failure }
            try check(f.requests == [["a", "b", "c"], ["a", "b", "c", "x"]] && f.clicks == [1, 2],
                      "The app saw \(f.requests), and \(f.clicks) of them before each click.")
        },
        Case("TokenFieldModelTests.leavingTheFieldAddsTheHalfTypedToken") {
            for removes in [false, true] {
                try withField { f in
                    try f.type("c")
                    try check(f.host.primaryWindow.window.makeFirstResponder(nil), "The field kept the focus.")
                    if removes { f.host.apply([0] + AlertTests.remove(10)) }
                    try finishPosted(f)
                    let heard = removes ? [] : [["a", "b", "c"]]
                    try check(f.requests == heard && f.host.lostEdits.map(\.draft.text) == (removes ? ["c"] : []),
                              "Removes \(removes): the app saw \(f.requests), and \(f.host.lostEdits.map(\.draft.text)) is kept.")
                    if !removes { try f.checkTokens(["a", "b", "c"], "The field doesn't show the token.") }
                }
            }
        },
        Case("TokenFieldModelTests.halfTypedTokenDuringACorrection") {
            try withField { f in
                let button = try f.addButton()
                f.reply = { _ in Fixture.tokens(["a", "b", "C"]) }
                try f.type("c,")
                f.reply = nil
                try f.type("d")
                try button.press()
                try finishPosted(f)
                try check(f.requests.last?.filter { $0 == "d" } == ["d"] && f.requests.count == 2 && f.field.editor?.string.utf16.count == 4,
                          "The app saw \(f.requests), and the field shows \(f.field.editor?.string.debugDescription ?? "nothing").")
            }
        },
        Case("TokenFieldModelTests.removedFieldShowsTheHalfTypedToken") {
            for (waits, text) in [(false, "c"), (true, "d, c")] {
                try withField { f in
                    let step = waits ? try f.hold() : nil
                    if waits { try f.type("d,") }
                    try f.type("c")
                    f.host.apply([0] + AlertTests.remove(10))
                    if let step { try f.release(step) }
                    try finishPosted(f)
                    try check(f.requests.isEmpty && f.host.lostEdits.map(\.draft.text) == [text],
                              "Waits \(waits): the app saw \(f.requests), and \(f.host.lostEdits.map(\.draft.text)) is kept.")
                    let ignored = f.host.primaryWindow.work.inputIgnored
                    try check(ignored == 0, "Waits \(waits): \(ignored) events count as ignored, although their text is kept.")
                }
            }
        },
        // The turn of another edit removes the field. The app doesn't know the text beside it.
        Case("TokenFieldModelTests.fieldRemovedByItsOwnEditShowsTheRest") {
            try withField { f in
                f.reply = { _ in AlertTests.remove(10) }
                let step = try f.hold()
                try f.type("d,")
                try f.type("c")
                try f.release(step)
                try finishPosted(f)
                try check(f.requests == [["a", "b", "d"]] && f.host.lostEdits.map(\.draft.text) == ["c"],
                          "The app saw \(f.requests), and \(f.host.lostEdits.map(\.draft.text)) is kept.")
            }
            try withField { f in
                f.reply = { _ in AlertTests.remove(10) }
                try f.type("c")
                let editor = try f.focus()
                editor.moveLeft(nil)
                editor.deleteBackward(nil)
                try finishPosted(f)
                try check(f.requests == [["a"]] && f.host.lostEdits.map(\.draft.text) == ["c"],
                          "Backspace beside the text: the app saw \(f.requests), and \(f.host.lostEdits.map(\.draft.text)) is kept.")
            }
        },
        // What is no act of the person's on the page leaves the text half typed.
        Case("TokenFieldModelTests.halfTypedTokenStaysDuringOtherThings") {
            try withField { f in
                f.host.apply([0] + AlertTests.elem("ui-scroll", 50, in: 10) + AlertTests.elem("ui-text", 51, in: 50))
                try f.type("c")
                let window = f.host.primaryWindow.window
                window.setFrameOrigin(NSPoint(x: window.frame.minX + 20, y: window.frame.minY))
                window.setContentSize(NSSize(width: 500, height: 400))
                let scroll = try require(f.host.node(50).view as? ScrollBox, "Missing scroll view.")
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 5))
                scroll.reflectScrolledClipView(scroll.contentView)
                for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
                    menu.delegate?.menuNeedsUpdate?(menu)
                    menu.delegate?.menuWillOpen?(menu)
                    menu.delegate?.menuDidClose?(menu)
                }
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
                try finishPosted(f)
                try check(f.requests.isEmpty && f.field.isTyping && f.typing == ["c"], "The app saw \(f.requests).")
            }
        },
        Case("TokenFieldModelTests.engineWriteWaitsForTypingAndMarkedText") {
            try withField { f in
                let editor = try f.focus()
                editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
                f.host.setAttr(f.node, "tokens", "fresh")
                try f.checkTokens(["a", "b"], "An external update must leave IME composition intact.")
                try check(editor.hasMarkedText() && editor.string.hasSuffix("に"), "The mark should remain visible.")
                editor.insertText("日本", replacementRange: editor.markedRange())
                try f.checkTokens(["a", "b"], "A committed draft also defers an external update.")
                editor.insertText("", replacementRange: NSRange(location: 2, length: 2))
                try finishPosted(f)
                try f.checkTokens(["fresh"], "The deferred list paints once the draft clears.")
                try check(f.requests.isEmpty && f.field.editor === editor, "Programmatic updates preserve focus without requesting edits.")
            }
        },
        Case("TokenFieldModelTests.removedWhileTypingAndInsideDelegate") {
            try withField { f in
                try f.type("draft")
                let typing = f.typing
                // AppKit can still hold the previous delegate when it asks
                // for a completion after the field has been detached.
                let delegate = try f.delegate
                f.host.apply([0] + AlertTests.remove(1))
                try check(f.field.delegate == nil, "The removed token field retained its delegate.")
                var selected = 99
                let completions = delegate.tokenField(f.field, completionsForSubstring: "stale",
                    indexOfToken: 0, indexOfSelectedItem: &selected)
                try check(completions?.isEmpty == true && f.typing == typing && selected == -1,
                          "A stale completion must not send typing or pick a suggestion.")
            }
            for id: UInt32 in [1, 10] {
                try withField { f in
                    f.reply = { _ in AlertTests.remove(id) }
                    try f.type("c,")
                    try check(f.host.byView[ObjectIdentifier(f.field)] == nil && f.requests == [["a", "b", "c"]],
                              "The insertion handler should unmount the field synchronously.")
                    try check(f.field.superview != nil, "AppKit needs the native editor attached until its insertion returns.")
                    try finishPosted(f)
                    try check(f.field.superview == nil && f.requests == [["a", "b", "c"]],
                              "Detaching the field or its form must not send another change.")
                }
            }
        },
        Case("TokenFieldModelTests.removedFromTypingAndDeletion") {
            try withField { f in
                f.typingReply = { _ in AlertTests.remove(10) }
                try f.type("draft")
                try check(f.host.byView[ObjectIdentifier(f.field)] == nil && f.field.superview != nil,
                          "Typing can logically retire its own field while leaving the editor attached.")
                try finishPosted(f)
                try check(f.field.superview == nil && f.typing == ["draft"] && f.requests.isEmpty,
                          "Detaching after typing must not commit the removed draft.")
                try check(f.host.lostEdits.isEmpty, "The app removed the field in answer to the text.")
            }
            try withField { f in
                f.reply = { _ in AlertTests.remove(10) }
                let editor = try f.focus()
                editor.setSelectedRange(NSRange(location: 0, length: 1))
                editor.deleteBackward(nil)
                try check(f.host.byView[ObjectIdentifier(f.field)] == nil && f.field.superview != nil,
                          "Deletion can logically retire its own field while AppKit finishes.")
                try finishPosted(f)
                try check(f.field.superview == nil && f.requests == [["b"]],
                          "Detaching after deletion must not deliver another event.")
            }
        },
        Case("TokenFieldModelTests.removedFromNativePopover") {
            for retire in [false, true] {
                let f = try Fixture(presentation: .popover)
                defer { f.stop() }
                let popover = try require(f.host.primaryWindow.popover(f.host.node(20)), "Expected a presented popover.")
                let native = try require(popover.nativeWindow, "The token fixture needs a real popover window.")
                let editor = try f.focus()
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
                f.reply = { _ in AlertTests.remove(20) }
                try f.type("c,")
                try check(!popover.alive && f.host.byView[ObjectIdentifier(f.field)] == nil,
                          "The change handler should retire the popover and field synchronously.")
                try check(f.field.window === native, "The native popover must retain the editor until AppKit returns.")
                if retire { f.host.retire() }
                try finishPosted(f)
                try check(popover.holder == nil && f.field.window == nil,
                          "Closing the popover must detach after AppKit returns.")
                try check(f.requests == [["a", "b", "c"]], "Popover teardown must not request another change. Saw \(f.requests).")
            }
        },
        Case("TokenFieldModelTests.removedFromNativeSheet", process: .own) {
            let f = try Fixture(presentation: .sheet)
            defer { f.stop() }
            let owner = f.host.primaryWindow
            let entry = try require(owner.sheets.ordered.first, "Expected a mounted sheet.")
            let native = try require(entry.content.window as? HostWindow, "Expected a native sheet window.")
            try MainLoop.wait { owner.window.attachedSheet === native }
            try check(owner.window.attachedSheet === native, "The token field needs a real attached sheet.")
            f.host.apply([0] + AlertTests.elem("ui-sheet", 30, in: 0)
                + AlertTests.elem("ui-text", 31, in: 30) + Fixture.listener(30, "cancel", 5))
            let next = try require(owner.sheets.ordered.last?.content.window as? HostWindow, "Expected a queued sheet.")

            let editor = try f.focus()
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            f.reply = { _ in
                AlertTests.remove(20) + AlertTests.elem("ui-sheet", 20, in: 0)
                    + AlertTests.elem("ui-text", 32, in: 20)
            }
            try f.type("c,")
            try check(owner.sheets.entry(id: entry.id) == nil && f.host.byView[ObjectIdentifier(f.field)] == nil,
                      "The sheet and field must retire logically during the change handler.")
            try check(owner.window.attachedSheet === native && f.field.window === native && f.field.editor === editor,
                      "The editor must stay in its attached sheet until AppKit returns.")
            native.cancelOperation(nil)
            try check(f.cancellations == 0, "A logically retired sheet must not route cancellation.")

            let replacement = try require(owner.sheets.ordered.last, "Expected the re-presented sheet.")
            try check(replacement.node.id == 20 && !replacement.submitted,
                      "The replacement should wait for the old native sheet to detach.")
            try finishPosted(f)
            try MainLoop.wait { owner.window.attachedSheet === next }
            try check(owner.window.attachedSheet === next && f.field.window == nil && f.field.editor == nil,
                      "Closing the edited sheet should detach its editor and reveal the next queued sheet.")
            try check(f.requests == [["a", "b", "c"]] && f.cancellations == 0,
                      "Ending the old sheet must not send another change or a cancellation.")

            next.cancelOperation(nil)
            try MainLoop.wait { owner.window.attachedSheet === replacement.content.window }
            try check(owner.window.attachedSheet === replacement.content.window && f.cancellations == 1,
                      "Native cancellation should dismiss once and reveal the re-presented sheet.")
        },
        Case("TokenFieldModelTests.sheetWorkRetiresAfterDeferredClose", process: .own) {
            let f = try Fixture(presentation: .sheet)
            defer { f.stop() }
            let owner = f.host.primaryWindow
            let entry = try require(owner.sheets.ordered.first, "Expected a mounted sheet.")
            let steps = SpecSteps("roc-spec 1")
            f.host.specSteps = steps
            let views = entry.content.work.viewCreate
            try check(entry.content.work.liveViews > 0, "The sheet needs live views to remove.")

            // Retiring the page while a token callback owns the editor
            // moves the native close to the posted work queue.
            f.host.editingTokenField = f.field
            f.host.retire()
            f.host.editingTokenField = nil
            try check(owner.sheets.ordered.isEmpty && entry.content.host === f.host,
                      "The sheet must retire before its deferred native close.")
            try check(steps.retiredWork.viewCreate == 0, "The sheet's work must wait for native close.")
            f.host.specSteps = nil
            try check(owner.focusSheetCount == 0, "Detach must retire the sheet's focus hold.")
            owner.beginFocusSheet()
            defer { owner.endFocusSheet() }

            try finishPosted(f)
            try check(owner.focusSheetCount == 1, "A stale close consumed a later focus hold.")
            try check(entry.content.host == nil && steps.retiredWork.viewCreate == views &&
                      steps.retiredWork.viewRemove == views,
                      "The original spec must receive the sheet's final counters once after native close.")
        },
        Case("TokenFieldModelTests.removedFromNativeStatusBar") {
            for replace in [false, true] {
                let f = try Fixture(presentation: .statusBar)
                defer { f.stop() }
                let owner = f.host.primaryWindow
                let content = try require(owner.window.contentView, "Expected the window's content.")
                let bar = try require(owner.statusBar?.view, "Expected a mounted status bar.")
                let editor = try f.focus()
                f.reply = { _ in
                    let remove = AlertTests.remove(20)
                    guard replace else { return remove }
                    return remove + AlertTests.elem("ui-status-bar", 20, in: 30)
                        + AlertTests.elem("ui-text", 40, in: 20) + AlertTests.text("New status", 41, in: 40)
                }
                try f.type("c,")
                try check(owner.statusBar == nil && f.host.byView[ObjectIdentifier(f.field)] == nil,
                          "The bar and field must retire logically during the change handler.")
                try check(bar.superview === content && f.field.window === owner.window && f.field.editor === editor,
                          "AppKit must keep the bar and its editor attached through the callback.")
                try finishPosted(f)
                content.layoutSubtreeIfNeeded()
                try check(bar.superview == nil && f.field.window == nil && f.field.editor == nil,
                          "Posted teardown must detach the retired bar and editor.")
                if replace {
                    let next = try require(owner.statusBar?.view, "Expected the replacement bar.")
                    try check(next !== bar && next.superview === content && owner.page.frame.minY == next.frame.maxY,
                              "Connect the page to the replacement after the callback.")
                } else {
                    try check(owner.page.frame == content.bounds,
                              "Restore the page's full height after the callback.")
                }
                try check(f.requests == [["a", "b", "c"]], "Retiring the bar must send exactly one change.")
            }
        },
        Case("TokenFieldModelTests.removedDocumentWhileEditing") {
            let f = try Fixture(presentation: .document)
            defer { f.stop() }
            let owner = f.host.primaryWindow
            let other = f.host.documentWindows[1]
            let editor = try f.focus()
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            f.reply = { _ in AlertTests.remove(30) }
            try f.type("c,")
            try check(f.host.documentWindows.count == 1 && f.host.primaryWindow === other &&
                      f.host.window(for: owner.window) == nil && f.field.window === owner.window && f.field.editor === editor,
                      "Document removal must retire the identity immediately and preserve the active native editor.")
            try finishPosted(f)
            try check(owner.host == nil && f.field.window == nil, "Deferred teardown did not detach the document and its field.")
            try check(other.host === f.host, "Deferred teardown closed the surviving window.")
            try check(f.requests == [["a", "b", "c"]], "Unexpected token requests on document removal: \(f.requests).")
        },
        Case("TokenFieldModelTests.removedWindowWithNativeStatusBar") {
            let f = try Fixture(presentation: .statusBar)
            defer { f.stop() }
            let owner = f.host.primaryWindow
            let bar = try require(owner.statusBar?.view, "Expected a mounted status bar.")
            let editor = try f.focus()
            var exits = 0
            f.host.terminateApplication = { exits += 1 }
            f.reply = { _ in AlertTests.remove(30) }

            try f.type("c,")
            try check(!owner.hasWindowDeclaration && owner.statusBar == nil
                      && f.host.byView[ObjectIdentifier(f.field)] == nil,
                      "Removing the window must retire its declaration, bar and field logically.")
            try check(bar.window === owner.window && f.field.window === owner.window
                      && f.field.editor === editor && exits == 0,
                      "Keep the editor attached and defer closure through the callback.")
            try finishPosted(f)
            try MainLoop.wait { exits != 0 }
            try check(bar.superview == nil && f.field.window == nil && f.field.editor == nil && exits == 1,
                      "Posted teardown must detach the retired editor and close the window once.")
            try check(f.requests == [["a", "b", "c"]], "Closing the window must send exactly one change.")
        },
        Case("TokenFieldModelTests.returnAndCompletion") {
            try withField { f in
                let editor = try f.focus()
                try f.type("wo")
                var selected = 0
                let matches = try f.delegate.tokenField(f.field, completionsForSubstring: "wo",
                    indexOfToken: 2, indexOfSelectedItem: &selected)
                try check(matches as? [String] == ["work", "workshop"] && selected == -1,
                          "Completions follow the typing turn without preselecting a suggestion.")
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                try f.checkTokens(["a", "b", "wo"], "Return must tokenize the actual draft.")
                try check(f.submits == 0, "Return with a draft must not submit the form.")
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                try check(f.submits == 1, "Return without a draft should submit the form.")
                try f.type("tabbed")
                editor.setSelectedRange(NSRange(location: 5, length: 0))
                editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
                try f.checkTokens(["a", "b", "wo", "tabbed"], "Tab commits a draft through the insertion delegate.")
                try check(f.requests.count == 2 && f.submits == 1, "Tab adds one token and leaves the form alone.")
            }
        },
        Case("TokenFieldModelTests.seededControlledEdits") {
            try withField { f in
                var seed: UInt64 = 119
                var expected = ["a", "b"]
                var walk = Coverage()
                for index in 0..<16 {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let token = "tag\(index)"
                    walk.reach("answer \((seed >> 32) % 3)")
                    let answer = switch (seed >> 32) % 3 {
                    case 0: expected + [token]
                    case 1: expected
                    default: [token.uppercased()]
                    }
                    f.reply = { _ in Fixture.tokens(answer) }
                    try f.type(token + ",")
                    try finishPosted(f)
                    expected = answer
                    try f.checkTokens(expected, "A seeded native edit must settle to the latest engine list.")
                }
                try walk.requireAll(["answer 0", "answer 1", "answer 2"])
                try check(f.requests.count == 16, "Each seeded edit should dispatch exactly one change.")
            }
        },
    ]
}

extension TokenFieldModelTests {
    private struct State {
        let fields: [String: ItfValue]

        init(_ step: ItfTrace.State) throws {
            guard case .record(let envelope) = step.values,
                  case .record(let fields) = envelope["state"] else { throw ItfProblem("Missing token field state.") }
            self.fields = fields
        }

        /// What the last key in the queue types.
        func keyText() throws -> String {
            guard case .list(let queue) = fields["queue"], case .record(let key) = queue.last,
                  case .list(let added) = key["added"], case .text(let text) = added.first else { throw ItfProblem("No key waits.") }
            return text
        }

        func tokens(_ key: String) throws -> [String] {
            guard case .list(let tokens) = fields[key] else { throw ItfProblem("Missing token list \(key).") }
            return try tokens.map {
                guard case .text(let text) = $0 else { throw ItfProblem("A model token must be text.") }
                return text
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let f = try Fixture(edited: true)
        defer { f.stop() }

        var gesture: InputStep?
        var waiting: [(request: [String], reply: [UInt8])] = []
        var committed: [String] = ["a", "b"]
        var sent: Int? = 0
        var draft = false
        var marked = false
        var pending: ItfTrace.State?
        var request: [String] = []
        for index in trace.states.indices {
            let step = try trace.state(at: index)
            let expected = try State(step)
            func failure(_ problem: String, stopped: Bool = false) -> ReplayFailure {
                ReplayFailure(model: model, trace: file.path, step: index, problem: problem,
                              expected: step.values.description,
                              observed: .record(["committed": .list(f.field.committed.map(ItfValue.text)),
                                                 "requests": .list(f.requests.map { .list($0.map(ItfValue.text)) })]),
                              stopped: stopped)
            }
            func add(_ request: [String], at place: Int?) throws {
                guard let at = place, at >= 0, at <= request.count,
                      request.count >= committed.count else { throw ItfProblem("Invalid native insertion in model trace.") }
                let additions = Array(request.dropFirst(at).prefix(request.count - committed.count))
                if draft {
                    let editor = try f.focus()
                    // Replace the draft in the same native edit. Updating the
                    // storage here avoids a separate deletion notification.
                    editor.replaceCharacters(in: NSRange(location: committed.count, length: 5), with: "")
                }
                if additions.count == 1 {
                    try f.type(additions[0] + ",", at: at)
                } else {
                    let editor = try f.focus()
                    editor.setSelectedRange(NSRange(location: at, length: 0))
                    try f.read(additions.joined(separator: ","))
                }
            }
            try report(.step(failure("Swift stopped during \(step.action)", stopped: true).description))
            do {
                switch step.action {
                case "init", "removed", "reconcile": break
                case "engineWrites", "applyTokens":
                    f.host.apply([0] + Fixture.tokens(try expected.tokens("engineTokens")))
                case "hold": gesture = try f.hold()
                case "addWaiting":
                    let shown = try expected.tokens("committedTokens")
                    try add(shown, at: step.picks["at"]?.int)
                case "removeWaiting":
                    let editor = try f.focus()
                    editor.setSelectedRange(NSRange(location: try require(step.picks["at"]?.int, "Missing the place."), length: 1))
                    editor.deleteBackward(nil)
                case "keepKey":
                    let at = try require(step.picks["at"]?.int, "Missing the place."), text = try expected.keyText()
                    try f.keep { try f.type(text + ",", at: min(at, f.field.committed.count)) }
                case "release", "turnAccepts", "turnRefuses", "turnRewrites":
                    // An edit of a token that is gone has no turn.
                    if step.action != "release", expected.fields["eventsSent"]?.int != sent {
                        let asked = try expected.tokens("requested"), answer = try expected.tokens("engineTokens")
                        waiting.append((asked, step.action == "turnAccepts" ? [] : Fixture.tokens(answer)))
                    }
                    sent = expected.fields["eventsSent"]?.int
                    // The host runs the turns together. Collect the answers first.
                    guard expected.fields["phase"] == .text("idle") else { continue }
                    let before = f.requests.count
                    f.reply = { _ in waiting[f.requests.count - before - 1].reply }
                    try f.release(try require(gesture, "No gesture waits."))
                    f.reply = nil
                    try check(Array(f.requests.dropFirst(before)) == waiting.map(\.request), "The turns asked for \(f.requests.dropFirst(before)).")
                    waiting = []
                case "mark":
                    let editor = try f.focus()
                    editor.setMarkedText("~", selectedRange: NSRange(location: 1, length: 0),
                                         replacementRange: editor.selectedRange())
                case "completionsForSubstring":
                    try f.type("draft", at: committed.count)
                case "controlTextDidEndEditing":
                    let editor = try f.focus()
                    let range = marked ? editor.markedRange() : NSRange(location: committed.count, length: 5)
                    editor.insertText("", replacementRange: range)
                    try finishPosted(f)
                case "shouldAdd", "controlTextDidChange":
                    // The native turn is synchronous. Apply the next model
                    // answer inside the native callback that sends the event.
                    pending = step
                    request = try expected.tokens("requested")
                    continue
                case "engineAccepts", "engineRefuses", "engineRewrites", "removeNode":
                    if step.action == "removeNode", pending == nil {
                        f.host.apply([0] + AlertTests.remove(1))
                    } else if let edit = pending {
                        let result = try expected.tokens("engineTokens")
                        f.reply = { _ in
                            switch step.action {
                            case "removeNode": AlertTests.remove(1)
                            case "engineAccepts": []
                            default: Fixture.tokens(result)
                            }
                        }
                        if edit.action == "shouldAdd" {
                            try add(request, at: edit.picks["at"]?.int)
                        } else {
                            f.field.request(request, node: f.node, host: f.host)
                        }
                        try check(f.requests.last == request, "The native action sent a different request.")
                        f.reply = nil
                        pending = nil
                        try finishPosted(f)
                    }
                default: throw ItfProblem("Unknown token field action \(step.action).")
                }

                let alive = expected.fields["alive"] == .bool(true)
                try check((f.host.byView[ObjectIdentifier(f.field)] === f.node) == alive,
                          "The field's mounted state differs from the model.")
                try check(f.requests.count == expected.fields["eventsSent"]?.int, "Event count differs from the model.")
                committed = try expected.tokens("committedTokens")
                sent = expected.fields["eventsSent"]?.int
                draft = expected.fields["hasUntokenizedText"] == .bool(true)
                marked = expected.fields["hasMarkedText"] == .bool(true)
                if alive {
                    if expected.fields["phase"] != .text("correcting") {
                        try f.checkTokens(committed, "Native tokens differ after \(step.action).")
                    }
                    try check(f.field.isTyping == (draft || marked), "Native draft presence differs after \(step.action).")
                    try check((f.field.editor?.hasMarkedText() == true) == marked, "Marked state differs from the model.")
                }
            } catch {
                throw failure(String(describing: error))
            }
        }
        return trace.states.count - 1
    }
}
