import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// The page can remove the label in which a person types. The text stays on
/// the screen until the person has copied or discarded it.
@MainActor
enum LostEditTests {
    private static let page: UInt32 = 6, content: UInt32 = 7, list: UInt32 = 8, row: UInt32 = 9, label: UInt32 = 10

    static let cases: [Case] = [
        Case("LostEditTests.removedRowShowsItsText") {
            try withDraft { host, _, sheets in
                host.apply([0] + AlertTests.remove(row))
                let sheet = try opened(host)
                try check(sheet.root?.attrs["label"] == LostEdit.Words.row.rawValue && sheets.count == 1, "The sheet does not say what happened.")
                let editor = try focused(in: sheet)
                try check(editor.string == "Pack green tea" && editor.selectedRange() == NSRange(location: 5, length: 0),
                          "The text or the insertion point got lost.")
                try check(AlertTests.events.isEmpty, "The app heard of a label that it had removed.")
            }
        },
        Case("LostEditTests.typingGoesOn") {
            try withDraft { host, _, _ in
                host.apply([0] + AlertTests.remove(row))
                let sheet = try opened(host), editor = try focused(in: sheet)
                for (key, code) in [("\r", 36), (" ", 49), ("x", 7)] as [(String, UInt16)] {
                    let event = try keyDown(key, code, in: sheet.window)
                    try check(!sheet.window.performKeyEquivalent(with: event), "A key of the text pressed a button.")
                    editor.keyDown(with: event)
                }
                let copy = try keyDown("c", 8, .command, in: sheet.window)
                try check(!sheet.window.performKeyEquivalent(with: copy), "Copy Text took Command-C from the text.")
                try check(editor.string == "Pack \n xgreen tea" && host.lostEdits.count == 1, "Typing did not go on: \(editor.string.debugDescription).")
                host.apply([0])
                try check(editor.string == "Pack \n xgreen tea", "The next batch took back what was typed.")
            }
        },
        Case("LostEditTests.compositionGoesOn") {
            try withDraft { host, field, _ in
                let editor = try require(field.editor, "The label is not being edited.")
                editor.setMarkedText("にほ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 5, length: 0))
                host.apply([0] + AlertTests.remove(row))
                let next = try focused(in: try opened(host))
                try check(next.string == "Pack にほgreen tea" && next.markedRange() == NSRange(location: 5, length: 2)
                          && next.selectedRange() == NSRange(location: 6, length: 0), "The composition ended.")
                next.insertText("日本", replacementRange: next.markedRange())
                try check(next.string == "Pack 日本green tea", "The input method could not finish.")
            }
        },
        Case("LostEditTests.tokenOfARowThatWaitsIsKept") {
            try AlertTests.withHost { host in
                host.primaryWindow.sheetPresenter = QueuedSheets()
                host.apply([0] + AlertTests.elem("ui-list", list, in: 0) + templateRow("ui-row", "ui-token-field", "tokens", "a", "change"))
                let window = host.primaryWindow.window
                window.orderFrontRegardless()
                defer { window.orderOut(nil) }
                host.realize(host.node(row))
                let node = try require(host.node(row).children.first, "Missing field.")
                try check(node.id == nil && host.primaryWindow.focus(node), "The field has an id, or took no focus.")
                let editor = try require(window.firstResponder as? NSTextView, "The field has no editor.")
                editor.insertText("c", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
                let view = try require(node.view, "The field has no view.")
                let gesture = try require(host.keepPlace(of: view) {}, "The gesture did not wait.")
                host.post {}
                try check(window.makeFirstResponder(nil), "The field kept the focus.")
                host.apply([0] + AlertTests.remove(row))
                host.release(gesture)
                try settle(host)
                let ignored = host.primaryWindow.work.inputIgnored
                try check(AlertTests.events.isEmpty && host.lostEdits.map(\.draft.text) == ["c"] && ignored == 0,
                          "The app saw \(AlertTests.events), \(host.lostEdits.map(\.draft.text)) is kept, and \(ignored) events count as ignored.")
            }
        },
        Case("LostEditTests.finishedEditThatWaitsIsKept") {
            try withDraft { host, _, _ in
                try check(host.primaryWindow.window.makeFirstResponder(nil), "The label kept its editor.")
                host.apply([0] + AlertTests.remove(row))
                try settle(host)
                try check(AlertTests.events.isEmpty, "The app heard of a label that it had removed.")
                try check(try focused(in: try opened(host)).string == "Pack green tea", "An edit that waited got lost.")
            }
        },
        Case("LostEditTests.editInATileOutOfSightIsKept") {
            // The edit has ended, or the tile leaves the screen while it is open.
            for ended in [true, false] {
                try withDraft(in: "ui-tiles") { host, _, _ in
                    if ended { try check(host.primaryWindow.window.makeFirstResponder(nil), "The label kept its editor.") }
                    let tile = host.node(row)
                    host.releaseTileViews(tile)
                    try check(tile.children.first?.view == nil, "The tile kept its label.")
                    host.apply([0] + AlertTests.remove(row))
                    try settle(host)
                    try check(AlertTests.events.isEmpty, "The app heard of a label that it had removed.")
                    try check(try focused(in: try opened(host)).string == "Pack green tea", "The text of a tile out of sight got lost.")
                }
            }
        },
        Case("LostEditTests.composedTextOfARemovedFieldIsKept") {
            for kind in ["ui-text-field", "ui-search-field", "ui-combo-box", "ui-text-area", "ui-secure-field"] {
                try AlertTests.withHost { host in
                    let sheets = QueuedSheets()
                    host.primaryWindow.sheetPresenter = sheets
                    host.apply([0] + AlertTests.elem(kind, label, in: 0) + AlertTests.attr("value", "Pack tea", at: label) + InputOrderTests.listen("input", at: label))
                    host.primaryWindow.window.orderFrontRegardless()
                    defer { host.primaryWindow.window.orderOut(nil) }
                    try check(host.primaryWindow.focus(host.node(label)), "\(kind) took no focus.")
                    let editor = try require(host.primaryWindow.window.firstResponder as? NSTextView, "\(kind) has no editor.")
                    editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 5, length: 0))
                    let composes = kind != "ui-secure-field"
                    try check(editor.hasMarkedText() == composes, "\(kind) composes: \(!composes).")
                    host.apply([0] + AlertTests.remove(label))
                    try settle(host)
                    guard composes else { return try check(host.lostEdits.isEmpty, "The sheet shows a password.") }
                    let next = try focused(in: try opened(host))
                    try check(next.string == "Pack にほtea" && next.markedRange() == NSRange(location: 5, length: 2) && AlertTests.events.isEmpty,
                              "\(kind): the composition ended with \(next.string.debugDescription).")
                }
            }
        },
        Case("LostEditTests.appGoesOnBehindTheSheet") {
            try withDraft { host, _, _ in
                host.apply([0] + AlertTests.remove(row))
                host.apply([0] + AlertTests.elem("ui-text", 50, in: content) + AlertTests.text("Later", 51, in: 50))
                // The page can also replace all that the window shows.
                host.apply([0] + AlertTests.remove(content) + AlertTests.elem("ui-vstack", 52, in: page) + AlertTests.elem("ui-text", 53, in: 52)
                           + AlertTests.text("Next", 54, in: 53))
                try check(try focused(in: try opened(host)).string == "Pack green tea", "A later turn took the text away.")
                let window = try require(host.primaryWindow.window.contentView, "Missing page.")
                try check(host.node(53).view?.isDescendant(of: window) == true, "The window does not show its new page.")
                try press(.discard, in: host)
                host.apply([0])
                try check(host.primaryWindow.sheets.ordered.isEmpty, "The sheet stayed.")
            }
        },
        Case("LostEditTests.pageThatClosesItsWindowKeepsTheText") {
            // The label leaves before its window does, or with it.
            for before in [true, false] {
                try withDraft { host, _, _ in
                    host.terminateApplication = {}
                    if before { host.apply([0] + AlertTests.remove(row)) }
                    host.apply([0] + AlertTests.remove(page))
                    try settle(host)
                    try check(!host.lifecycle.exiting && host.lostEdits.count == 1, "Before \(before): the app ended with the text.")
                    let owner = try require(host.documentWindows.first, "No window holds the text.")
                    let sheet = try require(owner.sheets.ordered.first?.content, "Nobody sees the text.")
                    try check(sheet.standsAlone, "The text waits in a window that nobody sees.")
                    try check(host.shouldTerminate(keyWindow: nil) == .terminateCancel, "A quit went past the text.")
                    try press(.discard, in: host)
                    try settle(host)
                    try check(host.lifecycle.exiting, "Before \(before): the app did not end after the answer.")
                }
            }
        },
        Case("LostEditTests.itsKeysGoBeforeTheMenus") {
            var menu = AlertTests.elem("ui-menu-bar", 30, in: content) + AlertTests.elem("ui-menu", 31, in: 30) + AlertTests.attr("title", "Edit Tests", at: 31)
            for (item, keymap) in [(UInt32(32), "pa----P1:d"), (33, "pa--S-P1:c")] {
                menu += AlertTests.elem("ui-menu-item", item, in: 31) + AlertTests.attr("title", "Item \(item)", at: item)
                menu += AlertTests.attr("keymap-down", keymap, at: item) + InputOrderTests.listen("select", at: item)
            }
            for (key, code, flags, item) in [("d", UInt16(2), UInt8(8), UInt32(32)), ("c", 8, 12, 33)] {
                try withDraft(extra: menu) { host, _, _ in
                    let board = Clipboard.ownBoard()
                    host.clipboard = Clipboard(board)
                    defer { board.releaseGlobally() }
                    let native = try require(host.menuMirror.item(host.node(item))?.menu, "Missing native menu.")
                    @MainActor func press(in owner: WindowHost) throws -> Host.KeyDelivery {
                        let modifiers: NSEvent.ModifierFlags = flags == 12 ? [.command, .shift] : .command
                        let event = try keyDown(flags == 12 ? key.uppercased() : key, code, modifiers, in: owner.window)
                        return host.routeKey(event, name: key, code: "Key\(key.uppercased())", flags: flags, in: owner, from: owner.window,
                                             modal: owner.sheetOwner != nil, menu: native.supermenu ?? native, using: AppKitMenuCommands())
                    }
                    try check(try press(in: host.primaryWindow) == .menu && AlertTests.events.map(\.node) == [row, item],
                              "The menu item does not hear its key without the sheet: \(AlertTests.events.map(\.node)).")
                    AlertTests.events.removeAll()
                    try reopen(host)
                    host.apply([0] + AlertTests.remove(row))
                    try check(try press(in: try opened(host)) == .prevented, "The sheet did not take its key.")
                    try check(host.lostEdits.isEmpty && AlertTests.events.isEmpty, "The key went to the menu and not to the sheet.")
                    try check(board.string(forType: .string) == (item == 33 ? "Pack green tea" : nil), "The key did the wrong thing.")
                }
            }
        },
        Case("LostEditTests.nothingLostShowsNoSheet") {
            try withDraft { host, field, _ in
                let editor = try require(field.editor, "The label is not being edited.")
                field.replaceDraft(with: "Pack tea", range: NSRange(location: 0, length: editor.string.utf16.count))
                host.apply([0] + AlertTests.remove(row))
                try check(host.lostEdits.isEmpty, "An unchanged text opened a sheet.")
            }
            try withDraft { host, field, _ in
                guard case .delivered = host.press("Escape") else { throw ItfProblem("Could not press Escape.") }
                host.apply([0] + AlertTests.remove(row))
                try check(!field.editing && host.lostEdits.isEmpty, "A cancelled edit opened a sheet.")
            }
            try withDraft(labelID: true) { host, _, _ in
                host.apply([0] + AlertTests.attr("editing", "locked", at: label))
                try settle(host)
                host.apply([0] + AlertTests.remove(row))
                try check(AlertTests.events.count == 1 && host.lostEdits.isEmpty, "An edit that the app ended opened a sheet.")
            }
        },
        Case("LostEditTests.waitsForAnOpenSheet") {
            try withDraft { host, _, sheets in
                let open = AlertTests.elem("ui-sheet", 40, in: content) + AlertTests.elem("ui-vstack", 41, in: 40)
                host.apply([0] + open + AlertTests.remove(row))
                let owner = host.primaryWindow
                try check(sheets.count == 2 && owner.sheets.ordered.first?.node.id == 40, "The sheet of the page did not come first.")
                host.apply([0] + AlertTests.remove(40))
                try check(sheets.count == 1 && owner.sheets.ordered.count == 1, "The text did not wait for its turn.")
                try check(try focused(in: try opened(host)).string == "Pack green tea", "The text got lost while it waited.")
            }
        },
        Case("LostEditTests.keepsTheWindowAndTheApp") {
            try withDraft { host, _, _ in
                host.apply([0] + AlertTests.remove(row))
                let window = host.primaryWindow.window
                try check(window.isDocumentEdited && !host.shouldClose(window), "The window closed over the text.")
                try check(host.shouldTerminate(keyWindow: window) == .terminateCancel, "The app quit over the text.")
                // The page has decided to quit, and the person has not.
                host.lifecycleCommands.append(.continueQuit)
                host.settleWindowLifecycle()
                try check(!host.lifecycle.exiting && !host.lifecycle.leaving, "The page quit over the text.")
                try press(.discard, in: host)
                try check(!window.isDocumentEdited && host.shouldClose(window), "The window stayed after the text was discarded.")
                try check(host.shouldTerminate(keyWindow: window) == .terminateNow, "The app stayed after the text was discarded.")
            }
        },
        Case("LostEditTests.copyTakesTheWholeText") {
            try withDraft { host, _, sheets in
                let board = Clipboard.ownBoard()
                host.clipboard = Clipboard(board)
                defer { board.releaseGlobally() }
                host.apply([0] + AlertTests.remove(row))
                try focused(in: try opened(host)).insertText("more ", replacementRange: NSRange(location: 5, length: 0))
                try press(.copy, in: host)
                try check(board.string(forType: .string) == "Pack more green tea", "The clipboard lacks the text.")
                try check(sheets.count == 0 && host.primaryWindow.sheets.ordered.isEmpty && host.lostEdits.isEmpty, "The sheet stayed.")
            }
        },
    ]

