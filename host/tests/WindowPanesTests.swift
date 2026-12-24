import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

/// A window with a sidebar, whose edge and divider a mouse moves. AppKit
/// decides what a narrow window hides.
@MainActor
enum WindowPanesTests {
    static let cases: [Case] = [
        Case("WindowPanesTests.narrowWindowKeepsWhatASidebarHolds") { try narrowWindowKeepsWhatASidebarHolds() },
        Case("WindowPanesTests.typingGoesOnWhileASidebarMoves") { try typingGoesOnWhileASidebarMoves() },
        Case("WindowPanesTests.dividerIsTheirs") { try dividerIsTheirs() },
        Case("WindowPanesTests.savedWidthsLeaveAUsableWindow") { try savedWidthsLeaveAUsableWindow() },
        Case("WindowPanesTests.quickTogglesLeaveTheOtherSideHidden") { try quickTogglesLeaveTheOtherSideHidden() },
        Case("WindowPanesTests.panesComeAndGoInALiveWindow") { try panesComeAndGoInALiveWindow() },
        Case("WindowPanesTests.wordsNoHostSavedAreLeftOut") { try wordsNoHostSavedAreLeftOut() },
    ]

    private static let sidebar: UInt32 = 2, sideField: UInt32 = 4, sideScroll: UInt32 = 5, contentField: UInt32 = 21

