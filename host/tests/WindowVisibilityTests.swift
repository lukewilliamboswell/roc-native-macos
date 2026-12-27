import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// What AppKit does with a window that the page hides, and what the window keeps.
@MainActor
enum WindowVisibilityTests {
    /// Counts what a real window would only do with an animation.
    private final class CountingWindow: NSWindow {
        var toggles = 0
        override func toggleFullScreen(_ sender: Any?) { toggles += 1 }
    }

    /// Answers as the app's delegate, and never lets AppKit end the tests.
    @MainActor private final class Ends: NSObject, NSApplicationDelegate {
        let app: AppDelegate
        init(_ app: AppDelegate) { self.app = app }
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
            app.applicationShouldTerminateAfterLastWindowClosed(sender)
        }
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { .terminateCancel }
    }

    private static let first: UInt32 = 10, second: UInt32 = 20

    private static func visible(_ shows: Bool, _ id: UInt32 = first) -> [UInt8] {
        AlertTests.attr("visibility", shows ? "visible" : "hidden", at: id)
    }

    /// Windows with a text area and a close handler each, and a status item that hears a
    /// press. A window of the test's own is the only one of its page.
    private static func withWindows(_ count: Int = 1, services: ServiceRegistry = ServiceRegistry(), window: NSWindow? = nil,
                                    _ run: @MainActor (Host, [WindowHost]) throws -> Void) throws {
        try AlertTests.withHost(services: services, nativeKeys: true, window: window) { host in
            let delegate = AppDelegate(spec: nil)
            delegate.host = host
            host.windowDelegate = delegate
            window?.delegate = delegate
            defer { delegate.host = nil }
            let page: UInt32 = window == nil ? 1 : 0
            var batch: [UInt8] = [0]
            if page == 1 { batch += AlertTests.elem("ui-windows", page, in: 0) }
            for (id, title) in [(first, "First"), (second, "Second")].prefix(count) {
                batch += AlertTests.elem("ui-window", id, in: page) + AlertTests.attr("window-title", "text:" + title, at: id)
                batch += WindowOwnershipModelTests.listener(id, handler: id + 100, type: "close-request")
                batch += AlertTests.elem("ui-text-area", id + 1, in: id) + InputOrderTests.listen("input", at: id + 1)
                batch += AlertTests.attr("startup-size", "400,200", at: id)
            }
            batch += AlertTests.elem("ui-status-item", 30, in: page == 1 ? page : first)
            for (name, value) in [("key", "main"), ("opens", "press"), ("label", "Clock"), ("icon", "symbol:clock"), ("title", "")] {
                batch += AlertTests.attr(name, value, at: 30)
            }
            host.apply(batch + InputOrderTests.listen("click", at: 30))
            let owners = host.documentWindows
            for owner in owners { owner.window.alphaValue = 0 }
            try check(window == nil || owners[0].window === window, "The page has another window.")
            host.beginPresenting()
            defer { for owner in owners { owner.window.orderOut(nil) } }
            host.sync()
            try run(host, owners)
        }
    }

    private static func settle(_ host: Host) throws {
        host.post {}
        try MainLoop.wait { host.pending.posted == 0 }
    }

    private static func field(_ id: UInt32, in host: Host) throws -> NSTextView {
        let owner = try require(host.window(of: host.node(id)), "The field has no window.")
        try check(owner.focus(host.node(id)), "The field took no focus.")
        return try require(owner.window.firstResponder as? NSTextView, "The field has no editor.")
    }

    private static func pressItem(_ host: Host) throws {
        let button = try require(host.statusItems[host.node(30)], "No status item.").place.button
        try check(button.action.map { NSApp.sendAction($0, to: button.target, from: button) } ?? false, "The item has no action.")
    }

    /// A log in a hidden window gets and loses lines, and nobody reads its children.
    private static func removedNodesOfAHiddenWindowGo() throws {
        try withWindows { host, owners in
            host.apply([0] + AlertTests.elem("ui-vstack", 200, in: first))
            host.apply([0] + visible(false))
            try settle(host)
            var gone: [WeakNode] = []
            for index in 0..<1000 {
                let id = UInt32(1000 + index)
                autoreleasepool {
                    host.apply([0] + AlertTests.elem("ui-text", id, in: 200))
                    gone.append(WeakNode(host.node(id)))
                    host.apply([0] + AlertTests.remove(id))
                }
            }
            try settle(host)
            let left = gone.count { $0.node != nil }
            try check(!owners[0].isPresented && left <= 100, "\(left) of 1000 removed nodes are still there.")
        }
    }

    /// The page hides the window and shows it again before the gesture in it has ended.
    /// The next hide ends the gesture too, or it would wait where nobody sees it.
    private static func gestureEndsAtEachHide() throws {
        try withWindows { host, owners in
            let area = try require(host.node(first + 1).view, "The text area has no view.")
            host.requests.begin(900, kind: 8, handler: nil, allowsUpdates: false)
            var ran = false
            let step = try require(host.keepPlace(of: area) { ran = true }, "The window did not wait.")
            let list = try require(step.list, "The gesture is for no element.")
            host.loads[list] = [try require(host.requests[900], "The load did not begin.").request]
            host.apply([0] + visible(false))
            host.sync()
            host.apply([0] + visible(true))
            host.sync()
            try settle(host)
            try check(!ran && owners[0].isPresented, "The gesture ended in a window that stays.")
            host.apply([0] + visible(false))
            try settle(host)
            try MainLoop.wait { !owners[0].isPresented }
            try check(ran, "The gesture still waits in the hidden window.")
        }
    }

    /// The way through `orderOut`, and the one through `close` for a window in the Dock.
    private static func comesBackAsItWas(minimized: Bool, zoomed: Bool) throws {
        try withWindows { host, owners in
            let owner = owners[0], window = owner.window
            let previous = NSApp.delegate, ends = Ends(try require(host.windowDelegate, "The windows have no delegate."))
            NSApp.delegate = ends
            defer { NSApp.delegate = previous }
            var closes = 0
            let seen = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { _ in
                MainActor.assumeIsolated { closes += 1 }
            }
            defer { NotificationCenter.default.removeObserver(seen) }
            let editor = try field(first + 1, in: host)
            editor.insertText("Half", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            window.setFrame(NSRect(x: 120, y: 160, width: 510, height: 330), display: false)
            if zoomed { window.zoom(nil) }
            try settle(host)
            let text = editor.string, marked = editor.markedRange()
            try check(text.hasSuffix("にほ") && marked.length == 2, "The text area composes \(text.debugDescription).")
            let frame = window.frame, state = owner.state, delegate = window.delegate
            try check(state == (zoomed ? .zoomed : .normal), "The window is \(state).")
            if minimized {
                window.miniaturize(nil)
                try MainLoop.wait { window.isMiniaturized && owner.state == .minimized }
            }
            AlertTests.events.removeAll()
            host.apply([0] + visible(false))
            try settle(host)
            try check(!window.isVisible && !window.isMiniaturized && !owner.isPresented, "The window is still on the screen or in the Dock.")
            try check(closes == (minimized ? 1 : 0), "AppKit told of \(closes) closes.")
            try check(host.documentWindows.count == 1 && !host.lifecycle.exiting && window.delegate === delegate && AlertTests.events.isEmpty,
                      "The host took the window as closed, and the app heard \(AlertTests.events).")
            try check(!window.isRestorable && NSApp.accessibilityWindows()?.contains { ($0 as? NSWindow) === window } != true,
                      "macOS or VoiceOver still finds the hidden window.")
            // AppKit asks in a later pass, if it does.
            var later = false
            DispatchQueue.main.async { later = true }
            try MainLoop.wait { later }
            try check(!ends.app.applicationShouldTerminateAfterLastWindowClosed(NSApp), "The app ends without a window on the screen.")
            host.apply([0] + visible(true))
            try settle(host)
            try check(window.isVisible && !window.isMiniaturized && owner.isPresented && owner.state == state, "The window did not come back as it was, but \(owner.state).")
            try check(window.frame == frame, "The window came back at \(window.frame), not \(frame).")
            try check(window.firstResponder === editor && editor.string == text && editor.markedRange() == marked,
                      "The text came back as \(editor.string.debugDescription).")
            // It closes by its button as before.
            try check(!host.shouldClose(window), "The window closed without its page.")
            try MainLoop.wait { AlertTests.events.contains { $0.handler == first + 100 } }
        }
    }

    static let cases: [Case] = [
        Case("WindowVisibilityTests.hiddenWindowComesBackAsItWas") { for zoomed in [false, true] { try comesBackAsItWas(minimized: false, zoomed: zoomed) } },
        Case("WindowVisibilityTests.windowHiddenInTheDockComesBackAsItWas") { try comesBackAsItWas(minimized: true, zoomed: true) },
        Case("WindowVisibilityTests.windowMenuListsWhatIsOnTheScreen") { try windowMenuListsWhatIsOnTheScreen() },
        Case("WindowVisibilityTests.hiddenTabLeavesTheOthers") {
            for behind in [false, true] { try hiddenTabLeavesTheOthers(minimized: false, behind: behind) }
        },
        Case("WindowVisibilityTests.tabHiddenInTheDockLeavesTheOthersThere") { try hiddenTabLeavesTheOthers(minimized: true, behind: false) },
        Case("WindowVisibilityTests.onlyTheStatusItemBringsTheAppForward") { try onlyTheStatusItemBringsTheAppForward() },
        Case("WindowVisibilityTests.previewFromTheStatusItemComesForward") { try previewFromTheStatusItemComesForward() },
        Case("WindowVisibilityTests.dockIconFollowsTheInfo") {
            for (info, policy) in [(nil, .regular), ([:], .regular), (["LSUIElement": false], .regular), (["LSUIElement": true], .accessory)]
                as [([String: Any]?, NSApplication.ActivationPolicy)] {
                try check(Grants.activationPolicy(info) == policy, "\(info ?? [:]) has the wrong policy.")
            }
        },
        Case("WindowVisibilityTests.authorHearsWhatBringsAHiddenAppBack") {
            // A status item is enough only beside a Dock icon, because a full menu bar leaves it out.
            try check(Host.nothingShows(dockIcon: true, statusItem: true) == nil, "The Dock icon and the status item are not enough.")
            for item in [false, true] {
                try check(Host.nothingShows(dockIcon: false, statusItem: item)?.contains("opening the app again shows none") == true, "An app without a Dock icon hears nothing.")
            }
            try check(Host.nothingShows(dockIcon: true, statusItem: false)?.contains("a click on the Dock icon shows none") == true, "An app without a status item hears nothing.")
        },
        Case("WindowVisibilityTests.questionAboutQuittingShowsItsWindow") { try questionAboutQuittingShowsItsWindow() },
        Case("WindowVisibilityTests.fullScreenEndsBeforeTheWindowHides") { try fullScreenEndsBeforeTheWindowHides() },
        Case("WindowVisibilityTests.popoverComesBackWithItsWindow") { try popoverComesBackWithItsWindow() },
        Case("WindowVisibilityTests.filePanelNeedsAWindow") { try filePanelNeedsAWindow() },
        Case("WindowVisibilityTests.removedNodesOfAHiddenWindowGo") { try removedNodesOfAHiddenWindowGo() },
        Case("WindowVisibilityTests.gestureEndsAtEachHide") { try gestureEndsAtEachHide() },
        Case("WindowVisibilityTests.lostTextIsShownAtAQuit") { try lostTextIsShownAtAQuit() },
    ]

    private static func windowMenuListsWhatIsOnTheScreen() throws {
        let previous = NSApp.windowsMenu, menu = NSMenu(title: "Window")
        NSApp.windowsMenu = menu
        defer { NSApp.windowsMenu = previous }
        for minimized in [false, true] {
            try withWindows { host, owners in
                let window = owners[0].window
                @MainActor func listed() -> Int { menu.items.count { $0.target as? NSWindow === window } }
                try MainLoop.wait { listed() == 1 }
                if minimized {
                    window.miniaturize(nil)
                    try MainLoop.wait { window.isMiniaturized && owners[0].state == .minimized }
                }
                host.apply([0] + visible(false))
                try MainLoop.wait { listed() == 0 }
                host.apply([0] + visible(true))
                try MainLoop.wait { listed() == 1 }
            }
        }
    }

    private static func hiddenTabLeavesTheOthers(minimized: Bool, behind: Bool) throws {
        try withWindows(2) { host, owners in
            let hides = owners[0], stays = owners[1]
            for owner in owners { owner.canBeTab(besideRowsOf: 1) }
            hides.window.addTabbedWindow(stays.window, ordered: .above)
            (behind ? stays : hides).selectTab()
            try settle(host)
            try check(hides.tabCount == 2, "The windows are not tabs.")
            if minimized {
                let front = behind ? stays : hides
                front.window.miniaturize(nil)
                try MainLoop.wait { front.window.isMiniaturized && front.state == .minimized }
            }
            host.apply([0] + visible(false))
            try settle(host)
            try MainLoop.wait { stays.window.isMiniaturized == minimized }
            try check(!hides.window.isVisible && !hides.window.isMiniaturized && stays.tabCount == 1, "The hidden tab stayed with the other.")
            try check(stays.window.isMiniaturized == minimized && stays.window.isVisible != minimized && !stays.isBehindTab,
                      "The other tab is not where the person left it.")
            try check((stays.state == .minimized) == minimized, "The other tab counts as \(stays.state).")
            guard !minimized else { return }
            host.apply([0] + visible(true))
            try settle(host)
            try check(hides.window.isVisible && hides.tabCount == 1 && stays.tabCount == 1, "The hidden tab came back into the group.")
        }
    }

    /// The app comes in front of others only for what the person did in the menu bar,
    /// and for a question about quitting.
    private static func onlyTheStatusItemBringsTheAppForward() throws {
        try withWindows(2) { host, _ in
            var came = 0
            host.activateApp = { came += 1 }
            host.apply([0] + visible(false))
            host.apply([0] + visible(true))
            try settle(host)
            try check(came == 0, "A turn that nobody asked for brought the app forward.")
            host.apply([0] + visible(false))
            AlertTests.answer = { $0.node == 30 ? [0] + visible(true) : [] }
            try pressItem(host)
            try settle(host)
            try check(came == 1 && host.documentWindows[0].isPresented, "A click on the item brought the app forward \(came) times.")
            AlertTests.answer = { _ in [] }
            try pressItem(host)
            try settle(host)
            try check(came == 1, "A click that shows nothing brought the app forward.")
        }
    }

    /// The panel opens after the turn, and no window of an app behind others could control it.
    private static func previewFromTheStatusItemComesForward() throws {
        try withWindows(services: .builtIn) { host, _ in
            let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data("a".utf8).write(to: place)
            defer { try? FileManager.default.removeItem(at: place) }
            let entry = try require(FileEntry.open(place.path).file, "Missing file.")
            let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
            defer { host.pageHandles.releaseUnsent(box) }
            let panel = try require(host.quickLook?.panel as? RecordedPreviewPanel, "A host test could open Quick Look.")
            var came = 0
            var shownWhenItCame: Bool?
            host.activateApp = {
                came += 1
                shownWhenItCame = panel.file != nil
            }
            @MainActor func look(_ id: UInt64) -> [UInt8] { ServiceTableTests.effect(id, kind: 203, handles: [RocBoxU64.value(of: box)]) }
            host.apply([0] + look(1))
            try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
            try check(came == 0 && panel.file != nil, "A preview that nobody asked for brought the app forward.")
            host.apply([0] + ServiceTableTests.cancel(1))
            try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
            AlertTests.answer = { $0.node == 30 ? [0] + look(2) : [] }
            try pressItem(host)
            try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
            AlertTests.answer = { _ in [] }
            try check(came == 1 && shownWhenItCame == false && panel.file != nil, "A preview from the item brought the app forward \(came) times.")
        }
    }

    private static func questionAboutQuittingShowsItsWindow() throws {
        try withWindows { host, owners in
            var came = 0
            host.activateApp = { came += 1 }
            let sheets = QueuedSheets()
            owners[0].sheetPresenter = sheets
            host.apply([0, 25, 1] + visible(false))
            AlertTests.answer = { event in
                event.payload == Array("quit".utf8) ? [0] + visible(true) + AlertTests.alert("Quit?", id: 40, in: first) : []
            }
            try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The quit did not wait for the hidden window.")
            try settle(host)
            try check(owners[0].isPresented && sheets.count == 1 && came >= 1, "The question is not in front of the person.")
        }
    }

    private static func fullScreenEndsBeforeTheWindowHides() throws {
        for fails in [false, true] {
            let window = CountingWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            try withWindows(window: window) { host, owners in
                let owner = owners[0]
                // The person entered full screen, and the page hides the window before it is there.
                owner.fullScreenWillChange()
                host.apply([0] + visible(false))
                try settle(host)
                try check(owner.isPresented && window.toggles == 0, "The window hid on its way into full screen.")
                owner.fullScreenDidChange(true)
                try settle(host)
                try check(owner.isPresented && window.toggles == 1, "The window did not leave full screen first.")
                if fails { owner.fullScreenDidFailToExit() } else { owner.fullScreenDidChange(false) }
                try settle(host)
                try check(!owner.isPresented && !window.isVisible && window.toggles == 1, "The window did not hide after full screen.")
            }
        }
    }

    private static func popoverComesBackWithItsWindow() throws {
        try withWindows { host, owners in
            var batch: [UInt8] = [0] + AlertTests.elem("ui-popover", 50, in: first) + AlertTests.attr("presentation", "presented", at: 50)
            batch += InputOrderTests.listen("dismiss", at: 50) + AlertTests.elem("ui-popover-anchor", 51, in: 50)
            batch += AlertTests.elem("ui-button", 52, in: 51) + AlertTests.elem("ui-text", 53, in: 50) + AlertTests.text("More", 54, in: 53)
            host.apply(batch)
            try settle(host)
            let popover = try require(owners[0].popover(host.node(50)), "Missing popover.")
            try check(popover.nativeWindow != nil, "The popover did not open.")
            AlertTests.events.removeAll()
            host.apply([0] + visible(false))
            try settle(host)
            try check(popover.nativeWindow == nil && AlertTests.events.isEmpty, "The popover stayed, or the app heard \(AlertTests.events).")
            host.apply([0] + visible(true))
            try settle(host)
            try check(popover.nativeWindow != nil, "The popover did not come back.")
        }
    }

    private static func filePanelNeedsAWindow() throws {
        try ServiceTableTests.recording(.files) { host in
            let files = try require(host.fileService, "Missing file service."), panels = ScriptedFilePanels()
            files.filePanels = panels
            host.apply(FilePanelsModelTests.twoWindows() + visible(false, 10) + visible(false, 20))
            try FilePanelsModelTests.ask(FilePanelsModelTests.pick(1), in: 1, of: host)
            try MainLoop.wait { !ServiceTableTests.received.isEmpty }
            try check(panels.opens.isEmpty && ServiceTableTests.received.count == 1, "A panel opened with no window.")
            host.apply([0] + visible(true, 20))
            try FilePanelsModelTests.ask(FilePanelsModelTests.pick(2), in: 1, of: host)
            try MainLoop.wait { !panels.opens.isEmpty }
            try check(panels.opens[0].window === host.documentWindows[1].window, "The panel is not over the window on the screen.")
        }
    }

    /// The app doesn't end over a text that lost its place, though no window is there to show it.
    private static func lostTextIsShownAtAQuit() throws {
        try withWindows { host, owners in
            owners[0].sheetPresenter = QueuedSheets()
            let editor = try field(first + 1, in: host)
            editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            host.apply([0] + visible(false))
            try settle(host)
            host.apply([0] + AlertTests.remove(first + 1))
            try settle(host)
            let edit = try require(host.lostEdits.first, "The text is gone.")
            try check(edit.sheet == nil, "A sheet opened while no window is on the screen.")
            try check(host.shouldTerminate(keyWindow: nil) != .terminateNow, "The app ended with the text.")
            let sheet = try require(host.lostEdits.first?.sheet?.sheetWindow, "The text has no sheet.")
            defer { sheet.window.orderOut(nil) }
            try check(sheet.window.isVisible && sheet.standsAlone && !owners[0].isPresented,
                      "Nobody can see the text.")
        }
    }
}
