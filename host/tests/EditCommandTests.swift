import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import RocABI
@testable import RocHost

/// The Edit menu as AppKit opens it, for a page that answers Undo and Delete.
@MainActor
enum EditCommandTests {
    static let cases: [Case] = [
        Case("EditCommandTests.itemsFollowTheFocus") { try itemsFollowTheFocus() },
        Case("EditCommandTests.newestAnswerCounts") { try newestAnswerCounts() },
        Case("EditCommandTests.chosenBehindAChange") { try chosenBehindAChange() },
        Case("EditCommandTests.paneKeepsItsDelete") { try paneKeepsItsDelete() },
        Case("EditCommandTests.sideOfASplitKeepsItsDelete") { try sideOfASplitKeepsItsDelete() },
        Case("EditCommandTests.aSplitInASplitGoesOutwards") { try aSplitInASplitGoesOutwards() },
        Case("EditCommandTests.aPopoverHasSidesOfItsOwn") { try aPopoverHasSidesOfItsOwn() },
        Case("EditCommandTests.pastedFilesFollowTheFocus") { try pastedFilesFollowTheFocus() },
        Case("EditCommandTests.aPastedTextGoesToTheAppOrTheFocus") { try aPastedTextGoesToTheAppOrTheFocus() },
        Case("EditCommandTests.aTextKeepsPasteOutOfReachOfTheApp") { try aTextKeepsPasteOutOfReachOfTheApp() },
        Case("EditCommandTests.colourPanelLeavesUndoToThePage") { try colourPanelLeavesUndoToThePage() },
    ]

    private static let area: UInt32 = 1, undo: UInt32 = 20, delete: UInt32 = 21, cut: UInt32 = 22

    private static func answer(_ id: UInt32, _ command: String, title: String? = nil, in parent: UInt32 = 0) -> [UInt8] {
        AlertTests.elem("ui-edit-command", id, in: parent) + AlertTests.attr("command", command, at: id)
            + (title.map { AlertTests.attr("title", $0, at: id) } ?? []) + InputOrderTests.listen("select", at: id)
    }

    private static func withPage(_ body: (Host, NSWindow, NSMenu) throws -> Void) throws {
        var page = AlertTests.elem("ui-text-area", area, in: 0) + AlertTests.attr("value", "", at: area)
        page += InputOrderTests.listen("input", at: area, kind: 1)
        page += answer(undo, "undo", title: "Undo Move") + answer(delete, "delete", title: "Delete Tree") + answer(cut, "cut")
        try withMenu(over: page, body)
    }