    /// Type in the label of a row, in an app with one window. The row comes from
    /// a template, so the label has no engine id, unless `labelID` is asked for.
    private static func withDraft(in container: String = "ui-list", labelID: Bool = false, extra: [UInt8] = [],
                                  _ run: (Host, EditableLabel, QueuedSheets) throws -> Void) throws {
        try AlertTests.withHost { host in
            let sheets = QueuedSheets()
            host.primaryWindow.sheetPresenter = sheets
            let tiles = container == "ui-tiles", item = tiles ? "ui-tile" : "ui-row"
            var batch: [UInt8] = [0] + AlertTests.elem("ui-window", page, in: 0) + AlertTests.elem("ui-vstack", content, in: page)
            batch += AlertTests.elem(container, list, in: content)
            if tiles { batch += AlertTests.attr("tile-size", "120 24", at: list) }
            if labelID {
                batch += AlertTests.elem(item, row, in: list) + AlertTests.elem("ui-editable-text", label, in: row)
                batch += AlertTests.attr("value", "Pack tea", at: label) + InputOrderTests.listen("commit", at: label)
            } else {
                batch += templateRow(item)
            }
            host.apply(batch + extra)
            let owner = host.primaryWindow
            owner.window.orderFrontRegardless()
            defer { owner.window.orderOut(nil) }
            host.realize(host.node(row))
            try check((host.node(row).children.first?.id == nil) == !labelID, "The label has the wrong kind of id.")
            try run(host, try reopen(host), sheets)
        }
    }

