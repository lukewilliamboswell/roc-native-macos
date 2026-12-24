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
        Case("EditCommandTests.paneKeepsItsDelete") { try paneKeepsItsDelete() },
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

    private static func withMenu(over page: [UInt8], _ body: (Host, NSWindow, NSMenu) throws -> Void) throws {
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
}