    private static func withMenu(over page: [UInt8], services: ServiceRegistry = ServiceRegistry(), _ body: (Host, NSWindow, NSMenu) throws -> Void) throws {
        let app = try require(KeyWindowApplication.shared as? KeyWindowApplication, "Expected the application of the tests.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        let menus = (app.mainMenu, app.servicesMenu, app.windowsMenu)
        app.delegate = delegate
        defer {
            app.delegate = nil
            (app.mainMenu, app.servicesMenu, app.windowsMenu) = menus
        }
        Menus.buildStandardBar(delegate: delegate)
        let edit = try require(app.mainMenu?.item(withTitle: "Edit")?.submenu, "Missing Edit menu.")
        try AlertTests.withHost(services: services, deferredWindow: false, nativeKeys: true) { host in
            host.apply([0] + page)
            AlertTests.answer = { event in
                event.node == area ? [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: area) : []
            }
            delegate.host = host
            let window = host.primaryWindow.window
            app.testKeyWindow = window
            defer { (delegate.host, app.testKeyWindow) = (nil, nil) }
            try body(host, window, edit)
        }
    }

    private static func item(_ selector: Selector, in menu: NSMenu) throws -> NSMenuItem {
        try require(menu.items.first { $0.action == selector }, "The Edit menu has no \(selector).")
    }

    private static func expect(_ menu: NSMenu, _ selector: Selector, _ title: String, _ enabled: Bool, _ when: String) throws {
        menu.update()
        let item = try item(selector, in: menu)
        try check(item.title == title && item.isEnabled == enabled, "\(when) the menu shows \(item.title), enabled \(item.isEnabled).")
    }

    private static func choose(_ selector: Selector, in menu: NSMenu) throws {
        menu.performActionForItem(at: menu.index(of: try item(selector, in: menu)))
    }

    private static func pasteFiles(_ id: UInt32, in parent: UInt32 = 0) -> [UInt8] {
        AlertTests.elem("ui-paste-files", id, in: parent) + InputOrderTests.listen("paste", at: id, kind: 2)
    }

    /// The menu item, from the clipboard to the open files. A spec can't show what a text
    /// keeps, because AppKit's own Paste reads the person's clipboard.
    private static func pastedFilesFollowTheFocus() throws {
        let pasting = #selector(EditAnswers.paste(_:)), corpus = FileManager.default.currentDirectoryPath + "/host/tests/corpus"
        let file = corpus + "/todos-declarations.bin"
        let page = AlertTests.elem("ui-text-area", area, in: 0) + InputOrderTests.listen("input", at: area, kind: 1)
            + AlertTests.elem("ui-text", 2, in: 0) + pasteFiles(30) + pasteFiles(31)
        try withMenu(over: page, services: .files) { host, window, edit in
            let board = Clipboard.ownBoard()
            defer { board.releaseGlobally() }
            host.clipboard = Clipboard(board)
            window.makeFirstResponder(nil)
            try expect(edit, pasting, "Paste", false, "With an empty clipboard")
            board.clearContents()
            try check(board.writeObjects(["words" as NSString]), "The text was not copied.")
            try expect(edit, pasting, "Paste", false, "With a text on the clipboard")
            board.clearContents()
            try check(board.writeObjects([file, corpus, file].map { NSURL(fileURLWithPath: $0) }), "The files were not copied.")
            try expect(edit, pasting, "Paste", true, "With files on the clipboard")

            let text = try require(host.primaryWindow.focusView(host.node(area)) as? NSTextView, "Expected a text view.")
            window.makeFirstResponder(text)
            let item = try item(pasting, in: edit)
            @MainActor func answers(_ item: NSMenuItem) -> Bool { EditAnswers.find(for: item, in: window, main: window) != nil }
            try check(answers(item), "A text with the focus kept the files.")
            let click = try require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "Missing click.")
            let offered = try require(text.menu(for: click)?.items.first { $0.action == pasting }, "The context menu of a text has no Paste.")
            try check(offered.target == nil && answers(offered), "Paste in the context menu of a text isn't the one of the Edit menu.")
            let matching = NSMenuItem(title: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "")
            try check(!answers(matching), "The app took Paste and Match Style from a text.")
            text.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try check(!answers(item), "The app took Paste from a text while an input method was composing.")
            text.unmarkText()
            for other in ["words" as NSString, try require(NSURL(string: "https://example.com/a.txt"), "Missing URL.")] as [any NSPasteboardWriting] {
                board.clearContents()
                try check(board.writeObjects([other]) && !answers(item), "The app took \(other) from a text.")
            }
            let broken = NSPasteboardItem()
            broken.setString("", forType: .fileURL)
            board.clearContents()
            try check(board.writeObjects([broken]) && board.types?.contains(.fileURL) == true, "The board has no address to refuse.")
            AlertTests.events = []
            let other = PasteCounter(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
            window.contentView?.addSubview(other)
            try check(window.makeFirstResponder(other) && answers(item), "The app doesn't answer a paste of files.")
            host.primaryWindow.editAnswers.paste(nil)
            try check(other.pastes == 1, "The text didn't get back a paste without a usable address.")
            // Something else is copied after the menu asked who takes the paste.
            board.clearContents()
            try check(board.writeObjects([NSURL(fileURLWithPath: file)]) && answers(item), "The app doesn't answer a paste of files.")
            board.clearContents()
            try check(board.writeObjects(["words" as NSString]), "The text was not copied.")
            host.primaryWindow.editAnswers.paste(nil)
            try check(other.pastes == 2, "A paste was lost because the clipboard changed.")
            let brokenAgain = NSPasteboardItem()
            brokenAgain.setString("", forType: .fileURL)
            board.clearContents()
            try check(board.writeObjects([brokenAgain]), "The broken address was not copied again.")
            window.makeFirstResponder(nil)
            other.removeFromSuperview()
            let ignored = host.primaryWindow.work.inputIgnored
            host.primaryWindow.editAnswers.paste(nil)
            try check(host.primaryWindow.work.inputIgnored == ignored + 1 && AlertTests.events.isEmpty, "Nobody heard that the paste has no file.")
            window.makeFirstResponder(text)
            let picture = NSPasteboardItem()
            picture.setData(Data([1]), forType: .png)
            board.clearContents()
            try check(board.writeObjects([picture]) && !answers(item), "The app took a picture that it doesn't want.")
            host.apply([0] + AlertTests.attr("pictures", "take", at: 31))
            try check(answers(item), "A text kept a picture that it can't take.")
            board.clearContents()
            let table = NSPasteboardItem()
            table.setData(Data([1]), forType: .tiff)
            table.setString("1\t2", forType: .string)
            try check(board.writeObjects([table]) && !answers(item), "A text lost its paste to the picture beside the words.")
            window.makeFirstResponder(nil)
            try check(answers(item), "Nobody gets a picture with a text beside it.")
            window.makeFirstResponder(text)
            text.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            board.clearContents()
            let alone = NSPasteboardItem()
            alone.setData(Data([1]), forType: .png)
            try check(board.writeObjects([alone]) && !answers(item), "The app took a picture while an input method was composing.")
            text.unmarkText()
            board.clearContents()
            try check(board.writeObjects([file, corpus, file].map { NSURL(fileURLWithPath: $0) }), "The files were not copied again.")
            window.makeFirstResponder(nil)

            host.primaryWindow.alertFocusHeld = true
            try expect(edit, pasting, "Paste", false, "Under an alert")
            host.primaryWindow.alertFocusHeld = false
            try expect(edit, pasting, "Paste", true, "After the alert")

            try MainLoop.wait { host.pending.posted == 0 }
            AlertTests.events = []
            try choose(pasting, in: edit)
            try check(host.pending.posted == 1, "The files were opened on the main thread, or not at all: \(host.pending.posted) posted.")
            try MainLoop.wait { host.pending.posted == 0 }
            // Two files and a refused folder, for the handler that was mounted last.
            try check(AlertTests.events.map { [UInt8($0.node)] + $0.payload.prefix(8) } == [[31, 2, 0, 0, 0, 1, 0, 0, 0]],
                      "The paste arrived as \(AlertTests.events.map { ($0.node, Array($0.payload.prefix(8))) }).")

            host.apply([0] + AlertTests.remove(30) + AlertTests.remove(31))
            try expect(edit, pasting, "Paste", false, "Without a handler")
        }
    }

    /// An app that promises a text and never makes it.
    private final class Silent: NSObject, NSPasteboardItemDataProvider {
        nonisolated func pasteboard(_ board: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {}
    }

    /// The capture has the length of a paste and never its words.
    private static func aPastedTextGoesToTheAppOrTheFocus() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".db").path
        let session = try Observe(options: .init(detail: .full, lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
        defer {
            session.writer.stop()
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        try session.withTestRecording { try pasteTexts() }
        try check(session.writer.stop() == .complete, "The recording failed.")
        let recorded = try Data(contentsOf: URL(fileURLWithPath: path))
        try check(recorded.range(of: Data("hunter".utf8)) == nil, "The capture has what was pasted.")
        let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader), paste = try db.prepare("SELECT COUNT(*) FROM turns WHERE payload_bytes = 10")
        try check(try paste.step() && paste.text(0) == "1", "The capture has no length of the paste.")
    }

    private static func pasteTexts() throws {
        let page = AlertTests.elem("ui-text-area", area, in: 0) + InputOrderTests.listen("input", at: area, kind: 1)
            + AlertTests.elem("ui-paste-text", 30, in: 0) + InputOrderTests.listen("paste", at: 30) + InputOrderTests.listen("paste-failed", at: 30)
        try withMenu(over: page, services: .files) { host, window, edit in
            let board = Clipboard.ownBoard(), pasting = #selector(EditAnswers.paste(_:)), silent = Silent()
            defer { board.releaseGlobally() }
            host.clipboard = Clipboard(board)
            @MainActor func copy(_ item: any NSPasteboardWriting) throws {
                board.clearContents()
                try check(board.writeObjects([item]), "The text was not copied.")
            }
            @MainActor func pasted() -> [String] {
                defer { AlertTests.events = [] }
                return AlertTests.events.filter { $0.node == 30 }.map { String(decoding: $0.payload, as: UTF8.self) }
            }
            board.clearContents()
            window.makeFirstResponder(nil)
            try expect(edit, pasting, "Paste", false, "With an empty clipboard")
            AlertTests.events = []

            try copy("hunter ✓" as NSString)
            try expect(edit, pasting, "Paste", true, "With a text")
            // Another copy right after the paste, before the app has its turn, changes nothing.
            host.turnQueue.beginApply()
            try choose(pasting, in: edit)
            try copy("later" as NSString)
            host.turnQueue.endApply()
            host.post {}
            try MainLoop.wait { host.pending.posted == 0 && !AlertTests.events.isEmpty }
            try check(pasted() == ["hunter ✓"], "The app did not get what was on the clipboard.")

            // A copy of files is replaced by a text after the menu asked who takes the paste.
            host.apply([0] + pasteFiles(31))
            let pasteItem = try item(pasting, in: edit)
            try copy(NSURL(fileURLWithPath: "/etc/hosts"))
            try check(EditAnswers.find(for: pasteItem, in: window, main: window) != nil, "The app doesn't answer a paste of files.")
            try copy("newer" as NSString)
            host.primaryWindow.editAnswers.paste(nil)
            try check(pasted() == ["newer"], "A paste was lost because the clipboard changed.")
            host.apply([0] + AlertTests.remove(31))

            for (count, answer) in [(PasteboardService.maxText + 1, "too-large"), (PasteboardService.maxText, nil)] {
                try copy(String(repeating: "a", count: count) as NSString)
                try choose(pasting, in: edit)
                let got = pasted()
                try check(got.count == 1 && (answer == nil ? got[0].utf8.count == count : got[0] == answer), "A text of \(count) bytes gave \(got.map { $0.prefix(20) }).")
            }
            let promised = NSPasteboardItem()
            promised.setDataProvider(silent, forTypes: [.string])
            try copy(promised)
            try choose(pasting, in: edit)
            let got = pasted()
            try check(got == ["unavailable"], "A text that never comes gave \(got).")

            let view = try require(host.primaryWindow.focusView(host.node(area)) as? NSTextView, "Expected a text view."), item = try item(pasting, in: edit)
            window.makeFirstResponder(view)
            try copy("words" as NSString)
            try check(EditAnswers.find(for: item, in: window, main: window) == nil, "The app took a text from the text with the focus.")
            withExtendedLifetime(silent) {}
        }
    }

    /// A text of AppKit would read the person's clipboard.
    private final class PasteCounter: NSTextView {
        var pastes = 0
        override func paste(_ sender: Any?) { pastes += 1 }
    }

    /// Files on the clipboard, a handler on the page, and the focus in a text elsewhere.
    private static func aTextKeepsPasteOutOfReachOfTheApp() throws {
        let board = Clipboard.ownBoard()
        defer { board.releaseGlobally() }
        board.clearContents()
        try check(board.writeObjects([NSURL(fileURLWithPath: "/etc/hosts")]), "The file was not copied.")
        func text(in parent: UInt32) -> [UInt8] { AlertTests.elem("ui-text-area", area, in: parent) + InputOrderTests.listen("input", at: area, kind: 1) }
        let split = AlertTests.elem("ui-split", 40, in: 0) + AlertTests.elem("ui-vstack", 41, in: 40) + AlertTests.elem("ui-vstack", 42, in: 40)
        let sheet = AlertTests.elem("ui-sheet", 40, in: 0) + AlertTests.elem("ui-vstack", 41, in: 40)
        let popover = AlertTests.elem("ui-popover", 40, in: 0) + AlertTests.attr("presentation", "presented", at: 40) + InputOrderTests.listen("dismiss", at: 40)
            + AlertTests.elem("ui-popover-anchor", 42, in: 40) + AlertTests.elem("ui-text", 43, in: 42) + AlertTests.elem("ui-vstack", 41, in: 40)
            + AlertTests.attr("width", "fixed:300", at: 41) + AlertTests.attr("height", "fixed:200", at: 41)
        // What the page has, where a handler is out of reach, and where one is in reach.
        for (place, page, far, near) in [("the other side of a split", split, UInt32(42), UInt32(41)), ("a sheet", sheet, 0, 41), ("a popover", popover, 0, 41)] {
            try withMenu(over: [], services: .files) { host, window, edit in
                // A popover opens only from a window that is on the screen.
                window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
                window.orderFront(nil)
                defer { window.orderOut(nil) }
                host.clipboard = Clipboard(board)
                host.apply([0] + page + text(in: 41) + pasteFiles(30, in: far))
                let entry = host.primaryWindow.popover(host.node(40))
                if let entry { try MainLoop.wait { entry.nativeWindow != nil } }
                let owner = host.primaryWindow.drivenSheet?.content ?? host.primaryWindow
                let key = entry?.nativeWindow ?? owner.window
                let view = try require(owner.focusView(host.node(area)) as? NSTextView, "Expected a text view in \(place).")
                try check(key.makeFirstResponder(view), "The text in \(place) took no focus.")
                let item = try item(#selector(EditAnswers.paste(_:)), in: edit)
                try check(EditAnswers.find(for: item, in: key, main: window) == nil, "A text in \(place) lost Paste to a handler that isn't there.")
                host.apply([0] + pasteFiles(31, in: near))
                try check(EditAnswers.find(for: item, in: key, main: window) === owner.editAnswers, "A text in \(place) kept the files from the handler beside it.")
                guard owner !== host.primaryWindow else { return }
                try check(!owner.wasEdited, "The sheet counts as edited before the paste.")
                owner.editAnswers.paste(nil)
                try MainLoop.wait { host.pending.posted == 0 }
                try check(owner.wasEdited, "A quit doesn't ask about the files pasted in a sheet.")
            }
        }
    }

    private static func count(_ id: UInt32) -> Int { AlertTests.events.count { $0.node == id } }

    private static func itemsFollowTheFocus() throws {
        let undoing = #selector(EditAnswers.undo(_:)), deleting = #selector(EditAnswers.delete(_:)), cutting = #selector(EditAnswers.cut(_:))
        try withPage { host, window, edit in
            AlertTests.events = []
            window.makeFirstResponder(nil)
            try expect(edit, undoing, "Undo Move", true, "Without a focus")
            try expect(edit, deleting, "Delete Tree", true, "Without a focus")
            try choose(undoing, in: edit)
            try choose(deleting, in: edit)
            try choose(cutting, in: edit)
            try check([undo, delete, cut].map(count) == [1, 1, 1], "The app was not told of Undo, Delete and Cut.")

            let text = try require(host.primaryWindow.focusView(host.node(area)) as? NSTextView, "Expected a text view.")
            window.makeFirstResponder(text)
            try expect(edit, undoing, "Undo Move", true, "In a text without a change")
            try expect(edit, deleting, "Delete", false, "In a text without a selection")
            try expect(edit, cutting, "Cut", false, "In a text without a selection")
            text.insertText("Oak", replacementRange: NSRange(location: 0, length: 0))
            text.breakUndoCoalescing()
            try MainLoop.wait { host.pending.posted == 0 && text.undoManager?.groupingLevel == 0 }
            try expect(edit, undoing, "Undo Typing", true, "In a text with a change")
            try choose(undoing, in: edit)
            try check(text.string.isEmpty && count(undo) == 1, "Undo left \(text.string), and the app heard it \(count(undo)) times.")
            try expect(edit, undoing, "Undo Move", true, "After the text took its change back")

            host.primaryWindow.alertFocusHeld = true
            try expect(edit, undoing, "Undo Move", false, "Under an alert")
            host.primaryWindow.alertFocusHeld = false

            host.apply([0] + AlertTests.attr("enabled", "false", at: undo))
            try expect(edit, undoing, "Undo Move", false, "With nothing to take back")
            host.apply([0] + AlertTests.remove(undo) + AlertTests.remove(delete))
            window.makeFirstResponder(nil)
            try expect(edit, undoing, "Undo", false, "Without an answer")
            try expect(edit, deleting, "Delete", false, "Without an answer")
        }
    }

    private static func newestAnswerCounts() throws {
        let undoing = #selector(EditAnswers.undo(_:))
        try withPage { host, window, edit in
            window.makeFirstResponder(nil)
            host.apply([0] + answer(30, "undo") + AlertTests.attr("enabled", "false", at: 30))
            try expect(edit, undoing, "Undo", false, "With a newer answer")
            host.apply([0] + AlertTests.remove(30))
            try expect(edit, undoing, "Undo Move", true, "With the older answer again")
        }
    }

    /// The menu was open while the app's answer became unavailable.
    private static func chosenBehindAChange() throws {
        let undoing = #selector(EditAnswers.undo(_:))
        try withPage { host, window, edit in
            AlertTests.events = []
            window.makeFirstResponder(nil)
            edit.update()
            let ignored = host.primaryWindow.work.inputIgnored
            host.apply([0] + AlertTests.attr("enabled", "false", at: undo))
            let item = try item(undoing, in: edit)
            _ = NSApp.sendAction(undoing, to: nil, from: item)
            try check(count(undo) == 0 && host.primaryWindow.work.inputIgnored == ignored + 1,
                      "A command that was no longer available ran, or was not counted as ignored.")
        }
    }

    /// A sidebar and a page with a list each. Delete is for the pane with the focus, from
    /// the menu as with the key, and Undo is for the whole window.
    private static func paneKeepsItsDelete() throws {
        let undoing = #selector(EditAnswers.undo(_:)), deleting = #selector(EditAnswers.delete(_:)), copying = #selector(EditAnswers.copy(_:))
        let side: UInt32 = 60, page: UInt32 = 70, sideDelete: UInt32 = 80, pageDelete: UInt32 = 81, windowDelete: UInt32 = 82
        // Where the answers are, and who gets Delete with the focus in the sidebar, in the page and nowhere.
        let cases: [(what: String, sidebar: Bool, page: Bool, window: Bool, heard: [UInt32?])] = [
            ("the page", false, true, false, [nil, pageDelete, pageDelete]),
            ("both panes", true, true, false, [sideDelete, pageDelete, nil]),
            ("the status bar", false, false, true, [windowDelete, windowDelete, windowDelete]),
            ("the page and the status bar", false, true, true, [windowDelete, pageDelete, windowDelete]),
        ]
        for test in cases {
            var batch = AlertTests.elem("ui-window", 50, in: 0) + AlertTests.elem("ui-panes", 51, in: 50)
            for (pane, stack, list) in [(UInt32(52), UInt32(53), side), (54, 55, page)] {
                batch += AlertTests.elem("ui-pane", pane, in: 51)
                if pane == 52 {
                    for (name, value) in [("role", "sidebar"), ("opening", "shown"), ("min-width", "180"), ("max-width", "320")] {
                        batch += AlertTests.attr(name, value, at: pane)
                    }
                }
                batch += AlertTests.elem("ui-vstack", stack, in: pane) + AlertTests.elem("ui-list", list, in: stack)
                batch += AlertTests.attr("height", "fixed:100", at: list) + AlertTests.attr("selection", "one", at: list)
                batch += AlertTests.elem("ui-row", list + 1, in: list) + AlertTests.elem("ui-text", list + 2, in: list + 1)
            }
            if test.sidebar { batch += answer(sideDelete, "delete", in: 53) }
            if test.page { batch += answer(pageDelete, "delete", in: 55) + answer(84, "copy", in: 55) + answer(83, "undo", title: "Undo Edit", in: 55) }
            if test.window {
                batch += AlertTests.elem("ui-status-bar", 56, in: 50) + AlertTests.elem("ui-hstack", 57, in: 56)
                batch += answer(windowDelete, "delete", in: 57)
            }
            try withMenu(over: batch) { host, window, edit in
                let owner = host.primaryWindow
                for (focus, heard) in zip([side, page, nil], test.heard) {
                    let list = try focus.map { try require(owner.focusView(host.node($0)), "List \($0) takes no focus.") }
                    try check(window.makeFirstResponder(list), "The focus did not move.")
                    let place = "With Delete in \(test.what) and the focus in \(focus.map { $0 == side ? "the sidebar" : "the page" } ?? "nothing")"
                    AlertTests.events = []
                    try expect(edit, deleting, "Delete", heard != nil, place)
                    if heard != nil { try choose(deleting, in: edit) }
                    try check(owner.editAnswers.hearDelete(in: window) == (heard != nil), "\(place), the key was \(heard == nil ? "" : "not ")heard.")
                    let events = AlertTests.events.map(\.node)
                    try check(events == (heard.map { [$0, $0] } ?? []), "\(place), \(events) heard it.")
                    if test.page {
                        try expect(edit, undoing, "Undo Edit", true, place)
                        try expect(edit, copying, "Copy", focus != side, place)
                    }
                }
            }
        }
    }

    /// A list above another in a split. A Delete in a side is for the focus there, and
    /// one beside the split serves both sides.
    private static func sideOfASplitKeepsItsDelete() throws {
        let deleting = #selector(EditAnswers.delete(_:))
        let top: UInt32 = 60, bottom: UInt32 = 70, topDelete: UInt32 = 80, bottomDelete: UInt32 = 81, pageDelete: UInt32 = 82
        // Which answers there are, and who gets Delete with the focus above, below and nowhere.
        let cases: [(what: String, answers: [UInt32], heard: [UInt32?])] = [
            ("the upper side", [topDelete], [topDelete, nil, topDelete]),
            ("both sides", [topDelete, bottomDelete], [topDelete, bottomDelete, nil]),
            ("the page", [pageDelete], [pageDelete, pageDelete, pageDelete]),
            ("the upper side and the page", [topDelete, pageDelete], [topDelete, pageDelete, pageDelete]),
        ]
        for test in cases {
            var batch = AlertTests.elem("ui-vstack", 50, in: 0) + AlertTests.elem("ui-split", 51, in: 50)
            for (stack, list) in [(UInt32(53), top), (55, bottom)] {
                batch += AlertTests.elem("ui-vstack", stack, in: 51) + AlertTests.elem("ui-list", list, in: stack)
                batch += AlertTests.attr("height", "fixed:100", at: list) + AlertTests.attr("selection", "one", at: list)
                batch += AlertTests.elem("ui-row", list + 1, in: list) + AlertTests.elem("ui-text", list + 2, in: list + 1)
            }
            for id in test.answers { batch += answer(id, "delete", in: id == topDelete ? 53 : id == bottomDelete ? 55 : 50) }
            try withMenu(over: batch) { host, window, edit in
                let owner = host.primaryWindow
                for (focus, heard) in zip([top, bottom, nil], test.heard) {
                    let list = try focus.map { try require(owner.focusView(host.node($0)), "List \($0) takes no focus.") }
                    try check(window.makeFirstResponder(list), "The focus did not move.")
                    let place = "With Delete in \(test.what) and the focus in \(focus.map { $0 == top ? "the upper side" : "the lower side" } ?? "nothing")"
                    AlertTests.events = []
                    try expect(edit, deleting, "Delete", heard != nil, place)
                    try check(owner.editAnswers.hearDelete(in: window) == (heard != nil), "\(place), the key was \(heard == nil ? "" : "not ")heard.")
                    try check(AlertTests.events.map(\.node) == (heard.map { [$0] } ?? []), "\(place), \(AlertTests.events.map(\.node)) heard it.")
                }
            }
        }
    }

    private static func list(_ id: UInt32, in parent: UInt32) -> [UInt8] {
        AlertTests.elem("ui-list", id, in: parent) + AlertTests.attr("height", "fixed:60", at: id) + AlertTests.attr("selection", "one", at: id)
            + AlertTests.elem("ui-row", id + 1, in: id) + AlertTests.elem("ui-text", id + 2, in: id + 1)
    }

    /// Give the focus to a list in the window, or to nothing, and press Delete.
    private static func expectDelete(_ heard: UInt32?, focus: UInt32?, in window: NSWindow, of host: Host, _ what: String) throws {
        let owner = host.primaryWindow
        let list = try focus.map { try require(owner.focusView(host.node($0)), "List \($0) takes no focus.") }
        try check(window.makeFirstResponder(list), "The focus did not move.")
        AlertTests.events = []
        try check(owner.editAnswers.hearDelete(in: window) == (heard != nil) && AlertTests.events.map(\.node) == (heard.map { [$0] } ?? []),
                  "\(what), \(AlertTests.events.map(\.node)) heard Delete.")
    }

    /// The inner split is itself a side of the outer one.
    private static func aSplitInASplitGoesOutwards() throws {
        let inner: UInt32 = 60, innerOther: UInt32 = 65, outerOther: UInt32 = 70
        var batch = AlertTests.elem("ui-split", 51, in: 0) + AlertTests.elem("ui-split", 52, in: 51)
        for (stack, side) in [(UInt32(53), inner), (54, innerOther)] { batch += AlertTests.elem("ui-vstack", stack, in: 52) + list(side, in: stack) }
        batch += AlertTests.elem("ui-vstack", 55, in: 51) + list(outerOther, in: 55)
        try withMenu(over: batch + answer(80, "delete", in: 53)) { host, window, _ in
            try expectDelete(80, focus: inner, in: window, of: host, "In the side with a Delete")
            try expectDelete(nil, focus: innerOther, in: window, of: host, "In the side beside it")
            try expectDelete(nil, focus: outerOther, in: window, of: host, "In the outer side")
            host.apply([0] + answer(81, "delete"))
            try expectDelete(80, focus: inner, in: window, of: host, "In the side with a Delete, before that of the window")
            try expectDelete(81, focus: innerOther, in: window, of: host, "With one for the window, in the side beside it")
            try expectDelete(81, focus: outerOther, in: window, of: host, "With one for the window, in the outer side")
        }
    }

    /// A popover is a side of a split on the page, and has a split in it. Its anchor is
    /// on the page, and what is in it is only for its own window.
    private static func aPopoverHasSidesOfItsOwn() throws {
        let anchor: UInt32 = 60, top: UInt32 = 70, bottom: UInt32 = 75, topDelete: UInt32 = 80, bottomDelete: UInt32 = 81, pageDelete: UInt32 = 82
        var batch = AlertTests.elem("ui-split", 40, in: 0) + AlertTests.elem("ui-popover", 41, in: 40) + AlertTests.attr("presentation", "presented", at: 41)
        batch += InputOrderTests.listen("dismiss", at: 41) + AlertTests.elem("ui-popover-anchor", 42, in: 41) + AlertTests.elem("ui-vstack", 43, in: 42)
        batch += list(anchor, in: 43) + AlertTests.elem("ui-vstack", 44, in: 40)
        batch += AlertTests.elem("ui-split", 50, in: 41) + AlertTests.attr("width", "fixed:300", at: 50) + AlertTests.attr("height", "fixed:200", at: 50)
        for (stack, side) in [(UInt32(51), top), (52, bottom)] { batch += AlertTests.elem("ui-vstack", stack, in: 50) + list(side, in: stack) }
        try withMenu(over: []) { host, window, _ in
            // A popover opens only from a window that is on the screen.
            window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            host.apply([0] + batch + answer(topDelete, "delete", in: 51))
            let entry = try require(host.primaryWindow.popover(host.node(41)), "Missing popover.")
            try MainLoop.wait { entry.nativeWindow != nil }
            let native = try require(entry.nativeWindow, "The popover did not attach.")
            try expectDelete(topDelete, focus: top, in: native, of: host, "In the side with a Delete")
            try expectDelete(nil, focus: bottom, in: native, of: host, "In the side beside it")
            try expectDelete(topDelete, focus: nil, in: native, of: host, "Without a focus in the popover")
            try expectDelete(nil, focus: nil, in: window, of: host, "Without a focus on the page")
            try expectDelete(nil, focus: anchor, in: window, of: host, "With the focus on the anchor")
            host.apply([0] + answer(bottomDelete, "delete", in: 52) + answer(pageDelete, "delete", in: 44))
            try expectDelete(topDelete, focus: top, in: native, of: host, "In the upper of two sides with a Delete")
            try expectDelete(bottomDelete, focus: bottom, in: native, of: host, "In the lower of two sides with a Delete")
            try expectDelete(nil, focus: nil, in: native, of: host, "Without a focus and with two sides")
            try expectDelete(pageDelete, focus: nil, in: window, of: host, "Without a focus on a page with a Delete")
            try expectDelete(nil, focus: anchor, in: window, of: host, "On the anchor, beside a side with a Delete")
        }
    }

    /// A person picks a colour, and presses Command-Z while the panel still has the keys.
    private static func colourPanelLeavesUndoToThePage() throws {
        try withPage { host, window, edit in
            window.makeFirstResponder(nil)
            let item = try item(#selector(EditAnswers.undo(_:)), in: edit), panel = NSColorPanel.shared
            try check(EditAnswers.find(for: item, in: panel, main: window) === host.primaryWindow.editAnswers, "The panel keeps Undo from the page.")
            try check(EditAnswers.find(for: item, in: panel, main: nil) == nil, "Undo found a page behind no window.")
            let delete = try self.item(#selector(EditAnswers.delete(_:)), in: edit)
            try check(EditAnswers.find(for: delete, in: panel, main: window) == nil, "Delete in the panel acts on the page.")
        }
    }
}