    /// Edit the label and forget what the app has seen.
    @discardableResult
    private static func reopen(_ host: Host) throws -> EditableLabel {
        let node = try require(host.node(row).children.first, "Missing label.")
        try check(host.primaryWindow.focus(node), "The label did not open.")
        let field = try require(node.view as? EditableLabel, "Missing label.")
        let editor = try require(field.editor, "The label has no editor.")
        field.replaceDraft(with: "Pack green tea", range: NSRange(location: 0, length: editor.string.utf16.count))
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        try settle(host)
        AlertTests.events.removeAll()
        return field
    }

    private static func templateRow(_ item: String, _ control: String = "ui-editable-text", _ attr: String = "value",
                                    _ value: String = "Pack tea", _ event: String = "commit") -> [UInt8] {
        func name(_ word: String) -> [UInt8] {
            var bytes: [UInt8] = [0]
            Wire.putStr(&bytes, "")
            Wire.putStr(&bytes, word)
            return bytes
        }
        var template: [UInt8] = [1]
        template += name(item)
        template += [0, 0, 1, 1] as [UInt8]
        template += name(control)
        template += [0, 1] as [UInt8]
        template += name(attr)
        Wire.putStr(&template, value)
        // No children, and one hole: the listener of the control.
        template += [0, 1, 3, 1, 0, 0, 0] as [UInt8]
        Wire.putStr(&template, event)
        template.append(0)
        Wire.putU32(&template, 0)
        var batch: [UInt8] = [7]
        Wire.putU32(&batch, 1)
        Wire.putU32(&batch, UInt32(template.count))
        batch += template
        batch.append(1)
        for field in [row, list, 0, 1] { Wire.putU32(&batch, field) }
        return batch
    }

    private static func opened(_ host: Host) throws -> WindowHost {
        let edit = try require(host.lostEdits.first, "The text of the removed label is gone.")
        return try require(edit.sheet?.sheetWindow, "The text has no sheet.")
    }

    private static func focused(in sheet: WindowHost) throws -> NSTextView {
        try require(sheet.window.firstResponder as? NSTextView, "The text does not have the keys.")
    }

    private static func press(_ words: LostEdit.Words, in host: Host) throws {
        var found: NSButton?
        try opened(host).root?.walk { if $0.name == "ui-button", $0.textContent == words.rawValue { found = $0.view as? NSButton } }
        let button = try require(found, "Missing button.")
        try check(button.sendAction(button.action, to: button.target), "The button sent no action.")
    }

    private static func keyDown(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code), "No key event.")
    }

    private static func settle(_ host: Host) throws { try MainLoop.wait { host.pending.posted == 0 } }
}