    /// A sidebar with a field over a long scroll area, beside a page with a field.
    private static func withPanes(remember: String, saved: String? = nil, inspector: Bool = false,
                                  _ body: (Host, WindowHost, WindowPanes) throws -> Void) throws {
        let key = try require(LocalStorage.panePrefixes["sidebar"], "The sidebar has no key.") + remember
        if let saved { LocalStorage.current.set(key, saved) } else { LocalStorage.current.remove(key) }
        defer { LocalStorage.current.remove(key) }
        _ = NSApplication.shared
        var batch: [UInt8] = [0]
        func element(_ name: String, _ id: UInt32, in parent: UInt32 = 0, _ attrs: [(String, String)] = []) {
            batch += AlertTests.elem(name, id, in: parent)
            for (name, value) in attrs { batch += AlertTests.attr(name, value, at: id) }
        }
        element("ui-panes", 1, [("remember", remember)])
        element("ui-pane", sidebar, in: 1, [("role", "sidebar"), ("opening", "shown"), ("min-width", "180"), ("max-width", "320")])
        element("ui-vstack", 3, in: sidebar)
        element("ui-text-field", sideField, in: 3, [("value", "Side")])
        element("ui-scroll", sideScroll, in: 3, [("height", "fill")])
        element("ui-vstack", 6, in: sideScroll)
        for row in UInt32(100)..<(inspector ? 101 : 160) { element("ui-button", row, in: 6) }
        element("ui-pane", 20, in: 1)
        if inspector {
            element("ui-pane", 30, in: 1, [("role", "inspector"), ("opening", "collapsed"), ("min-width", "60"), ("max-width", "90")])
            element("ui-button", 31, in: 30)
        }
        element("ui-text-field", contentField, in: 20, [("value", "Page"), ("width", "fill-at-least:420")])
        batch += InputOrderTests.listen("input", at: contentField, kind: 1)
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let owner = host.primaryWindow
            owner.window.styleMask.insert(.resizable)
            owner.window.alphaValue = 0
            defer { owner.window.orderOut(nil) }
            host.apply(batch)
            AlertTests.answer = { $0.node == contentField ? [0] + AlertTests.attr("value", String(decoding: $0.payload, as: UTF8.self), at: contentField) : [] }
            owner.window.orderFrontRegardless()
            try body(host, owner, try require(owner.panes, "The window has no panes."))
        }
    }

    private static func isShown(_ host: Host, _ id: UInt32) -> Bool {
        host.node(id).view.map { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } ?? false
    }

    private static func settle(_ panes: WindowPanes) throws {
        var done = false
        Task { @MainActor in await panes.settled(); done = true }
        try MainLoop.wait { done }
        MainLoop.turn()
    }

    private static func narrowWindowKeepsWhatASidebarHolds() throws {
        try withPanes(remember: "narrow") { host, owner, panes in
            let field = try require(host.node(sideField).view as? NSTextField, "The sidebar has no field.")
            let scroll = try require(host.node(sideScroll).view as? NSScrollView, "The sidebar has no scroll area.")
            try check(isShown(host, sideField) && panes.sideWidth >= 180, "The sidebar takes \(panes.sideWidth) points.")
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
            let place = scroll.contentView.bounds.origin.y
            try check(place > 0 && owner.setFocus(field), "The sidebar neither scrolls nor takes the focus.")
            let choice = panes.choices

            owner.dragCorner(to: NSSize(width: 500, height: 600))
            try MainLoop.wait { !isShown(host, sideField) }
            MainLoop.turn()
            try check(owner.usableContentSize.width == 500, "The window is \(owner.usableContentSize.width) points wide.")
            try check(owner.focusResponder === host.node(contentField).view, "The focus is at \(String(describing: owner.focusResponder)).")
            try check(!owner.keyViewLoop().contains(field), "Tab still goes to the hidden sidebar.")
            try check(panes.choices == choice, "AppKit hid the sidebar, and the person's choice became \(panes.choices).")

            owner.dragCorner(to: NSSize(width: 1000, height: 600))
            try MainLoop.wait { isShown(host, sideField) }
            MainLoop.turn()
            try check(scroll.contentView.bounds.origin.y == place, "The sidebar came back at \(scroll.contentView.bounds.origin.y), and was at \(place).")
            try check(owner.keyViewLoop().contains(field), "Tab does not go to the sidebar again.")
        }
    }

    private static func typingGoesOnWhileASidebarMoves() throws {
        try withPanes(remember: "typing") { host, owner, panes in
            let side = try require(host.node(sideField).view as? NSTextField, "The sidebar has no field.")
            let page = try require(host.node(contentField).view as? NSTextField, "The page has no field.")
            try check(owner.setFocus(side), "The sidebar takes no focus.")
            panes.toggleSidebar(nil)
            MainLoop.turn()
            try check(owner.focusResponder === page, "The focus went to \(String(describing: owner.focusResponder)) when the sidebar went away.")
            try require(page.currentEditor(), "The page's field has no editor.").insertText("ab")
            panes.toggleSidebar(nil)
            page.currentEditor()?.insertText("cd")
            try settle(panes)
            page.currentEditor()?.insertText("ef")
            try check(page.stringValue == "abcdef" && owner.focusResponder === page,
                      "Of what was typed while the sidebar went and came, \(page.stringValue) is there.")
            try check(isShown(host, sideField), "The sidebar did not come back: \(panes.splitViewItems.map(\.isCollapsed)), \(panes.splitView.arrangedSubviews.map { "\($0.frame) \($0.isHidden)" }), \(String(describing: side.window)), \(side.isHidden).")
        }
    }

    private static func quickTogglesLeaveTheOtherSideHidden() throws {
        try withPanes(remember: "quick", inspector: true) { host, owner, panes in
            owner.dragCorner(to: NSSize(width: 560, height: owner.usableContentSize.height))
            try MainLoop.wait { !isShown(host, sideField) }
            panes.toggleInspector(nil)
            panes.toggleInspector(nil)
            try settle(panes)
            try check(panes.splitViewItems.map(\.isCollapsed) == [true, false, true],
                      "Two quick presses for the inspector left \(panes.splitViewItems.map(\.isCollapsed)) hidden.")
            // The menu finds the panes also when nothing has the focus.
            owner.setFocus(nil)
            let item = NSMenuItem(title: "", action: #selector(NSSplitViewController.toggleInspector(_:)), keyEquivalent: "")
            try check(Menus.isAvailable(item, in: owner.window) && item.title == "Show Inspector",
                      "The menu item for the inspector is dimmed, or is called \(item.title).")
        }
    }

    private static func panesComeAndGoInALiveWindow() throws {
        try withPanes(remember: "live") { host, owner, panes in
            panes.toggleSidebar(nil)
            try settle(panes)
            host.apply([0] + AlertTests.remove(1) + AlertTests.elem("ui-text-field", 50, in: 0))
            try check(owner.panes == nil && isShown(host, 50) && owner.window.contentView is ContentView,
                      "The window does not show its page after the panes left.")
            var batch: [UInt8] = [0]
            batch += AlertTests.remove(50)
            batch += AlertTests.elem("ui-panes", 60, in: 0)
            batch += AlertTests.attr("remember", "live", at: 60)
            batch += AlertTests.elem("ui-pane", 61, in: 60)
            batch += AlertTests.attr("role", "sidebar", at: 61)
            batch += AlertTests.elem("ui-text-field", 62, in: 61)
            batch += AlertTests.elem("ui-pane", 63, in: 60)
            batch += AlertTests.elem("ui-text-field", 64, in: 63)
            host.apply(batch)
            let next = try require(owner.panes, "The panes did not come back.")
            try check(isShown(host, 64) && !isShown(host, 62), "The new panes do not have the person's choice.")
            next.toggleSidebar(nil)
            try settle(next)
            try check(isShown(host, 62) && isShown(host, 64), "The new sidebar does not show.")
        }
    }

    private static func dividerIsTheirs() throws {
        try withPanes(remember: "divider") { _, owner, panes in
            let saved = { LocalStorage.current.get((LocalStorage.panePrefixes["sidebar"] ?? "") + "divider") }
            let split = panes.splitView, window = owner.window
            @MainActor func drag(_ change: CGFloat) throws {
                let edge = split.arrangedSubviews[0].frame.maxX
                for (type, x) in [(NSEvent.EventType.leftMouseDragged, edge + change), (.leftMouseUp, edge + change)] {
                    NSApp.postEvent(try mouse(type, x, in: window), atStart: false)
                }
                window.sendEvent(try mouse(.leftMouseDown, edge, in: window))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            let before = panes.sideWidth, edges = before - panes.splitViewItems[0].viewController.view.frame.width
            let chosen = Double(before + 40 - edges)
            try drag(40)
            try check(panes.sideWidth == before + 40 && saved() == "shown \(chosen)",
                      "The divider went from \(before) to \(panes.sideWidth), and \(saved() ?? "nothing") is saved.")
            try drag(-panes.sideWidth + 10)
            try check(panes.sideWidth == 0 && saved() == "collapsed \(chosen)",
                      "A divider at the edge leaves \(panes.sideWidth), and \(saved() ?? "nothing") is saved.")
            panes.toggleSidebar(nil)
            try settle(panes)
            try check(panes.sideWidth == before + 40 && saved() == "shown \(chosen)",
                      "The sidebar came back with \(panes.sideWidth) points, and \(saved() ?? "nothing") is saved.")
        }
    }

    private static func mouse(_ type: NSEvent.EventType, _ x: CGFloat, in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 200), modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                       pressure: type == .leftMouseUp ? 0 : 1), "Could not make a mouse event.")
    }

    /// What another version or a person wrote is no reason to lose the window.
    private static func wordsNoHostSavedAreLeftOut() throws {
        for saved in ["", "2 3", "hidden 200"] { try check(WindowPanes.Choice(saved: saved) == nil, "\(Host.quote(saved)) is a choice.") }
        for saved in ["shown", "shown nan", "shown -40", "shown inf", "shown wide"] {
            try check(WindowPanes.Choice(saved: saved) == WindowPanes.Choice(collapsed: false, width: nil), "\(Host.quote(saved)) gives a width.")
        }
    }

    private static func savedWidthsLeaveAUsableWindow() throws {
        for (saved, shown) in [("shown 250.0", true), ("shown 0.5", true), ("collapsed 250", false)] {
            try withPanes(remember: "saved", saved: saved) { host, owner, panes in
                let content = panes.center.frame.width
                try check(isShown(host, sideField) == shown, "After \(Host.quote(saved)) the sidebar is \(shown ? "hidden" : "shown").")
                try check(!shown || (180...340).contains(panes.sideWidth), "After \(Host.quote(saved)) the sidebar has \(panes.sideWidth) points.")
                try check(content >= 420 && owner.usableContentSize.width <= 1000,
                          "After \(Host.quote(saved)) the page has \(content) of \(owner.usableContentSize.width) points.")
                if !shown {
                    panes.toggleSidebar(nil)
                    try settle(panes)
                    try check(panes.splitViewItems[0].viewController.view.frame.width == 250, "The sidebar was hidden with 250 points, and comes back with \(panes.sideWidth).")
                }
                if saved == "shown 250.0" { try check(panes.splitViewItems[0].viewController.view.frame.width == 250, "The saved width became \(panes.sideWidth).") }
            }
        }
    }
}
