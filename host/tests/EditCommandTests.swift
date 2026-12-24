import AppKit
import EngineStub
@testable import HostCore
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
    ]

    private static let area: UInt32 = 1, undo: UInt32 = 20, delete: UInt32 = 21

    private static func answer(_ id: UInt32, _ command: String, title: String? = nil) -> [UInt8] {
        AlertTests.elem("ui-edit-command", id, in: 0) + AlertTests.attr("command", command, at: id)
            + (title.map { AlertTests.attr("title", $0, at: id) } ?? []) + InputOrderTests.listen("select", at: id)
    }

    private static func withPage(_ body: (Host, NSWindow, NSMenu) throws -> Void) throws {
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
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-text-area", area, in: 0)
            batch += AlertTests.attr("value", "", at: area)
            batch += InputOrderTests.listen("input", at: area, kind: 1)
            batch += answer(undo, "undo", title: "Undo Move")
            batch += answer(delete, "delete", title: "Delete Tree")
            host.apply(batch)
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

    private static func count(_ id: UInt32) -> Int { AlertTests.events.count { $0.node == id } }

    private static func itemsFollowTheFocus() throws {
        let undoing = #selector(EditAnswers.undo(_:)), deleting = #selector(EditAnswers.delete(_:))
        try withPage { host, window, edit in
            AlertTests.events = []
            window.makeFirstResponder(nil)
            try expect(edit, undoing, "Undo Move", true, "Without a focus")
            try expect(edit, deleting, "Delete Tree", true, "Without a focus")
            try choose(undoing, in: edit)
            try choose(deleting, in: edit)
            try check(count(undo) == 1 && count(delete) == 1, "The app was not told of Undo and Delete.")

            let text = try require(host.primaryWindow.focusView(host.node(area)) as? NSTextView, "Expected a text view.")
            window.makeFirstResponder(text)
            try expect(edit, undoing, "Undo Move", true, "In a text without a change")
            try expect(edit, deleting, "Delete", false, "In a text without a selection")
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
}
