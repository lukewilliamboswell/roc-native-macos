import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// A person can act again before the app has answered. Each test sends the
/// next input at once and expects the app to see both, in order.
@MainActor
enum InputOrderTests {
    private static let label: UInt32 = 10, button: UInt32 = 20
    private static let commit = "commit Pack green tea"

    static let cases: [Case] = [
        Case("InputOrderTests.clickFollowsOpenDraft") {
            try withDraft { host, _ in
                try press(button, in: host)
                try expect([commit, "click"], "A click overtook the text that was being edited.")
            }
        },
        Case("InputOrderTests.clickFollowsComposedText") {
            try withDraft { host, field in
                let editor = try require(field.editor, "The label is not being edited.")
                editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                try check(editor.hasMarkedText(), "The text system did not compose marked text.")
                try press(button, in: host)
                try expect(["commit あ", "click"], "A click dropped the text that was being composed.")
            }
        },
        Case("InputOrderTests.clickInSheetFollowsOpenDraft") {
            try withDraft(in: AlertTests.elem("ui-sheet", 40, in: 0) + AlertTests.elem("ui-vstack", 41, in: 40), 41) { host, _ in
                try press(button, in: host)
                try expect([commit, "click"], "The sheet's button overtook the text that was being edited.")
            }
        },
        Case("InputOrderTests.clickFollowsFinishedEdit") {
            try withDraft { host, field in
                let window = host.primaryWindow.window
                try check(window.makeFirstResponder(nil) && !field.editing, "The label kept its editor.")
                try press(button, in: host)
                try settle(host)
                try expect([commit, "click"], "A click overtook an edit that had ended.")
            }
        },
        Case("InputOrderTests.lockingKeepsFinishedEdit") {
            try withDraft { host, _ in
                try check(host.primaryWindow.window.makeFirstResponder(nil), "The label kept its editor.")
                host.apply([0] + AlertTests.attr("editing", "locked", at: label))
                try settle(host)
                try expect([commit], "A change of the label dropped its finished edit.")
            }
        },
        Case("InputOrderTests.escapeStillCancels") {
            try withDraft { host, field in
                guard case .delivered = host.press("Escape") else { throw ItfProblem("Could not press Escape.") }
                try check(!field.editing, "Escape left the editor open.")
                try press(button, in: host)
                try expect(["click"], "A cancelled edit was committed.")
            }
        },
        Case("InputOrderTests.boundShortcutFollowsOpenDraft") {
            try withDraft(extra: shortcut("pa----P1:s")) { host, _ in
                guard case .delivered(true) = host.press("cmd+s") else { throw ItfProblem("The app did not hear Command-S.") }
                try expect([commit, "keydown"], "Command-S overtook the text that was being edited.")
            }
            let element = AlertTests.elem("ui-vstack", 30, in: 0) + AlertTests.attr("keymap-down", "paC----1:t", at: 30)
                + listen("keydown", at: 30, kind: 4)
            try withDraft(in: element, 30) { host, _ in
                guard case .delivered(true) = host.press("ctrl+t") else { throw ItfProblem("The app did not hear Control-T.") }
                try expect([commit, "keydown"], "Control-T overtook the text that was being edited.")
            }
        },
        Case("InputOrderTests.editingKeysStayInTheEditor") {
            // The app hears every key, or has bound one that the editor uses.
            try withDraft(extra: shortcut("a*")) { host, field in
                for keymap in ["a*", "paC----1:a"] {
                    host.apply([0] + AlertTests.attr("keymap-down", keymap, at: 30))
                    for chord in ["ctrl+a", "ctrl+e", "ctrl+k", "cmd+ArrowLeft", "cmd+ArrowRight", "x", "cmd+Backspace"] {
                        guard case .delivered = host.press(chord) else { throw ItfProblem("Could not press \(chord).") }
                        try check(field.editor != nil, "\(chord) ended the edit.")
                    }
                    try settle(host)
                    try check(!described().contains { $0.hasPrefix("commit") }, "An editing key committed the text.")
                }
            }
        },
        Case("InputOrderTests.controlChordTheEditorHasNoUseForIsHeard") {
            try withDraft(extra: shortcut("paC----1:9")) { host, _ in
                for (chord, keymap) in [("ctrl+9", "paC----1:9"), ("ctrl+shift+j", "paC-S--1:j")] {
                    host.apply([0] + AlertTests.attr("keymap-down", keymap, at: 30))
                    try openDraft(host)
                    guard case .delivered(true) = host.press(chord) else { throw ItfProblem("The app did not hear \(chord).") }
                    try expect([commit, "keydown"], "\(chord) overtook the text that was being edited.")
                }
            }
        },
        // The editor gets these keys first, so the token is added inside its `keyDown`.
        Case("InputOrderTests.halfTypedTokenAndTheKeysOfItsEditor") {
            for (chord, keymap, isHeard) in [("ctrl+9", "paC----1:9", true), ("F6", "pa-----2:F6", true), ("Escape", "pa-----6:Escape", true),
                                             ("ctrl+a", "paC----1:a", false), ("ctrl+k", "paC----1:k", false)] {
                try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
                    host.apply([0] + AlertTests.elem("ui-token-field", 50, in: 0) + listen("change", at: 50) + shortcut(keymap))
                    let owner = host.primaryWindow
                    owner.window.orderFrontRegardless()
                    defer { owner.window.orderOut(nil) }
                    try check(owner.focus(host.node(50)), "The field took no focus.")
                    let editor = try require(owner.window.firstResponder as? NSTextView, "The field has no editor.")
                    editor.insertText("ab", replacementRange: editor.selectedRange())
                    guard case .delivered(let heard) = host.press(chord), heard == isHeard else { throw ItfProblem("\(chord) went to the wrong place.") }
                    try settle(host)
                    // AppKit makes a token of the text that the caret leaves, as with Control-A.
                    let seen = described()
                    try check(isHeard ? seen == ["input ab", "keydown"] : !seen.contains("keydown"), "\(chord): the app saw \(seen).")
                }
            }
        },
        Case("InputOrderTests.menuChoiceFollowsOpenDraft") {
            let menu = AlertTests.elem("ui-menu-bar", 30, in: 0) + AlertTests.elem("ui-menu", 31, in: 30)
                + AlertTests.attr("title", "Order Tests", at: 31) + AlertTests.elem("ui-menu-item", 32, in: 31)
                + AlertTests.attr("title", "Save", at: 32) + listen("select", at: 32)
            try withDraft(extra: menu) { host, _ in
                let item = try require(host.menuMirror.item(host.node(32)), "Missing native menu item.")
                let native = try require(item.menu, "The item has no menu.")
                native.performActionForItem(at: native.index(of: item))
                try expect([commit, "select"], "A menu command overtook the text that was being edited.")
            }
        },
        Case("InputOrderTests.givenFilesFollowOpenDraft") {
            let page = AlertTests.elem("ui-paste-files", 70, in: 0) + listen("paste", at: 70, kind: 2)
                + AlertTests.elem("ui-drop-zone", 71, in: 0) + listen("drop", at: 71, kind: 2)
            let board = Clipboard.ownBoard()
            defer { board.releaseGlobally() }
            board.clearContents()
            let file = FileManager.default.currentDirectoryPath + "/host/tests/corpus/todos-declarations.bin"
            try check(board.writeObjects([NSURL(fileURLWithPath: file)]), "The file was not copied.")
            for isPaste in [true, false] {
                try withDraft(extra: page, services: .files) { host, _ in
                    host.clipboard = Clipboard(board)
                    if isPaste {
                        host.primaryWindow.editAnswers.paste(nil)
                    } else {
                        let zone = try require(host.node(71).view as? DropZoneView, "Missing drop zone.")
                        try check(zone.performDragOperation(DragInfo(from: nil, with: board)), "The drop zone refused a file.")
                    }
                    try settle(host)
                    try expect([commit, isPaste ? "paste" : "drop"], "Files overtook the text that was being edited.")
                }
            }
        },
        Case("InputOrderTests.quitFollowsOpenDraft") {
            try withDraft { host, _ in
                try check(host.shouldTerminate(keyWindow: host.primaryWindow.window) == .terminateNow, "The app did not quit.")
                try expect([commit], "Quitting dropped the text that was being edited.")
            }
        },
        Case("InputOrderTests.quitFollowsFinishedEdit") {
            try withDraft { host, _ in
                try check(host.primaryWindow.window.makeFirstResponder(nil), "The label kept its editor.")
                try check(host.shouldTerminate(keyWindow: host.primaryWindow.window) == .terminateNow, "The app did not quit.")
                try expect([commit], "Quitting dropped an edit that had ended.")
            }
        },
        Case("InputOrderTests.quitStoresWhatTheOpenDraftSaves") {
            try withDraft(services: .core) { host, _ in
                let service = try require(host.fileService, "Missing file service."), inFlight = InFlight()
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
                let stored = StoredFiles(at: (folder, true), counting: inFlight)
                defer { stored.removeTemporary() }
                service.storedFiles = stored
                host.quitWait = QuitWait(for: inFlight, ask: nil)
                let source = "host/tests/corpus/todos-declarations.bin"
                let entry = try require(FileEntry.open(source).file, "Missing fixture.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                AlertTests.answer = { event in
                    guard event.node == label else { return [] }
                    var body: [UInt8] = []
                    Wire.putU64(&body, 0)
                    Wire.putU64(&body, entry.size)
                    Wire.putStr(&body, "notes")
                    return [0] + ServiceTableTests.effect(3, kind: 61, handles: [RocBoxU64.value(of: box)], body: body)
                }
                defer { AlertTests.answer = nil }
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                try check(host.shouldTerminate(keyWindow: host.primaryWindow.window) == .terminateLater,
                          "Quitting did not wait for the file that the text saves.")
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true] && FileManager.default.contentsEqual(atPath: folder + "/notes", andPath: source),
                          "The app quit without the whole file.")
            }
        },
        Case("InputOrderTests.quitFollowsComposedField") {
            try withDraft(extra: AlertTests.elem("ui-text-field", 50, in: 0) + listen("input", at: 50)) { host, _ in
                let owner = host.primaryWindow
                try check(owner.focus(host.node(50)), "Could not focus the text field.")
                try settle(host)
                let editor = try require(owner.window.firstResponder as? NSTextView, "The text field has no editor.")
                editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: 0))
                try check(host.shouldTerminate(keyWindow: owner.window) == .terminateNow, "The app did not quit.")
                try expect([commit, "input あ"], "Quitting dropped the text that was being composed.")
            }
        },
        Case("InputOrderTests.closeFollowsOpenDraft") {
            try withDraft { host, _ in
                try check(host.shouldClose(host.primaryWindow.window), "The window did not close.")
                try expect([commit], "Closing the window dropped the text that was being edited.")
            }
        },
        Case("InputOrderTests.pageQuitFollowsWhatWasDoneMeanwhile") {
            try withDraft { host, _ in
                var reply: NSApplication.TerminateReply?
                host.terminateApplication = { reply = host.shouldTerminate(keyWindow: host.primaryWindow.window) }
                host.lifecycleCommands.append(.quit)
                host.settleWindowLifecycle()
                host.turnQueue.enqueue(QueuedEvent(node: button, handler: button, payload: []))
                try MainLoop.wait { reply != nil }
                try check(reply == .terminateNow, "The app did not quit.")
                try expect(["click", commit], "The quit that the page asked for dropped input.")
            }
        },
        Case("InputOrderTests.pageQuitNowKeepsTheDraft") {
            try withDraft { host, _ in
                host.lifecycleCommands.append(.quitNow)
                host.settleWindowLifecycle()
                try check(!host.canTurn(), "The app did not quit.")
                try expect([commit], "Quitting at once dropped the text that was being edited.")
            }
        },
        Case("InputOrderTests.closedWindowKeepsWhatWasDoneBefore") {
            try withDraft { host, _ in
                host.windowDidCommitClose(host.primaryWindow.window)
                host.turnQueue.enqueue(QueuedEvent(node: button, handler: button, payload: []))
                try MainLoop.wait { !host.canTurn() }
                try expect(["click", commit], "The closed window dropped input.")
            }
        },
        Case("InputOrderTests.heldQuitAsksBeforeTheNextPress") {
            let window = AlertTests.elem("ui-window", 60, in: 0) + listen("close-request", at: 60)
            try withDraft(in: window, 60) { host, _ in
                host.apply([0, 25, 1])
                try check(host.shouldTerminate(keyWindow: host.primaryWindow.window) == .terminateLater, "The guard did not hold quit.")
                try expect([commit], "The close request ran before macOS had its reply.")
                _ = host.receive(try press(.leftMouseDown, in: host))
                try expect([commit, "close-request"], "A press overtook the close request.")
                try settle(host)
            }
        },
        // The close handler decides to quit while the person types on.
        Case("InputOrderTests.quitNowAnswersAHeldQuit") {
            let window = AlertTests.elem("ui-window", 60, in: 0) + listen("close-request", at: 60)
            try withDraft(in: window, 60) { host, _ in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1])
                try check(host.shouldTerminate(keyWindow: host.primaryWindow.window) == .terminateLater, "The guard did not hold quit.")
                AlertTests.answer = { event in
                    if event.node == 60 {
                        host.lifecycleCommands.append(.quitNow)
                        host.turnQueue.enqueue(QueuedEvent(node: button, handler: button, payload: []))
                    }
                    return []
                }
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true], "macOS heard \(replies) from an app that quits.")
                try expect([commit, "close-request", "click"], "Quitting dropped input.")
            }
        },
        // A window closes in answer to a quit, during which a save failed. The app cancels
        // the quit when it hears the text that the person was still editing in another window.
        Case("InputOrderTests.waitingInputCanGiveTheQuitBack") {
            var windows = AlertTests.elem("ui-windows", 59, in: 0)
            for id in [UInt32(60), 61] { windows += AlertTests.elem("ui-window", id, in: 59) + listen("close-request", at: id) }
            try withDraft(in: windows, 61) { host, _ in
                let files = InFlight()
                var notices: [QuitNotice] = [], answered: (@MainActor (QuitNotice.Choice?) -> Void)?
                host.quitWait = QuitWait(for: files, later: { _ in }) { notice, answer in
                    notices.append(notice)
                    answered = answer
                    return StillAlert()
                }
                host.quitWait.isQuitting = { [unowned host] in host.isQuitting }
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1])
                AlertTests.answer = { $0.node == 60 ? [0] + AlertTests.alert("Save?", id: 200, in: 60) : [] }
                let first = try require(host.documentWindows.first { $0.declarationNode === host.node(60) }, "The window is missing.")
                try check(host.shouldTerminate(keyWindow: first.window) == .terminateLater, "The guard did not hold quit.")
                try settle(host)
                try check(host.lifecycle.asking, "The window was not asked.")
                files.end(files.begin(.saving), .failed(0))
                try MainLoop.wait { files.active(in: 0..<files.next).isEmpty }
                try openDraft(host)
                AlertTests.answer = { event in
                    if event.node == label { host.lifecycleCommands.append(.cancel) }
                    return []
                }
                host.lifecycle.guardOn = false
                // The person chose Don't Save.
                host.answersQuit(in: first)
                host.timed { [0] + AlertTests.remove(60) }
                try MainLoop.wait { !notices.isEmpty || !replies.isEmpty }
                try expect([commit], "The text that was being edited was dropped.")
                try check(notices.map(\.buttons) == [[.ok]] && replies.isEmpty, "The person was told \(notices), and macOS heard \(replies).")
                answered?(.ok)
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [false] && host.canTurn() && !host.lifecycle.leaving, "macOS heard \(replies) about a quit that was given back.")
            }
        },
        Case("InputOrderTests.nothingOpensOnceTheAppQuits") {
            for closing in [false, true] {
                try withDraft { host, _ in
                    let owner = host.primaryWindow
                    let sheets = QueuedSheets()
                    owner.sheetPresenter = sheets
                    AlertTests.answer = { _ in [0] + AlertTests.alert("Save?", id: 200) }
                    if closing {
                        host.windowDidCommitClose(owner.window)
                    } else {
                        host.lifecycleCommands.append(.quitNow)
                        host.settleWindowLifecycle()
                    }
                    try MainLoop.wait { !host.canTurn() }
                    try expect([commit], "Quitting dropped the text that was being edited.")
                    try check(sheets.alerts.isEmpty, "An alert that nobody can answer opened.")
                }
            }
        },
        Case("InputOrderTests.followUpHasItsPlace") {
            try withDraft { host, _ in
                host.dispatch("click", at: host.node(button), order: .nextTurn)
                host.afterInput {
                    host.send(50, 50, Array("follow".utf8))
                    host.send(50, 50, Array("up".utf8))
                }
                host.turnQueue.enqueue(QueuedEvent(node: button, handler: button, payload: []))
                try settle(host)
                try expect([commit, "click", "input follow", "input up", "click"], "A follow-up left its place.")
            }
        },
        // AppKit writes to its view after the callback, so what the host does
        // about that cannot run inside it.
        Case("InputOrderTests.stepWaitsForItsCallback") {
            try withDraft { host, _ in
                host.afterInput { host.send(50, 50, Array("step".utf8)) }
                host.dispatch("click", at: host.node(button))
                host.send([QueuedEvent(node: button, handler: button, payload: [])], as: .event)
                try expect([], "A step ran inside the callback that queued it.")
                try settle(host)
                try expect(["input step", commit, "click", "click"], "Input left its place.")
                host.dispatch("click", at: host.node(button))
                try expect(["input step", commit, "click", "click", "click"], "A later click waited for nothing.")
            }
        },
        Case("InputOrderTests.composingKeepsItsKeys") {
            try withDraft(extra: shortcut("paC----1:9")) { host, field in
                let editor = try require(field.editor, "The label is not being edited.")
                editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                _ = host.press("ctrl+9")
                try settle(host)
                try check(!described().contains("keydown"), "A shortcut took a key of the input method.")
            }
        },
        Case("InputOrderTests.clickOutsideAWindowLeavesATrace") {
            let window = AlertTests.elem("ui-window", 60, in: 0)
            try withDraft(in: window, 60) { host, _ in
                let click = host.node(button)
                host.apply([0] + AlertTests.remove(button))
                let before = host.primaryWindow.work.inputIgnored
                host.dispatch("click", at: click)
                try check(host.primaryWindow.work.inputIgnored == before + 1, "A click on a removed button left no trace.")
            }
        },
        Case("InputOrderTests.hoverLeavingAViewKeepsTheDraft") {
            let hovered = AlertTests.elem("ui-hover", 80, in: 0) + listen("hover", at: 80)
                + AlertTests.elem("ui-text", 81, in: 80) + AlertTests.text("Tile", 82, in: 81)
            try withDraft(extra: hovered) { host, field in
                let window = host.primaryWindow
                window.hover(window.chain(under: try require(host.node(81).view, "Missing text.")), time: 0)
                window.leaveHover(host.node(80))
                try settle(host)
                try check(AlertTests.events.map(\.payload) == [Array("enter".utf8), Array("leave".utf8)], "The app saw \(described()).")
                try check(field.editing, "The pointer leaving a view ended the text that was being edited.")
            }
        },
        Case("InputOrderTests.closeRequestFollowsOpenDraft") {
            let window = AlertTests.elem("ui-window", 60, in: 0) + listen("close-request", at: 60)
            try withDraft(in: window, 60) { host, _ in
                try check(!host.shouldClose(host.primaryWindow.window), "The window ignored its close handler.")
                try expect([commit, "close-request"], "The close request overtook the text that was being edited.")
            }
        },
        // None of these takes the focus from the label.
        Case("InputOrderTests.everyActionFollowsOpenDraft") {
            try withDraft(extra: controls) { host, field in
                for (name, act) in actions {
                    try openDraft(host)
                    try check(field.editing, "\(name): the label is not being edited.")
                    try act(host)
                    try settle(host)
                    let handlers = AlertTests.events.map(\.handler)
                    try check(handlers.count == 2 && handlers.first == label, "\(name) overtook the open text: \(handlers).")
                }
            }
        },
        Case("InputOrderTests.clickFollowsComposedField") {
            try withDraft(extra: AlertTests.elem("ui-text-field", 50, in: 0) + listen("input", at: 50)) { host, _ in
                try check(host.primaryWindow.focus(host.node(50)), "Could not focus the text field.")
                try settle(host)
                let editor = try require(host.primaryWindow.window.firstResponder as? NSTextView, "The text field has no editor.")
                editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: 0))
                try press(button, in: host)
                try check(!editor.hasMarkedText(), "The click left the input method composing.")
                try settle(host)
                try expect([commit, "input あ", "click"], "A click overtook the text that was being composed.")
            }
        },
        Case("InputOrderTests.composedTextRemovesTheClickedButton") {
            try withDraft(extra: AlertTests.elem("ui-text-field", 50, in: 0) + listen("input", at: 50)) { host, _ in
                try check(host.primaryWindow.focus(host.node(50)), "No focus.")
                try settle(host)
                AlertTests.events.removeAll()
                let editor = try require(host.primaryWindow.window.firstResponder as? NSTextView, "No editor.")
                editor.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: 0, length: 0))
                AlertTests.answer = { event in
                    guard event.node == 50 else { return [] }
                    return [0] + AlertTests.remove(button) + AlertTests.elem("ui-button", button, in: 0) + listen("click", at: button)
                }
                try press(button, in: host)
                try settle(host)
                try expect(["input あ"], "The click reached the button that took the id.")
            }
        },
        Case("InputOrderTests.pressRunsWaitingInputButNoAnswer") {
            try withDraft { host, _ in
                for type: NSEvent.EventType in [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown] {
                    try openDraft(host)
                    var answered = false
                    MainActorFIFO.shared.post { answered = true }
                    host.dispatch("click", at: host.node(button), order: .nextTurn)
                    // The monitor sees the event as AppKit does, before any view.
                    NSApp.sendEvent(try press(type, in: host))
                    try expect([commit, "click"], "The next press ran before what waited.")
                    try check(!answered, "A press let an answer run first, which can move what the person aimed at.")
                    try settle(host)
                }
            }
        },
        // Layout runs inside a turn, and inside an update without one.
        Case("InputOrderTests.pressDuringLayoutRunsNothing") {
            for inTurn in [false, true] {
                try withDraft { host, _ in
                    let change: [UInt8] = [0] + AlertTests.text("Finished", 90, in: button)
                    AlertTests.answer = { $0.node == 70 ? change : [] }
                    let mouse = try press(.leftMouseDown, in: host)
                    var seen: Int?
                    let probe = LayoutProbe()
                    probe.onLayout = {
                        let before = AlertTests.events.count
                        host.turnQueue.enqueue(QueuedEvent(node: button, handler: button, payload: []))
                        _ = host.receive(mouse)
                        seen = AlertTests.events.count - before
                    }
                    try require(host.root.view, "The page has no view.").addSubview(probe)
                    probe.needsLayout = true
                    if inTurn { host.send(70, 70, [], event: .passing) } else { host.apply(change) }
                    probe.removeFromSuperview()
                    try check(seen == 0, "A press during layout ran \(String(describing: seen)) turns.")
                    try settle(host)
                    try check(described().last == "click", "The event from the layout was lost.")
                }
            }
        },
        Case("InputOrderTests.reloadFollowsOpenDraft") {
            try withDraft { host, _ in
                let app = AppDelegate(spec: nil)
                app.grants.seal([0, 0, 0, 0, 0], register: {})
                app.host = host
                let fresh = try require(app.reload(), "The app did not reload.")
                fresh.stop()
                try check(described().first == commit, "Reloading dropped the text that was being edited.")
            }
        },
        Case("InputOrderTests.removedElementKeepsItsEventsFromItsSuccessor") {
            try withDraft { host, _ in
                host.dispatch("click", at: host.node(button), order: .nextTurn)
                var replacement: [UInt8] = [0] + AlertTests.remove(button)
                replacement += AlertTests.elem("ui-button", button, in: 0) + listen("click", at: button)
                host.apply(replacement)
                try settle(host)
                try expect([commit], "A click reached the button that took the id of the one that left.")
            }
        },
        Case("InputOrderTests.quitDuringATurnKeepsTheDraft") {
            try withDraft { host, field in
                AlertTests.answer = { event in
                    guard event.node == 70 else { return [] }
                    let reply = host.shouldTerminate(keyWindow: host.primaryWindow.window)
                    return reply == .terminateCancel ? [] : [0] + AlertTests.remove(label)
                }
                // A service event is no action, so the label stays open until the turn asks.
                host.send(70, 70, [], event: .passing)
                try settle(host)
                try check(!field.editing, "Quitting during a turn left the text open.")
                try check(AlertTests.events.contains { $0.node == label }, "Quitting during a turn dropped the text.")
            }
        },
        Case("InputOrderTests.ignoredInputLeavesATrace") {
            try withDraft { host, _ in
                AlertTests.answer = { $0.node == button ? [0] + AlertTests.remove(button) : [] }
                let click = host.node(button)
                host.dispatch("click", at: click, order: .nextTurn)
                host.dispatch("click", at: click, order: .nextTurn)
                let before = host.primaryWindow.work.inputIgnored
                try settle(host)
                try expect([commit, "click"], "A removed button was clicked again.")
                try check(host.primaryWindow.work.inputIgnored - before == 1, "The second click left no trace.")
            }
        },
        Case("InputOrderTests.inputKeepsItsOrderAmongManyAnswers") {
            try withDraft { host, _ in
                // Longer turns only mean fewer answers in a pass.
                AlertTests.answer = { event in
                    if event.node == Wire.effectNode { usleep(1000) }
                    return []
                }
                let count = 60
                let answered = { AlertTests.events.count { $0.node == Wire.effectNode } }
                for id in UInt64(1)...UInt64(count) {
                    host.requests.begin(id, kind: 3, handler: nil, allowsUpdates: false)
                    let request = try require(host.request(id), "The request is not in flight.")
                    MainActorFIFO.shared.post { host.answer(request, tag: 0, [], last: true) }
                }
                var answersBeforeClick: Int?, failed: (any Error)?
                let click = MainActorOrderTests.InputPort(ran: answered) {
                    do { try press(button, in: host) } catch { failed = error }
                    answersBeforeClick = answered()
                }
                // The person leaves the label, and then clicks.
                let edit = MainActorOrderTests.InputPort(ran: answered) {
                    if !host.primaryWindow.window.makeFirstResponder(nil) { failed = ItfProblem("The label kept its editor.") }
                    click.send()
                }
                defer {
                    edit.close()
                    click.close()
                }
                edit.send()
                try MainLoop.wait { answered() == count && answersBeforeClick != nil }
                if let failed { throw failed }
                let input = AlertTests.events.filter { $0.node != Wire.effectNode }.map(\.node)
                try check(input == [label, button], "The app heard \(input) in place of the edit and then the click.")
                try check(answersBeforeClick! < count, "The click ran after every answer.")
            }
        },
        Case("InputOrderTests.clickFollowsInputQueuedDuringDirectTurn") {
            try withDraft { host, _ in
                host.turnQueue.enqueue(QueuedEvent(node: label, handler: label, payload: Array("older".utf8)))
                try press(button, in: host)
                try check(described().prefix(2) == ["commit older", commit] && described().last == "click",
                          "The app saw \(described()).")
            }
        },
    ]

    private final class StillAlert: QuitAlert {
        func update(_ notice: QuitNotice) {}
        func end() {}
    }

    private static func withDraft(in container: [UInt8] = [], _ parent: UInt32 = 0, extra: [UInt8] = [],
                                  services: ServiceRegistry = ServiceRegistry(), _ run: (Host, EditableLabel) throws -> Void) throws {
        try AlertTests.withHost(services: services, deferredWindow: false, nativeKeys: true) { host in
            var batch: [UInt8] = [0] + container
            batch += AlertTests.elem("ui-editable-text", label, in: parent)
            batch += AlertTests.attr("value", "Pack tea", at: label) + listen("commit", at: label)
            batch += AlertTests.elem("ui-button", button, in: parent)
            batch += AlertTests.text("Done", button + 1, in: button) + listen("click", at: button)
            host.apply(batch + extra)
            let owner = try require(host.window(of: host.node(label)), "The label has no window.")
            owner.window.orderFrontRegardless()
            defer { owner.window.orderOut(nil) }
            try run(host, try openDraft(host))
        }
    }

    /// Edit the label and forget what the app has seen. A test with several
    /// inputs begins each of them so.
    @discardableResult
    private static func openDraft(_ host: Host) throws -> EditableLabel {
        let owner = try require(host.window(of: host.node(label)), "The label has no window.")
        let field = try require(host.node(label).view as? EditableLabel, "Missing label.")
        try check(owner.focus(host.node(label)), "The label did not open.")
        let editor = try require(field.editor, "The label has no editor.")
        field.replaceDraft(with: "Pack green tea", range: NSRange(location: 0, length: editor.string.utf16.count))
        try settle(host)
        AlertTests.events.removeAll()
        return field
    }

    private static let controls: [UInt8] = {
        var batch = AlertTests.elem("ui-slider", 70, in: 0) + AlertTests.attr("value", "50", at: 70) + listen("input", at: 70)
        batch += AlertTests.elem("ui-list", 71, in: 0) + AlertTests.elem("ui-row", 72, in: 71)
        batch += listen("select", at: 72) + listen("activate", at: 72)
        batch += AlertTests.elem("ui-tiles", 73, in: 0) + AlertTests.attr("tile-size", "20 10", at: 73)
        batch += AlertTests.elem("ui-tile", 74, in: 73) + listen("select", at: 74) + listen("activate", at: 74)
        batch += AlertTests.elem("ui-toolbar", 75, in: 0) + AlertTests.elem("ui-toolbar-item", 76, in: 75)
        batch += AlertTests.attr("key", "send", at: 76) + AlertTests.attr("title", "Send", at: 76) + listen("select", at: 76)
        batch += AlertTests.elem("ui-popover", 77, in: 0) + AlertTests.attr("presentation", "presented", at: 77)
        batch += AlertTests.elem("ui-popover-anchor", 78, in: 77) + AlertTests.elem("ui-button", 79, in: 78)
        batch += AlertTests.elem("ui-text", 80, in: 77) + AlertTests.text("More", 81, in: 80) + listen("dismiss", at: 77)
        return batch
    }()

    private static let actions: [(String, (Host) throws -> Void)] = [
        ("slider", { host in
            let slider = try require(host.node(70).view as? NSSlider, "Missing slider.")
            slider.integerValue = 60
            _ = slider.sendAction(slider.action, to: slider.target)
        }),
        ("row selection", { host in try container(71, in: host).select(host.node(72), gesture: .plain) }),
        ("row activation", { host in try container(71, in: host).activate(host.node(72)) }),
        ("tile selection", { host in try container(73, in: host).select(host.node(74), gesture: .plain) }),
        ("tile activation", { host in try container(73, in: host).activate(host.node(74)) }),
        ("toolbar item", { host in try check(host.primaryWindow.toolbar.press(host.node(76)), "The toolbar item is unavailable.") }),
        ("popover dismissal", { host in
            let popover = try require(host.primaryWindow.popover(host.node(77)), "Missing popover.")
            _ = popover.requestDismissal()
        }),
    ]

    private static func container(_ id: UInt32, in host: Host) throws -> RowContainer {
        try require(host.node(id).view as? RowContainer, "Missing rows.")
    }

    private static func press(_ type: NSEvent.EventType, in host: Host) throws -> NSEvent {
        let window = host.primaryWindow.window
        if type == .keyDown {
            return try require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, characters: "\u{F70C}",
                                                charactersIgnoringModifiers: "\u{F70C}", isARepeat: false, keyCode: 100), "No key event.")
        }
        // Over the title bar, where no control hears it.
        return try require(NSEvent.mouseEvent(with: type, location: NSPoint(x: window.frame.width / 2, y: window.frame.height - 3),
                                              modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 1, clickCount: 1, pressure: 0), "No mouse event.")
    }

    private final class LayoutProbe: NSView {
        var onLayout: (() -> Void)?

        override func layout() {
            super.layout()
            let body = onLayout
            onLayout = nil
            body?()
        }
    }

    private static func shortcut(_ keymap: String) -> [UInt8] {
        AlertTests.elem("ui-shortcut", 30, in: 0) + AlertTests.attr("keymap-down", keymap, at: 30)
            + listen("keydown", at: 30, kind: 4, policies: 16)
    }

    static func listen(_ event: String, at id: UInt32, kind: UInt8 = 0, policies: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, event)
        bytes.append(kind)
        Wire.putU32(&bytes, policies)
        return bytes
    }

    /// `performClick` also runs the main run loop, for as long as AppKit shows the
    /// button pressed. How much of what waits runs then depends on the screen.
    private static func press(_ id: UInt32, in host: Host) throws {
        let button = try require(host.node(id).view as? NSButton, "Missing button.")
        try check(button.sendAction(button.action, to: button.target), "The button sent no action.")
    }

    private static func settle(_ host: Host) throws { try MainLoop.wait { host.pending.posted == 0 } }

    /// What the app saw, by the listener's name, with the text of a commit.
    private static func described() -> [String] {
        AlertTests.events.map { event in
            let text = String(decoding: event.payload, as: UTF8.self)
            switch event.node {
            case label: return "commit \(text)"
            case button: return "click"
            case 30: return "keydown"
            case 32: return "select"
            case 50: return "input \(text)"
            case 60: return "close-request"
            case 70: return "paste"
            case 71: return "drop"
            default: return "node \(event.node)"
            }
        }
    }

    private static func expect(_ wanted: [String], _ problem: String) throws {
        try check(described() == wanted, "\(problem) The app saw \(described()).")
    }
}
