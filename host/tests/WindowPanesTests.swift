import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import RocABI
@testable import RocHost

/// A window with a sidebar, whose edge and divider a mouse moves.
@MainActor
enum WindowPanesTests {
    static let cases: [Case] = [
        Case("WindowPanesTests.inspectorIgnoresTheInsetOfAppKit") { try inspectorIgnoresTheInsetOfAppKit() },
        Case("WindowPanesTests.handWaitsForAppKit") { try handWaitsForAppKit() },
        Case("WindowPanesTests.narrowWindowKeepsWhatASidebarHolds") { try narrowWindowKeepsWhatASidebarHolds() },
        Case("WindowPanesTests.typingGoesOnWhileASidebarMoves") { try typingGoesOnWhileASidebarMoves() },
        Case("WindowPanesTests.dividerIsTheirs") { try dividerIsTheirs() },
        Case("WindowPanesTests.turnLeavesAHeldDividerNarrower") { try turnLeavesAHeldDivider(closes: false) },
        Case("WindowPanesTests.turnLeavesAHeldSidebarShut") { try turnLeavesAHeldDivider(closes: true) },
        Case("WindowPanesTests.savedWidthIsKept") { try savedWidth("shown 250.0", shows: true) },
        Case("WindowPanesTests.badSavedWidthLeavesAUsableWindow") { try savedWidth("shown 0.5", shows: true) },
        Case("WindowPanesTests.hiddenSidebarComesBackWithItsWidth") { try savedWidth("collapsed 250", shows: false) },
        Case("WindowPanesTests.menuChoiceFollowsKeysThatWait") { try hidingFollowsKeysThatWait(.menu) },
        Case("WindowPanesTests.shortcutFollowsKeysThatWait") { try hidingFollowsKeysThatWait(.shortcut) },
        Case("WindowPanesTests.toolbarButtonFollowsKeysThatWait") { try hidingFollowsKeysThatWait(.toolbar) },
        Case("WindowPanesTests.menuItemIsDimmedUnderAnAlert") { try menuItemIsDimmedUnderAnAlert() },
        Case("WindowPanesTests.toolbarButtonIsDimmedWithoutItsPane") { try toolbarButtonIsDimmedWithoutItsPane() },
        Case("WindowPanesTests.toolbarButtonsShowOnlyTheirIcons") { try toolbarButtonsShowOnlyTheirIcons() },
        Case("WindowPanesTests.panesStartBelowTheToolbar") { try panesStartBelowTheToolbar() },
        Case("WindowPanesTests.narrowWindowWinsOverQuickToggles") { try narrowWindowWinsOverQuickToggles() },
        Case("WindowPanesTests.captureSaysWhyASideWent") { try captureSaysWhyASideWent() },
        Case("WindowPanesTests.dragPastTheScreenFails") { try dragPastTheScreenFails() },
        Case("WindowPanesTests.dragThatTheHostRefusesFails") { try dragThatTheHostRefusesFails(natively: false) },
        Case("WindowPanesTests.dragPastTheNativeLimitFails") { try dragThatTheHostRefusesFails(natively: true) },
        Case("WindowPanesTests.lostDragHasAnOutcomeOfItsOwn") { try lostDragHasAnOutcomeOfItsOwn() },
        Case("WindowPanesTests.oneDragHidesTheSidebarOnce") { try oneDragHidesTheSidebarOnce(standard: false) },
        Case("WindowPanesTests.oneDragHidesAStandardSidebarOnce") { try oneDragHidesTheSidebarOnce(standard: true) },
        Case("WindowPanesTests.sideShownByHandKeepsItsRoom") { try sideShownByHandKeepsItsRoom() },
        Case("WindowPanesTests.newPanesLeaveANarrowWindowNarrow") { try newPanesKeepTheWidth(under: 100, shows: false) },
        Case("WindowPanesTests.newSidebarHidesOnePointUnderItsRoom") { try newPanesKeepTheWidth(under: 1, shows: false) },
        Case("WindowPanesTests.newSidebarShowsWhereItJustFits") { try newPanesKeepTheWidth(under: 0, shows: true) },
        Case("WindowPanesTests.movedWindowZoomsAgain") { try movedWindowZoomsAgain() },
        Case("WindowPanesTests.zoomAndBackHidesTheSidebarAgain") { try zoomAndBackHidesTheSidebarAgain() },
        Case("WindowPanesTests.resizingKeepsTheChosenWidth") { try resizingKeepsTheChosenWidth() },
        Case("WindowPanesTests.widthIsKeptFromRightToLeft") { try widthIsKeptFromRightToLeft() },
        Case("WindowPanesTests.windowsShareNoName", fatalMessage: "Ui.panes: another open window has remember \"twice\" too. Give each window its own name") {
            try withPanes(remember: "twice") { _, owner, panes in _ = WindowPanes(owner: owner, node: panes.node, choices: [:]) }
        },
        Case("WindowPanesTests.quickTogglesLeaveTheOtherSideHidden") { try quickTogglesLeaveTheOtherSideHidden() },
        Case("WindowPanesTests.panesComeAndGoInALiveWindow") { try panesComeAndGoInALiveWindow() },
        Case("WindowPanesTests.newRowsOfASidePaneGetTheirPlaces") { try newRowsOfASidePaneGetTheirPlaces() },
        Case("WindowPanesTests.newControlsAreLaidOutOnce") { try newControlsAreLaidOutOnce() },
        Case("WindowPanesTests.toolbarOutlivesItsPanes") { try toolbarOutlivesItsPanes() },
        Case("WindowPanesTests.listOfGroupsShowsThePaneBehindIt") { try listOfGroupsShowsThePaneBehindIt() },
        Case("WindowPanesTests.colourReachesTheTopOfAPane") { try colourReachesTheTopOfAPane() },
        Case("WindowPanesTests.unknownBackgroundFails", fatalMessage: "ui-pane: unknown background \"beige\"") {
            try withPanes(remember: "beige") { host, _, _ in host.apply([0] + AlertTests.attr("background", "beige", at: sidebar)) }
        },
        Case("WindowPanesTests.wordsNoHostSavedAreLeftOut") { try wordsNoHostSavedAreLeftOut() },
    ]

    private static let sidebar: UInt32 = 2, sideField: UInt32 = 4, sideScroll: UInt32 = 5, contentField: UInt32 = 21, lateList: UInt32 = 7

