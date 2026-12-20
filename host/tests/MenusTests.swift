import AppKit

@MainActor
enum MenusTests {
    static let cases = [
        Case("Standard menus are installed under regular and accessory activation") {
            for test in childCases {
                let child = try ChildRun.run(["--case", test.name])
                try check(!child.timedOut && child.reason == .exit && child.status == 0,
                          "\(test.name) failed.\n\(child.errorText)")
            }
        },
    ]

    // AppKit registers the Services menu once, so each startup gets its own process.
    static let childCases = [
        Case("MenusTests.regular") { try verifyMenus(policy: .regular, mode: .inPlace) },
        Case("MenusTests.accessory") { try verifyMenus(policy: .accessory, mode: .rebuild) },
        Case("MenusTests.release") { try verifyMenus(policy: .regular, mode: nil) },
    ]

    private static func verifyMenus(policy: NSApplication.ActivationPolicy, mode: AppDelegate.ReloadMode?) throws {
        let app = try require(MenuEditingApplication.shared as? MenuEditingApplication, "missing editing application")
        try check(app.setActivationPolicy(policy), "could not set activation policy")
        let delegate = AppDelegate(spec: nil, reloadMode: mode)
        Menus.buildStandardBar(delegate: delegate)
        let bar = try require(app.mainMenu, "missing installed menu bar")
        let items = bar.items
        try check(items.map(\.title) == [Menus.appName, "File", "Edit", "View", "Window", "Help"], "wrong menu order")
        let services = try require(app.servicesMenu, "no registered Services menu")
        try check(items[0].submenu?.item(withTitle: "Services")?.submenu === services, "wrong Services menu")
        let windows = try require(app.windowsMenu, "no registered Window menu")
        try check(items[4].submenu === windows, "wrong Window menu")
        let help = try require(app.helpMenu, "no registered Help menu")
        try check(items[5].submenu === help, "wrong Help menu")
        let edit = try require(items[2].submenu, "missing Edit menu")
        for (title, key, action) in [("Undo", "z", "undo:"), ("Cut", "x", "cut:"), ("Copy", "c", "copy:"),
                                     ("Paste", "v", "paste:"), ("Select All", "a", "selectAll:")] {
            let item = try require(edit.item(withTitle: title), "missing \(title)")
            try check(item.target == nil && item.action == NSSelectorFromString(action), "wrong responder-chain action for \(title)")
            try check(item.keyEquivalent == key && item.keyEquivalentModifierMask == .command, "wrong shortcut for \(title)")
        }
        let view = try require(items[3].submenu, "missing View menu")
        let reloadTitles = mode.map { [$0.title] } ?? []
        try check(view.items.map(\.title) == reloadTitles + ["Enter Full Screen"], "wrong View menu items")
        if let mode {
            let reload = try require(view.item(withTitle: mode.title), "missing View reload item")
            try check(reload.target === delegate && reload.keyEquivalent == "r" && reload.keyEquivalentModifierMask == .command,
                      "wrong View reload target or shortcut")
            try verifyEditing(in: app, menu: edit)
        }
    }

    private static func verifyEditing(in app: MenuEditingApplication, menu: NSMenu) throws {
        let bounds = NSRect(x: 0, y: 0, width: 300, height: 120)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: true)
        app.editingWindow = window
        defer { app.editingWindow = nil }

        let field = NSTextField(string: "Swift field")
        field.frame = NSRect(x: 0, y: 88, width: 300, height: 24)
        window.contentView?.addSubview(field)
        let provider = MenuFieldEditor()
        window.delegate = provider
        try check(window.makeFirstResponder(field) && window.firstResponder === provider.editor,
                  "the text field did not activate its editor")
        try verifyClipboardActions(in: app, menu: menu, editor: provider.editor)

        let area = MenuClipboardEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        area.isRichText = false
        area.allowsUndo = true
        area.string = "Swift area"
        let scroll = NSScrollView(frame: area.frame)
        scroll.documentView = area
        window.contentView?.addSubview(scroll)
        try check(window.makeFirstResponder(area) && window.firstResponder === area,
                  "the text area did not become the first responder")
        try verifyClipboardActions(in: app, menu: menu, editor: area)
    }

    private static func verifyClipboardActions(in app: NSApplication, menu: NSMenu, editor: MenuClipboardEditor) throws {
        defer { editor.pasteboard.releaseGlobally() }

        func action(_ title: String) throws -> (NSMenuItem, Selector) {
            let item = try require(menu.item(withTitle: title), "missing \(title) menu item")
            return (item, try require(item.action, "missing \(title) action"))
        }

        let original = editor.string
        editor.setSelectedRange(NSRange(location: 0, length: 5))
        let (copy, copyAction) = try action("Copy")
        try check(app.target(forAction: copyAction, to: nil, from: copy) as? NSTextView === editor,
                  "AppKit did not resolve Copy to the current editor")
        try check(app.sendAction(copyAction, to: nil, from: copy), "AppKit did not send Copy")
        try check(editor.pasteboard.string(forType: .string) == "Swift", "Copy did not serialize the selected text")

        editor.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
        let (paste, pasteAction) = try action("Paste")
        try check(app.target(forAction: pasteAction, to: nil, from: paste) as? NSTextView === editor,
                  "AppKit did not resolve Paste to the current editor")
        try check(app.sendAction(pasteAction, to: nil, from: paste), "AppKit did not send Paste")
        try check(editor.string == original + "Swift", "Paste did not insert the copied text")
        editor.breakUndoCoalescing()

        let (undo, undoAction) = try action("Undo")
        try check(app.target(forAction: undoAction, to: nil, from: undo) != nil,
                  "AppKit did not resolve Undo through the responder chain")
        try check(app.sendAction(undoAction, to: nil, from: undo), "AppKit did not send Undo")
        try check(editor.string == original, "Undo did not restore the original text")
    }
}

/// Gives AppKit a key window for responder lookup without ordering it onscreen.
private final class MenuEditingApplication: NSApplication {
    var editingWindow: NSWindow?
    override var keyWindow: NSWindow? { editingWindow }
    override var mainWindow: NSWindow? { editingWindow }
}

@MainActor
private final class MenuFieldEditor: NSObject, NSWindowDelegate {
    let editor = MenuClipboardEditor()

    func windowWillReturnFieldEditor(_ window: NSWindow, to client: Any?) -> Any? {
        editor.isFieldEditor = true
        return editor
    }
}

/// Redirects only the pasteboard, using NSTextView to read and write the selection.
private final class MenuClipboardEditor: NSTextView {
    let pasteboard = NSPasteboard.withUniqueName()

    override func copy(_ sender: Any?) {
        let types = writablePasteboardTypes
        pasteboard.declareTypes(types, owner: nil)
        _ = writeSelection(to: pasteboard, types: types)
    }

    override func paste(_ sender: Any?) {
        _ = readSelection(from: pasteboard)
    }
}