    /// A sidebar with a field over a scroll area, beside a page with a field.
    /// AppKit moves a pane for `moving` seconds, and by itself for a quarter of a second.
    private static func withPanes(remember: String, saved: String? = nil, inspector: Bool = false, toolbar: String? = nil, size: String? = nil, standard: Bool = false, rows: UInt32 = 1, moving: Double = 0.001,
                                  _ body: (Host, WindowHost, WindowPanes) throws -> Void) throws {
        let sidebarKey = try require(LocalStorage.panePrefixes["sidebar"], "The sidebar has no key.") + remember
        func forget() { for prefix in LocalStorage.panePrefixes.values { LocalStorage.current.remove(prefix + remember) } }
        forget()
        if let saved { LocalStorage.current.set(sidebarKey, saved) }
        defer { forget() }
        _ = NSApplication.shared
        var batch: [UInt8] = [0]
        func element(_ name: String, _ id: UInt32, in parent: UInt32 = 0, _ attrs: [(String, String)] = []) {
            batch += AlertTests.elem(name, id, in: parent)
            for (name, value) in attrs { batch += AlertTests.attr(name, value, at: id) }
        }
        if let size { element("ui-window", 90, [("startup-size", size)]) }
        element("ui-panes", 1, in: size == nil ? 0 : 90, [("remember", remember)])
        element("ui-pane", sidebar, in: 1, [("role", "sidebar"), ("opening", "shown")] + (standard ? [] : [("min-width", "180"), ("max-width", "320")]))
        element("ui-vstack", 3, in: sidebar)
        element("ui-text-field", sideField, in: 3, [("value", "Side")])
        element("ui-scroll", sideScroll, in: 3, [("height", "fill")])
        element("ui-vstack", 6, in: sideScroll)
        for row in 100..<(100 + rows) { element("ui-button", row, in: 6) }
        element("ui-pane", 20, in: 1)
        if inspector {
            element("ui-pane", 30, in: 1, [("role", "inspector"), ("opening", size == nil ? "collapsed" : "shown"), ("min-width", "60"), ("max-width", "90")])
            element("ui-button", 31, in: 30)
        }
        element("ui-text-field", contentField, in: 20, [("value", "Page"), ("width", "fill-at-least:420")])
        if let toolbar {
            element("ui-toolbar", 80, in: size == nil ? 0 : 90, [("display", toolbar)])
            for (id, name) in [(81, "ui-toolbar-toggle-sidebar"), (82, "ui-toolbar-inspector-separator"), (83, "ui-toolbar-toggle-inspector")] as [(UInt32, String)] {
                element(name, id, in: 80)
            }
        }
        for field in [sideField, contentField] { batch += InputOrderTests.listen("input", at: field, kind: 1) }
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let owner = host.primaryWindow
            owner.window.styleMask.insert(.resizable)
            owner.window.alphaValue = 0
            // AppKit asks the app's delegate how large the person may make the window.
            let delegate = AppDelegate(spec: nil, reloadMode: nil)
            delegate.host = host
            owner.window.delegate = delegate
            defer {
                owner.window.orderOut(nil)
                owner.window.delegate = nil
                delegate.host = nil
            }
            host.apply(batch)
            AlertTests.answer = { event in
                [sideField, contentField].contains(event.node) ? [0] + AlertTests.attr("value", String(decoding: event.payload, as: UTF8.self), at: event.node) : []
            }
            owner.window.orderFrontRegardless()
            let panes = try require(owner.panes, "The window has no panes.")
            move(panes, for: moving)
            try body(host, owner, panes)
        }
    }

    private static func move(_ panes: WindowPanes, for seconds: Double) {
        let move = CABasicAnimation()
        move.duration = seconds
        for item in panes.splitViewItems { item.animations = ["collapsed": move] }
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
        try withPanes(remember: "narrow", rows: 60) { host, owner, panes in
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
        try withPanes(remember: "typing", moving: 0.03) { host, owner, panes in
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
            try check(isShown(host, sideField), "The sidebar did not come back.")
        }
    }

    private static func quickTogglesLeaveTheOtherSideHidden() throws {
        try withPanes(remember: "quick", inspector: true, moving: 0.1) { host, owner, panes in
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
            move(next, for: 0.001)
            try check(isShown(host, 64) && !isShown(host, 62), "The new panes do not have the person's choice.")
            next.toggleSidebar(nil)
            try settle(next)
            try check(isShown(host, 62) && isShown(host, 64), "The new sidebar does not show.")
        }
    }

    /// The toolbar's separators follow the panes that the window has now, when the page
    /// replaces its panes under the toolbar, takes them away and brings them back, and
    /// reloads.
    private static func toolbarOutlivesItsPanes() throws {
        try withPanes(remember: "toolbar", inspector: true) { host, owner, first in
            let window = owner.window, app = try require(window.delegate as? AppDelegate, "The window has no delegate.")
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            @MainActor func panes(_ id: UInt32) -> [UInt8] {
                var batch = AlertTests.elem("ui-panes", id, in: 0)
                for (pane, role) in [(id + 1, "sidebar"), (id + 3, ""), (id + 5, "inspector")] {
                    batch += AlertTests.elem("ui-pane", pane, in: id)
                    if !role.isEmpty { batch += AlertTests.attr("role", role, at: pane) }
                    batch += AlertTests.elem("ui-text-field", pane + 1, in: pane)
                }
                return batch
            }
            @MainActor func toolbar() -> [UInt8] {
                let names = ["toggle-sidebar", "sidebar-separator", "flexible-space", "inspector-separator", "toggle-inspector"]
                return AlertTests.elem("ui-toolbar", 80, in: 0)
                    + zip(UInt32(81)..., names).flatMap { AlertTests.elem("ui-toolbar-" + $1, $0, in: 80) }
            }
            /// AppKit lays out the toolbar and draws the window in here, and then the person uses them.
            @MainActor func use(_ when: String) throws {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                MainLoop.turn()
                let followed = (window.toolbar?.items ?? []).compactMap { ($0 as? NSTrackingSeparatorToolbarItem)?.splitView }
                if let now = owner.panes {
                    try check(followed.count == 2 && followed.allSatisfy { $0 === now.splitView }, "\(when), \(followed.count) separators do not follow the panes of the window.")
                    move(now, for: 0.001)
                    now.toggleSidebar(nil)
                    now.toggleInspector(nil)
                    try settle(now)
                }
                owner.dragCorner(to: NSSize(width: owner.usableContentSize.width - 40, height: owner.usableContentSize.height))
                window.displayIfNeeded()
                MainLoop.turn()
            }
            host.apply([0] + toolbar())
            try use("With the first panes")
            host.apply([0] + AlertTests.remove(1) + panes(100))
            try check(owner.panes !== first, "The window kept its first panes.")
            try use("With other panes")
            host.apply([0] + AlertTests.remove(100) + AlertTests.elem("ui-text-field", 110, in: 0))
            try use("Without panes")
            host.apply([0] + AlertTests.remove(110) + panes(120))
            try use("With panes again")
            let fresh = try require(app.reload(), "The app did not reload.")
            defer { fresh.stop() }
            MainLoop.turn()
            fresh.apply([0] + toolbar() + panes(100))
            try use("After a reload")
            // The delegate would end the app with its last window.
            window.delegate = nil
            window.close()
            MainLoop.turn()
        }
    }

    private static func newRowsOfASidePaneGetTheirPlaces() throws {
        try withPanes(remember: "rows") { host, _, _ in
            host.apply([0] + [UInt32](101...103).flatMap { AlertTests.elem("ui-button", $0, in: 6) + AlertTests.attr("title", "Row \($0)", at: $0) })
            let frames = try [UInt32](100...103).map { id in
                let row = try require(host.node(id).view, "Missing row.")
                return row.alignmentRect(forFrame: row.frame)
            }
            try check(zip(frames, frames.dropFirst()).allSatisfy { $1.minY >= $0.maxY && $1.width > 0 && $1.height > 0 }, "The rows are at \(frames).")
        }
    }

    /// AppKit lays out all that is in the panes when they get their widths. A control
    /// that has no place by then is laid out again when it gets one.
    private static func newControlsAreLaidOutOnce() throws {
        try withPanes(remember: "once") { host, _, _ in
            // AppKit has a new page placed before it goes on inside, but not one that only
            // holds something new.
            host.apply([0] + AlertTests.remove(contentField) + AlertTests.elem("ui-vstack", 40, in: 20))
            let groups: [(id: UInt32, parent: UInt32)] = [(41, 40), (42, 40), (43, 6), (44, 6)]
            var batch: [UInt8] = [0]
            for group in groups {
                batch += AlertTests.elem("ui-radio-group", group.id, in: group.parent)
                batch += AlertTests.attr("choices", ChoiceControlsTests.indexed("One", "Two"), at: group.id)
            }
            RadioGroup.switchWhoCountsLayouts()
            defer { RadioGroup.switchWhoCountsLayouts() }
            host.apply(batch)
            let counts = try groups.map { group in
                RadioGroup.layouts[ObjectIdentifier(try require(host.node(group.id).view, "Missing group."))] ?? 0
            }
            try check(counts == [1, 1, 1, 1], "AppKit laid out the new controls of the page and the sidebar \(counts) times.")
        }
    }

    /// The app's colour is behind the title bar and the toolbar too, follows light and dark, and
    /// leaves the pane where it was.
    private static func colourReachesTheTopOfAPane() throws {
        try withPanes(remember: "colour", inspector: true, toolbar: "icon-only", size: "900,400") { host, owner, panes in
            let frame = try require(owner.window.contentView?.superview, "Missing the window's frame.")
            @MainActor func colors(at x: CGFloat) throws -> [NSColor] {
                frame.layoutSubtreeIfNeeded()
                let bitmap = try require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds), "No picture.")
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsHigh) / frame.bounds.height
                return try [3, frame.bounds.height - 60].map { y in
                    try require(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB), "No colour.")
                }
            }
            // Beside the rounded corners and the dividers.
            let places: [(UInt32, CGFloat)] = [(sidebar, 40), (30, frame.bounds.width - 40)]
            let widths = [panes.sideWidth, owner.page.frame.width]
            for (pane, x) in places {
                host.apply([0] + AlertTests.attr("background", "solid:adaptive:ffcc66:402000", at: pane))
                for (name, red) in [(NSAppearance.Name.aqua, 1.0), (.darkAqua, 0.25), (.aqua, 1.0)] {
                    owner.window.appearance = NSAppearance(named: name)
                    let seen = try colors(at: x)
                    try check(seen.allSatisfy { abs($0.redComponent - red) < 0.2 && $0.redComponent - $0.blueComponent > 0.15 },
                              "Pane \(pane) in \(name.rawValue) has \(seen) at its top and its bottom.")
                }
                host.apply([0] + AlertTests.attr("background", "standard", at: pane))
                let plain = try colors(at: x)
                try check(plain.allSatisfy { abs($0.redComponent - $0.blueComponent) < 0.05 }, "Pane \(pane) kept its colour: \(plain).")
            }
            try check(widths == [panes.sideWidth, owner.page.frame.width], "A colour moved the panes.")
        }
    }

    /// The strip under the title bar and the list are one surface.
    private static func listOfGroupsShowsThePaneBehindIt() throws {
        for (kind, row) in [("ui-list", "ui-row"), ("ui-outline", "ui-outline-row")] {
            for (style, background, clear) in [("source-list", nil, true), ("automatic", nil, true), ("source-list tinted", nil, true), ("automatic tinted", nil, true), ("source-list", "teal", false), ("inset", nil, false)] as [(String, String?, Bool)] {
                try withPanes(remember: "groups") { host, owner, _ in
                    var batch: [UInt8] = [0] + AlertTests.elem(kind, 8, in: 3) + AlertTests.attr("style", String(style.prefix { $0 != " " }), at: 8)
                    if style.hasSuffix("tinted") { batch += AlertTests.attr("tint", "purple", at: 8) }
                    batch += AlertTests.attr("width", "fill", at: 8) + AlertTests.attr("height", "fixed:120", at: 8)
                    batch += AlertTests.elem(row, 9, in: 8)
                    if kind == "ui-outline" { batch += AlertTests.attr("depth", "0", at: 9) + AlertTests.attr("disclosure", "leaf", at: 9) }
                    batch += AlertTests.elem(row, 10, in: 8)
                    if kind == "ui-outline" { batch += AlertTests.attr("depth", "0", at: 10) + AlertTests.attr("disclosure", "leaf", at: 10) }
                    for (symbol, id, row) in [("music.note", 11, 9), ("music.note", 12, 9), ("person.2", 13, 10)] as [(String, UInt32, UInt32)] {
                        batch += AlertTests.elem("ui-image", id, in: row) + AlertTests.attr("symbol", symbol, at: id)
                    }
                    if let background { batch += AlertTests.attr("background", background, at: 8) }
                    host.apply(batch)
                    host.sync()
                    owner.window.contentView?.layoutSubtreeIfNeeded()
                    let list = try require(host.node(8).view as? NSScrollView, "Missing \(kind).")
                    let picture = try require(list.bitmapImageRepForCachingDisplay(in: list.bounds), "No picture.")
                    list.cacheDisplay(in: list.bounds, to: picture)
                    let points = [(0, picture.pixelsHigh / 2), (picture.pixelsWide / 2, picture.pixelsHigh - 8)]
                    let paint = points.map { picture.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? -1 }
                    let state = "paints \(paint) at its edge and below its rows, draws \(list.drawsBackground), border \(list.borderType.rawValue), \(list.bounds)"
                    try check(paint.allSatisfy { $0 == (clear ? 0 : 1) }, "A \(style) \(kind) in a sidebar \(state).")
                    let symbols = try [UInt32](11...13).map { try require(host.node($0).view, "Missing symbol.") }
                    let widths = symbols.map { $0.alignmentRect(forFrame: $0.frame).width }
                    try check(widths[1] > 0 && widths[1] < widths[2] && widths[0] == widths[style == "inset" ? 1 : 2], "Symbols in a \(style) \(kind) take \(widths).")
                }
            }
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

    /// Runs once while AppKit follows the mouse, when the divider has moved, and then lets go.
    @MainActor
    private final class Hold {
        private let hasMoved: () -> Bool
        private let turn: () throws -> Void
        private let up: NSEvent
        private var looks = 0
        private(set) var turned = false
        private(set) var problem: (any Error)?

        init(up: NSEvent, hasMoved: @escaping () -> Bool, turn: @escaping () throws -> Void) {
            (self.up, self.hasMoved, self.turn) = (up, hasMoved, turn)
        }

        private func look() {
            looks += 1
            guard !turned, hasMoved() || looks == 400 else { return }
            turned = true
            do {
                try check(hasMoved(), "The divider did not follow the mouse.")
                try turn()
            } catch { problem = error }
            NSApp.postEvent(up, atStart: false)
        }

        func follow(_ down: NSEvent, in window: NSWindow) throws {
            let timer = Timer(timeInterval: 0.005, repeats: true) { _ in MainActor.assumeIsolated { self.look() } }
            RunLoop.main.add(timer, forMode: .common)
            window.sendEvent(down)
            timer.invalidate()
            if let problem { throw problem }
        }
    }

    /// The app adds a button, and the window is laid out, while the person holds the divider.
    private static func turnLeavesAHeldDivider(closes: Bool) throws {
        try withPanes(remember: "held \(closes)", saved: "shown 250") { host, owner, panes in
            let window = owner.window, pane = panes.splitViewItems[0]
            @MainActor func now() -> String { pane.isCollapsed ? "shut" : "\(pane.viewController.view.frame.width)" }
            let edge = panes.splitView.arrangedSubviews[0].frame.maxX, place = closes ? 10 : edge - 40
            let chosen = closes ? "shut" : "210.0"
            try check(now() == "250.0", "The sidebar starts as \(now()).")
            let hold = Hold(up: try mouse(.leftMouseUp, place, in: window), hasMoved: { now() == chosen }) {
                host.apply([0] + AlertTests.elem("ui-button", 900, in: 6))
                owner.relayout = true
                owner.measureIfNeeded()
                try check(now() == chosen, "A turn made the sidebar \(now()) while the person held it at \(chosen).")
            }
            NSApp.postEvent(try mouse(.leftMouseDragged, place, in: window), atStart: false)
            try hold.follow(try mouse(.leftMouseDown, edge, in: window), in: window)
            owner.relayout = true
            owner.measureIfNeeded()
            let saved = LocalStorage.current.get((LocalStorage.panePrefixes["sidebar"] ?? "") + "held \(closes)")
            try check(now() == chosen && saved == (closes ? "collapsed 250.0" : "shown 210.0"),
                      "The person left the sidebar at \(chosen). It is \(now()), and \(saved ?? "nothing") is saved.")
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

    private static func savedWidth(_ saved: String, shows: Bool) throws {
        try withPanes(remember: saved, saved: saved) { host, owner, panes in
            let content = panes.center.frame.width
            try check(isShown(host, sideField) == shows, "The sidebar is \(shows ? "hidden" : "shown").")
            try check(!shows || (180...340).contains(panes.sideWidth), "The sidebar has \(panes.sideWidth) points.")
            try check(content >= 420 && owner.usableContentSize.width <= 1000,
                      "The page has \(content) of \(owner.usableContentSize.width) points.")
            if !shows {
                panes.toggleSidebar(nil)
                try settle(panes)
            }
            let width = panes.splitViewItems[0].viewController.view.frame.width
            try check(!saved.contains("250") || width == 250, "The width of 250 points became \(width).")
        }
    }

    // MARK: The person hides a pane

    /// The app with its menu bar, whose keyboard is at the window with the panes.
    private static func withMenuBar(remember: String, inspector: Bool = false, _ body: (Host, WindowHost, WindowPanes, KeyWindowApplication) throws -> Void) throws {
        let app = try require(KeyWindowApplication.shared as? KeyWindowApplication, "Expected the application of the tests.")
        let delegate = AppDelegate(spec: nil, reloadMode: nil)
        let menus = (app.mainMenu, app.servicesMenu, app.windowsMenu)
        app.delegate = delegate
        defer {
            app.delegate = nil
            (app.mainMenu, app.servicesMenu, app.windowsMenu) = menus
        }
        Menus.buildStandardBar(delegate: delegate)
        try withPanes(remember: remember, inspector: inspector) { host, owner, panes in
            delegate.host = host
            app.testKeyWindow = owner.window
            defer { (delegate.host, app.testKeyWindow) = (nil, nil) }
            try body(host, owner, panes, app)
        }
    }

    private static func lateRow(_ id: UInt32) -> [UInt8] {
        AlertTests.elem("ui-row", id, in: lateList) + AlertTests.attr("kind", "item", at: id) + AlertTests.attr("selected", "false", at: id)
    }

    private enum Way { case menu, shortcut, toolbar }

    private static func key(_ letter: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code), "Could not make a key.")
    }

    /// The person clicks a row that is not there yet, types, and hides the sidebar.
    private static func hidingFollowsKeysThatWait(_ way: Way) throws {
        try withMenuBar(remember: "waits \(way)") { host, owner, panes, app in
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-list", lateList, in: 3)
            for (name, value) in [("height", "fixed:110"), ("window-start", "0"), ("view-rows", "3"), ("view-order", "1")] {
                batch += AlertTests.attr(name, value, at: lateList)
            }
            batch += lateRow(71)
            batch += lateRow(72)
            batch += AlertTests.elem("ui-toolbar", 80, in: 3)
            batch += AlertTests.elem("ui-toolbar-toggle-sidebar", 81, in: 80)
            host.apply(batch)
            let window = owner.window
            let side = try require(host.node(sideField).view as? NSTextField, "The sidebar has no field.")
            let list = try require(host.node(lateList).view as? ListBox, "The sidebar has no list.")
            let item = try require(Menus.standard?.sidebar, "The View menu has no item for the sidebar.")
            try MainLoop.wait { host.pending.posted == 0 }
            try check(owner.setFocus(side), "The sidebar takes no focus.")
            host.requests.begin(901, kind: 0, handler: nil, allowsUpdates: false)
            let loads = Set(host.requests.open(since: 0))
            host.loads[lateList] = loads
            list.select(row: 2, gesture: .plain)
            for (letter, code) in [("a", UInt16(0)), ("b", 11)] {
                try check(host.receive(try key(letter, code, in: window)) == nil, "The key \(letter) does not wait for the row.")
            }
            switch way {
            case .menu:
                let menu = try require(item.menu, "The item is in no menu.")
                menu.performActionForItem(at: menu.index(of: item))
            case .shortcut:
                try check(!item.isHidden && item.keyEquivalent == "s", "The menu has no shortcut for the sidebar.")
                try check(host.receive(try key("s", 1, [.command, .control], in: window)) == nil, "The shortcut does not wait.")
            case .toolbar:
                // AppKit sends the button's action during the press.
                let button = try require(owner.toolbar.item(host.node(81)), "The toolbar has no button for the sidebar.")
                button.validate()
                try check(button.isEnabled, "The button for the sidebar is dimmed.")
                let press = try require(host.beginPress(try mouse(.leftMouseDown, 20, in: window)), "The press has no place.")
                try check(app.sendAction(try require(button.action, "The button does nothing."), to: button.target ?? window, from: button), "Nothing took the press.")
                host.endPress(press)
            }
            try check(!panes.splitViewItems[0].isCollapsed && side.stringValue == "Side", "Hiding the sidebar overtook the keys before it.")

            host.apply([0] + lateRow(73))
            for request in loads { host.requests.finish(request) }
            try MainLoop.wait { panes.splitViewItems[0].isCollapsed }
            try settle(panes)
            let page = host.node(contentField).view as? NSTextField
            try check(side.stringValue == "ab" && page?.stringValue == "Page",
                      "The sidebar's field has \(side.stringValue), and the page's has \(page?.stringValue ?? "gone").")
            try check(!isShown(host, sideField), "The sidebar did not hide.")
        }
    }

    /// The panel of an alert is a window of AppKit's, so the search for who acts
    /// goes on in the window below it.
    private static func menuItemIsDimmedUnderAnAlert() throws {
        try withMenuBar(remember: "alert") { host, owner, _, _ in
            let sheets = QueuedSheets()
            owner.sheetPresenter = sheets
            let item = try require(Menus.standard?.sidebar, "The View menu has no item for the sidebar.")
            let side = try require(host.node(sideField).view, "The sidebar has no field.")
            try check(owner.setFocus(side) && Menus.isAvailable(item, in: owner.window), "The item is dimmed before the alert opens.")
            host.apply([0] + AlertTests.alert("Sure?", id: 40, in: 3))
            let panel = try require(sheets.attached(to: owner.window), "No alert opened.")
            try check(owner.window.focusResponder === side, "The alert took the focus from the sidebar's field.")
            try check(!Menus.isAvailable(item, in: panel, main: owner.window), "The item acts on the window under an alert.")
            host.apply([0] + AlertTests.remove(40))
            try check(sheets.count == 0 && Menus.isAvailable(item, in: owner.window), "The item stays dimmed after the alert.")
        }
    }

    private static func toolbarButtonIsDimmedWithoutItsPane() throws {
        try withPanes(remember: "button") { host, owner, _ in
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-toolbar", 80, in: 3)
            batch += AlertTests.elem("ui-toolbar-toggle-sidebar", 81, in: 80)
            batch += AlertTests.elem("ui-toolbar-toggle-inspector", 82, in: 80)
            host.apply(batch)
            let buttons = [UInt32(81), 82].compactMap { owner.toolbar.item(host.node($0)) }
            for button in buttons { button.validate() }
            try check(buttons.map(\.isEnabled) == [true, false], "The buttons for the sidebar and a missing inspector are \(buttons.map(\.isEnabled)).")
        }
    }

    /// AppKit asks the window about the buttons while the focus is in no pane. A title
    /// from its answer is drawn over the icon and makes the button wider.
    private static func toolbarButtonsShowOnlyTheirIcons() throws {
        try withMenuBar(remember: "icons", inspector: true) { host, owner, panes, _ in
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-toolbar", 80, in: 3) + AlertTests.attr("display", "icon-and-label", at: 80)
            batch += AlertTests.elem("ui-toolbar-toggle-sidebar", 81, in: 80)
            batch += AlertTests.elem("ui-toolbar-toggle-inspector", 82, in: 80)
            host.apply(batch)
            let items = try [UInt32(81), 82].map { try require(owner.toolbar.item(host.node($0)), "The toolbar lacks a button.") }
            let buttons = try items.map { try require($0.view as? NSButton, "AppKit's item has no button.") }
            try check(owner.window.makeFirstResponder(nil), "The focus stays in a pane.")
            let titles = buttons.map(\.title), widths = buttons.map(\.fittingSize.width)
            for when in ["at first", "after both changed"] {
                for item in items { item.validate() }
                try check(items.allSatisfy(\.isEnabled), "A button is dimmed \(when).")
                try check(buttons.map(\.title) == titles && buttons.map(\.fittingSize.width) == widths,
                          "The buttons are titled \(buttons.map(\.title)) and \(buttons.map(\.fittingSize.width)) wide \(when), not \(widths).")
                panes.toggleSidebar(nil)
                panes.toggleInspector(nil)
                try settle(panes)
            }
            let menu = try require(Menus.standard?.sidebar, "The View menu has no item for the sidebar.")
            try check(Menus.isAvailable(menu, in: owner.window) && menu.title == "Hide Sidebar", "The menu item says \(menu.title).")
        }
    }

    /// AppKit lays the panes out before a toolbar comes, and lets an inspector reach up
    /// beside the title then. In a window that opens with its size, that stayed.
    private static func panesStartBelowTheToolbar() throws {
        for toolbar in [nil, "icon-and-label", "icon-only"] {
            try withPanes(remember: "below", inspector: true, toolbar: toolbar, size: "900,600") { host, owner, panes in
                let window = owner.window
                @MainActor func look(_ when: String) throws {
                    try settle(panes)
                    window.layoutIfNeeded()
                    let edge = window.contentLayoutRect.maxY
                    let pages: [(String, PageView, Int)] = [("sidebar", panes.pages[0], 0), ("content", owner.page, 1), ("inspector", panes.pages[1], 2)]
                    for (name, page, place) in pages where !panes.splitViewItems[place].isCollapsed {
                        let above = page.document.convert(page.document.bounds, to: nil).maxY - edge
                        try check(abs(above) < 0.5, "\(when), with toolbar \(toolbar ?? "none"), the \(name) starts \(above) points above the bottom of the toolbar.")
                    }
                }
                try look("When it opens")
                panes.toggleInspector(nil)
                try look("With the inspector hidden")
                panes.toggleInspector(nil)
                try look("With the inspector back")
                guard let toolbar else { return }
                host.apply([0] + AlertTests.attr("display", toolbar == "icon-only" ? "icon-and-label" : "icon-only", at: 80))
                try look("With the other display")
                window.toggleToolbarShown(nil)
                try look("With the toolbar hidden")
                panes.toggleInspector(nil)
                panes.toggleInspector(nil)
                window.toggleToolbarShown(nil)
                try look("With the toolbar back")
            }
        }
    }

    /// AppKit gives the inspector an inset that is short of the toolbar at times, and corrects it
    /// later without another layout of the pane.
    private static func inspectorIgnoresTheInsetOfAppKit() throws {
        try withPanes(remember: "corrected", inspector: true, toolbar: "icon-and-label", size: "900,600") { _, owner, panes in
            let window = owner.window, page = panes.pages[1]
            let area = try require(page.superview as? PaneView, "The inspector has no pane.")
            window.layoutIfNeeded()
            area.onLayout = nil
            for inset in [-28.0, 0, 28] {
                area.additionalSafeAreaInsets.top = inset
                window.layoutIfNeeded()
                let above = page.document.convert(page.document.bounds, to: nil).maxY - window.contentLayoutRect.maxY
                try check(abs(above) < 0.5, "With \(inset) points more from AppKit, the inspector starts \(above) points above the bottom of the toolbar.")
            }
        }
    }

    // MARK: What wins

    /// The window gets narrow while the sidebar goes and comes back.
    private static func narrowWindowWinsOverQuickToggles() throws {
        try withPanes(remember: "wins", moving: 0.15) { host, owner, panes in
            panes.toggleSidebar(nil)
            panes.toggleSidebar(nil)
            owner.dragCorner(to: NSSize(width: 500, height: owner.usableContentSize.height))
            try settle(panes)
            // Nothing moves the sidebar after this, so what it does here is where it ends.
            try check(panes.splitViewItems[0].isCollapsed && owner.usableContentSize.width == 500,
                      "The sidebar came back in a window of \(owner.usableContentSize.width) points.")
            try MainLoop.wait { !isShown(host, sideField) }
        }
    }

    /// Each time that the sidebar goes or comes.
    @MainActor
    private final class Changes {
        private(set) var hidden: [Bool] = []
        private let item: NSSplitViewItem
        private var watch: NSKeyValueObservation?

        init(of panes: WindowPanes) {
            item = panes.splitViewItems[0]
            watch = item.observe(\.isCollapsed) { [weak self] _, _ in MainActor.assumeIsolated { self?.look() } }
        }

        private func look() { hidden.append(item.isCollapsed) }

        func end() { watch?.invalidate() }
    }

    /// On a slow Mac a pane has moved before the next event of the mouse comes. Here
    /// it moves for so short a time that this is always so.
    private static func oneDragHidesTheSidebarOnce(standard: Bool) throws {
        try withPanes(remember: "once \(standard)", standard: standard, moving: 0.001) { _, owner, panes in
            let item = panes.splitViewItems[0], least: CGFloat = standard ? 140 : 180
            try check(item.minimumThickness == least, "The sidebar's least width is \(item.minimumThickness), not \(least).")
            let changes = Changes(of: panes)
            defer { changes.end() }
            @MainActor func drag(_ width: CGFloat) { owner.dragCorner(to: NSSize(width: width, height: owner.usableContentSize.height)) }
            drag(500)
            try check(changes.hidden == [true] && owner.usableContentSize.width == 500,
                      "A drag to 500 points hid the sidebar as \(changes.hidden), and left \(owner.usableContentSize.width) points.")
            drag(1000)
            try check(changes.hidden == [true, false], "A drag to 1000 points showed the sidebar as \(changes.hidden).")
            panes.toggleSidebar(nil)
            try settle(panes)
            drag(500)
            drag(1000)
            try check(changes.hidden == [true, false, true], "The sidebar that the person hid came and went as \(changes.hidden).")
        }
    }

    /// What AppKit puts beside a shown sidebar's own width, and between two panes:
    /// the edge of a sidebar that floats, or a divider.
    private static func margins(_ panes: WindowPanes) -> (sidebar: CGFloat, between: CGFloat) {
        let frames = panes.splitView.arrangedSubviews.map(\.frame), between = max(0, frames[1].minX - frames[0].maxX)
        return (frames[0].width - panes.splitViewItems[0].viewController.view.frame.width + between, between)
    }

    /// The content needs 420 points, the sidebar 180 and the inspector 60.
    private static func sideShownByHandKeepsItsRoom() throws {
        try withPanes(remember: "hand", inspector: true) { _, owner, panes in
            @MainActor func expect(_ sides: String, at width: CGFloat, _ what: String) throws {
                let items = panes.splitViewItems
                let now = [(items[0], "sidebar"), (items[2], "inspector")].filter { !$0.0.isCollapsed }.map(\.1).joined(separator: " ")
                try check(now == sides && owner.usableContentSize.width == width,
                          "After \(what) the window has \(owner.usableContentSize.width) points and shows \(now), not \(width) and \(sides).")
            }
            @MainActor func drag(_ width: CGFloat, taller: CGFloat = 0, _ sides: String) throws {
                owner.dragCorner(to: NSSize(width: width, height: owner.usableContentSize.height + taller))
                try expect(sides, at: width, "a drag to \(width)")
            }
            let beside = margins(panes), sidebar = 180 + beside.sidebar, inspector = 60 + beside.between
            panes.toggleInspector(nil)
            try settle(panes)
            try expect("sidebar inspector", at: 900, "showing the inspector")
            try drag(450, "")
            panes.toggleSidebar(nil)
            try settle(panes)
            // AppKit widens the window by what the sidebar takes.
            try expect("sidebar", at: 450 + sidebar, "showing the sidebar")
            try drag(450 + sidebar, taller: 20, "sidebar")
            try drag(449 + sidebar, "sidebar")
            try drag(420 + sidebar + inspector, "sidebar inspector")
            try drag(419 + sidebar + inspector, "sidebar")
            try drag(419 + sidebar, "inspector")
            try drag(419 + inspector, "")
            try drag(420 + inspector, "inspector")
        }
    }

    /// What the capture has after this.
    private static func captured(_ body: () throws -> Void) throws -> [String] {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".db").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let recording = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
        let before = Observe.current
        Observe.install(recording)
        defer { Observe.install(before) }
        try body()
        recording.writer.stop()
        let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
        let rows = try db.prepare("SELECT message FROM logs ORDER BY id")
        var notes: [String] = []
        while try rows.step() { notes.append(try rows.text(0) ?? "") }
        return notes
    }

    private static func captureSaysWhyASideWent() throws {
        let notes = try captured { try withPanes(remember: "notes") { _, owner, panes in
            let height = owner.usableContentSize.height
            try check(owner.dragCorner(to: NSSize(width: 500, height: height)) == nil, "The drag to 500 points did not get there.")
            owner.dragCorner(to: NSSize(width: 900, height: height))
            panes.toggleSidebar(NSMenuItem())
            try settle(panes)
            // Something in the window that needs more room than the page says.
            let content = try require(owner.window.contentView, "The window is empty.")
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 650).isActive = true
            let stopped = owner.dragCorner(to: NSSize(width: 500, height: height), patience: 0)
            try check(stopped?.reason == "the window stopped at a width of 650 points, not 500" && stopped?.isLost == false, "The drag said \(stopped?.reason ?? "nothing").")
        } }
        let drags = ["500", "900", "650"].map { "AppKit asked for \($0) by" }
        let expected = ["the sidebar went at", drags[0], "the sidebar came at", drags[1], "the sidebar went at 900 points: a menu command.", drags[2],
                        "asked for a width of 650 points last"]
        try check(notes.count == expected.count && zip(notes, expected).allSatisfy { $0.contains($1) }, "The capture has \(notes).")
    }

    /// AppKit asks a window at the edge of the screen for no size when it is to grow.
    /// That is no lost drag, so the hand does not drag again.
    private static func dragPastTheScreenFails() throws {
        let notes = try captured { try withPanes(remember: "edge") { _, owner, _ in
            let window = owner.window, area = try require(window.screen, "The window is on no screen.").visibleFrame
            window.setFrameOrigin(NSPoint(x: area.maxX - window.frame.width, y: area.minY))
            let size = owner.usableContentSize, width = Int(size.width)
            let stopped = owner.dragCorner(to: NSSize(width: size.width + 100, height: size.height), patience: 0)
            try check(stopped?.reason == "the window stopped at a width of \(width) points, not \(width + 100)" && stopped?.isLost == false, "The drag said \(stopped?.reason ?? "nothing").")
        } }
        let drags = notes.filter { $0.contains("the window kept its size") }
        try check(drags.count == 1 && drags[0].hasPrefix("Drag without effect"), "The capture has \(notes).")
    }

    /// Lets the host answer, and gives the window its old size in the first drag.
    @MainActor
    private final class Refusal: NSObject, NSWindowDelegate {
        let app: AppDelegate
        var drags = 0

        init(_ app: AppDelegate) { self.app = app }

        func windowWillStartLiveResize(_ note: Notification) {
            drags += 1
            app.windowWillStartLiveResize(note)
        }

        func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
            let allowed = app.windowWillResize(sender, to: size)
            return drags == 1 ? sender.frame.size : allowed
        }

        func windowDidResize(_ note: Notification) { app.windowDidResize(note) }
        func windowDidEndLiveResize(_ note: Notification) { app.windowDidEndLiveResize(note) }
    }

    /// A limit that is wrong for one drag only is a fault of the host, so the hand does not
    /// drag again.
    private static func dragThatTheHostRefusesFails(natively: Bool) throws {
        let notes = try captured { try withPanes(remember: "refused") { _, owner, _ in
            let window = owner.window, app = try require(window.delegate as? AppDelegate, "The window has no delegate.")
            let refusal = Refusal(app), size = owner.usableContentSize, width = Int(size.width)
            if natively { window.contentMaxSize.width = size.width } else { window.delegate = refusal }
            let stopped = owner.dragCorner(to: NSSize(width: size.width + 60, height: size.height), patience: 0)
            try check(stopped?.reason == "the window stopped at a width of \(width) points, not \(width + 60)" && stopped?.isLost == false, "The drag said \(stopped?.reason ?? "nothing").")
            try check(natively || refusal.drags == 1, "The hand dragged \(refusal.drags) times.")
        } }
        let drags = notes.filter { $0.contains("the window kept its size") }
        try check(drags.count == 1 && drags[0].hasPrefix("Drag without effect") && drags[0].contains(natively ? "asked for no size" : "asked for a width of"),
                  "The capture has \(notes).")
    }

    /// Answers AppKit itself for a while from the middle of a drag, as if AppKit asked for nothing.
    @MainActor
    private final class Pause: NSObject, NSWindowDelegate {
        let app: AppDelegate, middle: CGFloat
        var end: Double?

        init(_ app: AppDelegate, at middle: CGFloat) { (self.app, self.middle) = (app, middle) }

        func windowWillStartLiveResize(_ note: Notification) { app.windowWillStartLiveResize(note) }

        func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
            let now = HostClock.seconds(HostClock.now())
            if size.width < middle, end == nil { end = now + 0.8 }
            return end.map { now < $0 } == true ? sender.frame.size : app.windowWillResize(sender, to: size)
        }

        func windowDidResize(_ note: Notification) { app.windowDidResize(note) }
        func windowDidEndLiveResize(_ note: Notification) { app.windowDidEndLiveResize(note) }
    }

    /// AppKit can hold back its question longer than a window takes to come to rest.
    private static func handWaitsForAppKit() throws {
        try withPanes(remember: "pause") { _, owner, _ in
            let window = owner.window, app = try require(window.delegate as? AppDelegate, "The window has no delegate.")
            let size = owner.usableContentSize, pause = Pause(app, at: size.width - 50)
            window.delegate = pause
            defer { window.delegate = app }
            let stopped = owner.dragCorner(to: NSSize(width: size.width - 100, height: size.height))
            try check(pause.end != nil && stopped == nil && owner.usableContentSize.width == size.width - 100,
                      "The hand let go before AppKit had asked: \(stopped?.reason ?? "nothing").")
        }
    }

    /// Answers AppKit itself in every drag, so that for the host AppKit asked for no size.
    @MainActor
    private final class Unheard: NSObject, NSWindowDelegate {
        var drags = 0

        func windowWillStartLiveResize(_ note: Notification) { drags += 1 }
        func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize { sender.frame.size }
    }

    /// The hand drags once more, and then the step says that the drag was lost, not only that it failed.
    private static func lostDragHasAnOutcomeOfItsOwn() throws {
        let notes = try captured { try withPanes(remember: "lost") { host, owner, _ in
            let unheard = Unheard(), app = owner.window.delegate, size = owner.usableContentSize
            owner.window.delegate = unheard
            defer { owner.window.delegate = app }
            let fields = [size.width + 60, size.height].map { "\(Int($0))" }
            let result = host.perform(SpecSteps.Line(k: 1, verb: "window-size", fields: fields))
            guard case .lostDrag(let reason) = result else { return try check(false, "The step ended with \(result).") }
            try check(reason.contains("never asked for that size") && unheard.drags == 2, "The hand dragged \(unheard.drags) times: \(reason)")
        } }
        let drags = notes.filter { $0.hasPrefix("Lost drag") }
        try check(drags.count == 2, "The capture has \(notes).")
    }

    /// In a window this many points narrower than the sidebar needs.
    private static func newPanesKeepTheWidth(under: CGFloat, shows: Bool) throws {
        let name = "replaced \(Int(under))"
        try withPanes(remember: name) { host, owner, panes in
            let width = 420 + 180 + margins(panes).sidebar - under
            owner.dragCorner(to: NSSize(width: width, height: owner.usableContentSize.height))
            try check(panes.splitViewItems[0].isCollapsed != shows, "The sidebar is wrong at \(width) points.")
            var batch: [UInt8] = [0]
            batch += AlertTests.remove(1)
            batch += AlertTests.elem("ui-panes", 60, in: 0)
            batch += AlertTests.attr("remember", name, at: 60)
            batch += AlertTests.elem("ui-pane", 61, in: 60)
            for (name, value) in [("role", "sidebar"), ("min-width", "180"), ("max-width", "320")] { batch += AlertTests.attr(name, value, at: 61) }
            batch += AlertTests.elem("ui-text-field", 62, in: 61)
            batch += AlertTests.elem("ui-pane", 63, in: 60)
            batch += AlertTests.elem("ui-text-field", 64, in: 63)
            batch += AlertTests.attr("width", "fill-at-least:420", at: 64)
            host.apply(batch)
            let next = try require(owner.panes, "The new panes did not come.")
            try check(next !== panes && next.splitViewItems[0].isCollapsed != shows && owner.usableContentSize.width == width,
                      "The new sidebar is \(next.splitViewItems[0].isCollapsed ? "hidden" : "shown") at \(owner.usableContentSize.width) points, after \(width).")
            try check(next.choices["sidebar"]?.collapsed == false, "The person's choice became \(next.choices).")
            owner.dragCorner(to: NSSize(width: 1000, height: owner.usableContentSize.height))
            try check(!next.splitViewItems[0].isCollapsed, "The new sidebar stays away at 1000 points.")
        }
    }

    private static func zoomAndBackHidesTheSidebarAgain() throws {
        try withPanes(remember: "zoom") { _, owner, panes in
            owner.dragCorner(to: NSSize(width: 500, height: owner.usableContentSize.height))
            let changes = Changes(of: panes)
            defer { changes.end() }
            // The menu's item does this.
            owner.window.performZoom(nil)
            try MainLoop.wait { owner.usableContentSize.width > 608 }
            try check(owner.state == .zoomed, "After a zoom the window is \(owner.state).")
            try check(changes.hidden == [false], "Zoom to \(owner.usableContentSize.width) points showed the sidebar as \(changes.hidden).")
            owner.window.performZoom(nil)
            try MainLoop.wait { owner.usableContentSize.width <= 608 }
            try check(owner.state == .normal, "After the way back the window is \(owner.state).")
            try check(changes.hidden == [false, true] && owner.usableContentSize.width == 500,
                      "The way back gave \(owner.usableContentSize.width) points, and hid the sidebar as \(changes.hidden).")
        }
    }

    private static func movedWindowZoomsAgain() throws {
        try withPanes(remember: "moved") { _, owner, panes in
            let window = owner.window
            owner.dragCorner(to: NSSize(width: 500, height: owner.usableContentSize.height))
            window.performZoom(nil)
            let zoomed = window.frame
            window.setFrameOrigin(NSPoint(x: zoomed.minX + 60, y: zoomed.minY - 60))
            try check(owner.state == .zoomed && !window.isZoomed, "A moved window is \(owner.state), and for AppKit \(window.isZoomed ? "" : "not ")zoomed.")
            window.performZoom(nil)
            try check(window.frame == zoomed && owner.state == .zoomed && !panes.splitViewItems[0].isCollapsed,
                      "The second zoom gave \(window.frame), not \(zoomed), and the window is \(owner.state).")
        }
    }

    private static func resizingKeepsTheChosenWidth() throws {
        try withPanes(remember: "chosen", saved: "shown 250") { _, owner, panes in
            let width = { @MainActor in panes.splitViewItems[0].viewController.view.frame.width }
            let squeezed = 640 - 420 - margins(panes).sidebar
            for (window, sidebar) in [(700.0, 250.0), (640, squeezed), (900, 250), (500, 250), (1000, 250)] {
                owner.dragCorner(to: NSSize(width: window, height: owner.usableContentSize.height))
                try check(width() == sidebar && owner.usableContentSize.width == window,
                          "In a window of \(owner.usableContentSize.width) points the sidebar has \(width()), not \(sidebar).")
            }
        }
    }

    private static func widthIsKeptFromRightToLeft() throws {
        try withPanes(remember: "right", saved: "collapsed 250") { _, owner, panes in
            panes.splitView.userInterfaceLayoutDirection = .rightToLeft
            panes.toggleSidebar(nil)
            try settle(panes)
            let frame = panes.splitView.arrangedSubviews[0].frame
            try check(frame.maxX == panes.splitView.bounds.width, "The sidebar is at \(frame) of \(panes.splitView.bounds.width) points.")
            try check(panes.splitViewItems[0].viewController.view.frame.width == 250, "The width of 250 points became \(panes.sideWidth).")
        }
    }
}

extension RadioGroup {
    /// How often AppKit laid out each group while the test counts.
    fileprivate static var layouts: [ObjectIdentifier: Int] = [:]

    /// The test counts layouts, and after a second call it no longer does.
    fileprivate static func switchWhoCountsLayouts() {
        guard let real = class_getInstanceMethod(RadioGroup.self, #selector(RadioGroup.layout)),
              let test = class_getInstanceMethod(RadioGroup.self, #selector(RadioGroup.layoutInTheTest)) else { return }
        method_exchangeImplementations(real, test)
        layouts = [:]
    }

    @objc fileprivate dynamic func layoutInTheTest() {
        Self.layouts[ObjectIdentifier(self), default: 0] += 1
        layoutInTheTest()
    }
}
