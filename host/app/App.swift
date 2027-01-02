// One application runs one engine, shared by all its document windows.

import AppKit
import HostCore
import HostDrawing
import HostObserve

// MARK: - The application

/// The app's window. AppKit keeps a window within its screen's visible
/// area when it is shown, so the size a window settles at would depend on
/// the display a spec runs on (a runner's 1024x768 screen with its Dock
/// shortens a tall window). In a spec the window keeps the size the host
/// gives it, within the room the spec's `(screen-size W H)` sets; otherwise
/// it is constrained as any window is, and the host keeps it within its
/// screen (`WindowHost.windowRoom`).
@MainActor
final class HostWindow: NSWindow {
    weak var windowHost: WindowHost?
    var sheetCancel: (() -> Void)?
    private var dispatchingKey: (event: NSEvent, composing: Bool)?

    /// What a picture shows, for as long as it is drawn. AppKit asks a window for its
    /// state, and one that is not on the screen has none.
    var pictured: (isKey: Bool, isMain: Bool)?
    override var isKeyWindow: Bool { pictured?.isKey ?? super.isKeyWindow }
    override var isMainWindow: Bool { pictured?.isMain ?? super.isMainWindow }

    private var hasMarkedText: Bool { (firstResponder as? NSTextView)?.hasMarkedText() == true }
    var composingKey: Bool { dispatchingKey?.composing == true || hasMarkedText }

    // The View menu changes AppKit's chrome without an engine mutation.
    // Recompute the native frame limits before the next user resize.
    override func toggleToolbarShown(_ sender: Any?) {
        let wasVisible = toolbar?.isVisible
        if wasVisible == true { windowHost?.toolbar.endFind() }
        if let windowHost { windowHost.changeChrome { super.toggleToolbarShown(sender) } } else { super.toggleToolbarShown(sender) }
        guard toolbar?.isVisible != wasVisible, let owner = windowHost,
              owner.host?.canTurn() == true else { return }
        owner.refit()
    }

    @objc func findInToolbar(_ sender: Any?) { windowHost?.toolbar.find() }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(findInToolbar(_:)): windowHost?.toolbar.canFind == true
        case #selector(toggleSidebar(_:)), #selector(toggleInspector(_:)): validateUserInterfaceItem(item)
        default: super.validateMenuItem(item)
        }
    }

    // AppKit asks this for the buttons of the toolbar.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(toggleSidebar(_:)), #selector(toggleInspector(_:)): windowHost?.panes?.validateUserInterfaceItem(item) == true
        default: super.validateUserInterfaceItem(item)
        }
    }

    // The panes are not behind the window for a search that starts at it.
    @objc func toggleSidebar(_ sender: Any?) { windowHost?.panes?.toggleSidebar(sender) }
    @objc func toggleInspector(_ sender: Any?) { windowHost?.panes?.toggleInspector(sender) }

    override func sendEvent(_ event: NSEvent) {
        let previous = dispatchingKey
        dispatchingKey = event.type == .keyDown ? (event, hasMarkedText) : nil
        defer {
            if windowHost?.responderShortcut?.event === event { windowHost?.responderShortcut = nil }
            dispatchingKey = previous
        }
        if event.type == .keyDown, event.keyCode == 53, Menus.keyFlags(event.modifierFlags) == 0,
           performKeyEquivalent(with: event) { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if composingKey { return false }
        // A search or inline draft gets Escape before a Cancel button can
        // claim the key as an equivalent.
        if event.keyCode == 53, Menus.keyFlags(event.modifierFlags) == 0,
           let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            if editor.delegate is NSSearchField, !editor.string.isEmpty { return false }
            if let label = focusResponder as? EditableLabel, label.validates { return false }
        }
        if super.performKeyEquivalent(with: event) { return true }
        guard let sheetCancel else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard event.charactersIgnoringModifiers == ".", modifiers == .command else { return false }
        sheetCancel()
        return true
    }

    override func keyDown(with event: NSEvent) {
        if windowHost?.hearAfterResponder(event) == true { return }
        if let sheetCancel, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           !composingKey {
            sheetCancel()
            return
        }
        super.keyDown(with: event)
    }

    /// The end of the responder chain, where AppKit makes the alert sound.
    override func noResponder(for selector: Selector) {
        if Settings.current.alerts { super.noResponder(for: selector) }
    }

    /// A text editor passes on a text command that it has no use for, such as
    /// `noop:` for a chord that is no text command. The app can have bound that
    /// chord. AppKit's window makes the alert sound itself for a command that
    /// neither it nor its delegate has.
    override func doCommand(by selector: Selector) {
        if !responds(to: selector), !composingKey, windowHost?.hearAfterResponder(dispatchingKey?.event ?? NSApp?.currentEvent) == true { return }
        guard Settings.current.alerts || responds(to: selector) || delegate?.responds(to: selector) == true else { return }
        super.doCommand(by: selector)
    }

    override func cancelOperation(_ sender: Any?) {
        if composingKey { return }
        if windowHost?.hearAfterResponder(dispatchingKey?.event ?? NSApp?.currentEvent) == true { return }
        if let sheetCancel { sheetCancel() } else { super.cancelOperation(sender) }
    }

    override func zoom(_ sender: Any?) {
        windowHost?.zoomStarts()
        super.zoom(sender)
        windowHost?.zoomEnded()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Settings.current.screen == .virtual ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// A menu item for the first responder names no target, so AppKit looks for one
/// when the person chooses it. The input before it comes first.
@MainActor
class HostApplication: NSApplication {
    private var host: Host? { (delegate as? AppDelegate)?.host }

    // A popover has a window of AppKit's own, so look at each press here.
    override func sendEvent(_ event: NSEvent) {
        let press = event.isPress ? host?.beginPress(event) : nil
        super.sendEvent(event)
        if let press { host?.endPress(press) }
    }

    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if let item = sender as? NSMenuItem, let host, host.keepCommand(item, to: target) { return true }
        return super.sendAction(action, to: target ?? editAnswers(to: sender), from: sender)
    }

    /// AppKit asks this to show a menu item, and does a search of its own to run it.
    override func target(forAction action: Selector, to target: Any?, from sender: Any?) -> Any? {
        if target == nil, let answers = editAnswers(to: sender) { return answers }
        return super.target(forAction: action, to: target, from: sender)
    }

    private func editAnswers(to sender: Any?) -> EditAnswers? {
        (sender as? NSMenuItem).flatMap { EditAnswers.find(for: $0, in: keyWindow, main: mainWindow) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    enum ReloadMode {
        case inPlace, rebuild

        var title: String {
            switch self {
            case .inPlace: "Reload"
            case .rebuild: "Rebuild and Reload"
            }
        }
    }

    let spec: SpecSteps?
    let reloadMode: ReloadMode?
    let probes: Probes
    var host: Host?
    let grants = Grants()
    let openRequests = OpenRequests.current
    /// The first turn has run, so a subscription would be there.
    private var started = false

    init(spec: SpecSteps?, reloadMode: ReloadMode? = .inPlace, probes: Probes = .empty) {
        self.spec = spec
        self.reloadMode = reloadMode
        self.probes = probes
        super.init()
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let launch = Observe.current?.launch
        launch?.enter(.page)
        _ = Assets.folder
        grants.seal()
        if Self.needsFilesGrant(Bundle.main.infoDictionary, grants.table) {
            fatal("document_types in macos.json needs Grants.files in the app's grants")
        }
        // `ROC_APPEARANCE=dark` (or `light`) draws the app in that appearance
        // whatever the system's, to check both looks.
        if let appearance = Settings.current.appearance.appearanceName {
            NSApp.appearance = NSAppearance(named: appearance)
        }
        let host = Host(services: grants.services, launchProbes: probes)
        attach(host)
        if let spec { host.drive(spec) }
        launch?.enter(.mount)
        host.start()
        started = true
        guard host.canTurn() else { return }
        openRequests.sayIfUnheard()
        launch?.enter(.present)
        host.beginPresenting()
        RunFolder.removeLeft()
        launch?.enter(.draw)
        if let spec {
            host.run(spec: spec)
        } else if Self.comesForward(at: note.userInfo, with: openRequests.waiting.first?.asked), host.documentWindows.contains(where: { !$0.startsMinimized && $0.isPresented }) {
            NSApp.activate()
        }
    }

    /// Every start comes forward but one that macOS made for a notification, which is known
    /// from the launch or from the button that waits. For a click on the notification
    /// itself, macOS brings the app forward.
    static func comesForward(at launch: [AnyHashable: Any]?, with first: OpenRequests.Asked?) -> Bool {
        if case .notification(_, button: .some) = first { return false }
        return launch?[NSApplication.launchUserNotificationUserInfoKey] == nil
    }

    /// macOS can call this before the app has a page.
    func application(_ application: NSApplication, open urls: [URL]) {
        takeRequest { $0.add(urls) }
    }

    /// Add what macOS or the person asks for, at any time of the app's life.
    func takeRequest(_ add: (OpenRequests) -> Void) {
        add(openRequests)
        guard started, let host else { return }
        if host.canTurn() { openRequests.sayIfUnheard() } else { openRequests.sayIfLost() }
    }

    /// Finder offers the app for files that it could not take. An author hears of it at
    /// the first start of the bundle.
    static func needsFilesGrant(_ infoDictionary: [String: Any]?, _ grants: GrantTable) -> Bool {
        (infoDictionary?["CFBundleDocumentTypes"] as? [Any])?.isEmpty == false && !grants.contains(.files)
    }

    /// The person clicked the app's icon in the Dock, or opened the app again.
    func applicationShouldHandleReopen(_ application: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let host, host.canTurn(), !host.reopen(openRequests) else { return true }
        openRequests.sayIfUnheard()
        return false
    }

    func windowDidBecomeMain(_ note: Notification) {
        guard let owner = owner(note) else { return }
        if host?.raising != true { host?.personActs(in: owner) }
        host?.becameMain(owner)
    }

    func windowDidResignMain(_ note: Notification) {
        guard let owner = owner(note) else { return }
        host?.ownership.resign(owner)
    }

    /// The window moved to another screen, or the screens changed: the
    /// window keeps within the room it now has (`WindowHost.windowRoom`).
    /// After the change, between turns: AppKit may report it from inside
    /// a resize the host itself made.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let owner = host?.window(for: sender) else { return frameSize }
        return owner.userResizeFrame(frameSize)
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        host?.window(for: window)?.standardFrame(defaultFrame) ?? defaultFrame
    }

    func windowShouldZoom(_ window: NSWindow, toFrame: NSRect) -> Bool {
        host?.window(for: window)?.shouldZoom() ?? true
    }

    private func owner(_ note: Notification) -> WindowHost? {
        host?.window(for: note.object as? NSWindow)
    }

    func windowDidMove(_ note: Notification) {
        if let window = note.object as? NSWindow, let owner = host?.window(for: window), owner.window === window {
            owner.recordMovedOrResizedFrame()
        }
    }

    func windowDidResize(_ note: Notification) {
        if let owner = owner(note) { owner.resized(inLiveResize: owner.window.inLiveResize) }
    }

    func windowWillStartLiveResize(_ note: Notification) { owner(note)?.resizeStarts() }

    func windowDidEndLiveResize(_ note: Notification) { owner(note)?.resizeEnded() }

    func windowDidMiniaturize(_ note: Notification) { owner(note)?.miniaturizationChanged(true) }

    func windowDidDeminiaturize(_ note: Notification) { owner(note)?.miniaturizationChanged(false) }

    func windowDidChangeOcclusionState(_ note: Notification) { owner(note)?.updateSurfaceTicking() }

    func windowWillEnterFullScreen(_ note: Notification) { owner(note)?.fullScreenWillChange() }

    func windowWillExitFullScreen(_ note: Notification) { owner(note)?.fullScreenWillChange() }

    func windowDidEnterFullScreen(_ note: Notification) { owner(note)?.fullScreenDidChange(true) }

    func windowDidExitFullScreen(_ note: Notification) { owner(note)?.fullScreenDidChange(false) }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { host?.window(for: window)?.fullScreenDidChange(false) }

    func windowDidFailToExitFullScreen(_ window: NSWindow) { host?.window(for: window)?.fullScreenDidFailToExit() }

    func windowDidChangeScreen(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        FrameClock.shared.displayReturned()
        host?.post { [weak host, weak window] in
            guard let host, host.canTurn(), let window else { return }
            host.window(for: window)?.refit()
        }
    }

    /// The front app becomes active again after an unlock. A visible window of
    /// another app gets no such call, and waits for the displays to wake.
    func applicationDidBecomeActive(_ note: Notification) {
        FrameClock.shared.displayReturned()
        SystemPreviewPanel.shared.appCameForward()
    }

    func applicationDidChangeScreenParameters(_ note: Notification) {
        FrameClock.shared.displayReturned()
        host?.post { [weak host] in
            guard let host, host.canTurn() else { return }
            for owner in host.windows { owner.displaysChanged() }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { host?.shouldClose(sender) ?? true }

    func windowWillClose(_ note: Notification) {
        if let window = note.object as? NSWindow {
            if let owner = host?.window(for: window), owner.window === window { owner.detachFrameName() }
            host?.windowDidCommitClose(window)
        }
    }

    // The window close callback already commits an unguarded termination.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { host == nil }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        let reply = host?.shouldTerminate(keyWindow: app.keyWindow) ?? .terminateNow
        guard reply == .terminateNow, !halted, host?.finishWork({ NSApp.reply(toApplicationShouldTerminate: true) }) == true else { return reply }
        return .terminateLater
    }

    private func attach(_ host: Host) {
        self.host = host
        host.windowDelegate = self
        host.terminateApplication = { NSApp.terminate(nil) }
        if spec == nil {
            host.activateApp = { NSApp.comeForward() }
            host.callForPerson = {
                NSApp.comeForward()
                // As for a key that nothing hears, a responder beeps.
                NSApp.noResponder(for: #selector(NSResponder.keyDown(with:)))
            }
        }
        host.replyToTermination = { [weak self] allow in
            // A cancelled termination or a fatal never waits.
            if allow, !halted, self?.host?.finishWork({ NSApp.reply(toApplicationShouldTerminate: true) }) == true { return }
            NSApp.reply(toApplicationShouldTerminate: allow)
        }
    }

    /// Closing the window or quitting tears the engine down once.
    func applicationWillTerminate(_ note: Notification) {
        host?.stopForExit()
        Observe.current?.stop()
        // A fatal can release an already held native termination.
        if halted { exit(1) }
    }

    /// Reload (Cmd-R, or a spec's `(reload)` step): retire the engine and
    /// mount a fresh one. A single window can keep its size and position.
    /// A group of document windows is rebuilt from the new store.
    /// Under `roc main.roc` the mount is a Roc entry point, so it runs the
    /// newest code hot reloading has loaded (docs/develop.adoc, "Reload as you save").
    @discardableResult
    func reload() -> Host? {
        guard let old = host, old.canTurn() else { return nil }
        if old.turnDepth > 0 {
            old.post { [weak self, weak old] in
                if let self, let old, old.canTurn(), self.host === old { self.reload() }
            }
            return nil
        }
        // Only the person can close a print panel, and a new page would not know of it.
        let waits = old.fileService?.panels.holdsPage { [weak self, weak old] in
            if let self, let old, old.canTurn(), self.host === old { self.reload() }
        }
        guard waits != true else { return nil }
        old.finishInput()
        guard old.canTurn() else { return nil }
        grants.verifyReload()
        let window = old.isMultiWindow ? nil : old.documentWindows.first
        Observe.current?.log("notice", "Reloading the page.")
        old.retire()
        let fresh = Host(windowHost: window, services: grants.services, launchProbes: probes)
        fresh.specRecording = old.specRecording
        old.specRecording = nil
        attach(fresh)
        if let spec = old.specSteps { fresh.drive(spec, reloading: true) }
        fresh.start()
        if let window, !fresh.isMultiWindow {
            fresh.presentingWindows = old.presentingWindows
            if window.isPresented { window.applyStartupState() }
            // The old page had hidden it.
            if !fresh.awaitingPresentation.isEmpty { fresh.presentDocuments() }
        } else {
            fresh.beginPresenting()
        }
        fresh.bench?.startHUD()
        fresh.trace("RELOAD")
        return fresh
    }

    @objc func reloadEngine(_ sender: Any?) {
        requestReload(flush: { _ = UserDefaults.standard.synchronize() }, terminate: { status in
            Observe.current?.stop()
            exit(status)
        })
    }

    /// A spec remounts within its process. A bundle asking for a new build
    /// must finish the engine turn, flush storage and stop before it exits.
    func requestReload(flush: @escaping () -> Void, terminate: @escaping (Int32) -> Void) {
        if spec != nil || reloadMode == .inPlace {
            reload()
            return
        }
        guard reloadMode == .rebuild, let old = host, old.canTurn() else { return }
        if old.turnDepth > 0 {
            old.post { [weak self, weak old] in
                if let self, let old, old.canTurn(), self.host === old {
                    self.requestReload(flush: flush, terminate: terminate)
                }
            }
            return
        }
        old.finishInput()
        // Before the page stops, which forgets what the person gave up.
        let leave: @MainActor () -> Void = {
            flush()
            old.stopForExit()
            terminate(82)
        }
        let waits = old.quitWait.begin(canStay: true) { [weak self, weak old] quit in
            if quit, let self, let old, old.canTurn(), self.host === old { self.requestReload(flush: flush, terminate: terminate) }
        }
        guard !waits else { return }
        // Its services stop now, so the page takes no turn that would show it.
        // A quit during the wait ends the app without a new build.
        old.lifecycle.beginExit()
        if !old.finishWork(leave) { leave() }
    }

    /// Only `roc run macos dev` can answer a request for a new build, so a
    /// build that it did not start has the menus of the shipped app.
    static func reloadMode(development: Bool, bundlePath: String, infoDictionary: [String: Any]?) -> ReloadMode? {
        guard development else { return nil }
        if !Settings.isApplicationBundle(bundlePath: bundlePath, infoDictionary: infoDictionary) {
            return .inPlace
        }
        return Settings.allowsDevelopmentVariables(bundlePath: bundlePath, infoDictionary: infoDictionary) ? .rebuild : nil
    }
}

extension Host {
    func stopForExit() {
        Observe.current?.endAllocationWorkload()
        Observe.current?.endNodes()
        stop()
        RunFolder.current.remove()
        TemporaryPath.removeFolders()
    }

    /// Teardown: cancel every effect in flight,
    /// then release the engine (`roc_engine_drop`) once. No turn runs after it.
    func stop() {
        guard !halted, !turnQueue.retired else { return }
        cancelHeldTermination()
        retireTurns()
        if turnDepth > 0 {
            stopPending = true
        } else {
            finishStop()
        }
    }

    func finishStop() {
        stopPending = false
        specRecording?.discard()
        teardown()
        trace("DROP")
    }

    /// Reload's half of teardown: cancel every effect in flight and stop
    /// listening, then release the engine, as `finishStop` does.
    func retire() {
        guard !turnQueue.retired else { return }
        closeAnswers()
        precondition(turnDepth == 0, "reload must wait for the running turn")
        cancelHeldTermination()
        retireTurns()
        teardown()
    }

    private func teardown() {
        menuMirror.retire()
        // AppKit can retain controls across reload. Release their targets,
        // delegates and observers while the old hierarchy is still intact.
        unheardText.removeAll()
        root.walk { node in node.elementKind?.detach(node) }
        byView.removeAll()
        teardownEffects()
        NotificationCenter.default.removeObserver(self, name: NSTextView.didChangeSelectionNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
        textControls.removeAll()
        unseenText.removeAll()
        dirtyText.removeAll()
        touchedControls.removeAll()
        lateControls.removeAll()
        bench?.detach(self)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didEndSheetNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
        for targets in tooltipTargets.values { targets.setHelp(nil) }
        tooltipTargets.removeAll()
        if isMultiWindow {
            for owner in documentWindows { closeDocument(owner) }
        } else {
            for window in windows { window.detach() }
        }
        // Nodes hold their parents strongly. Break the cycles before release.
        root.walk {
            $0.parent = nil
            $0.fonts = nil
        }
        engine.drop()
        pageHandles.discard()
        deactivatePage(self)
    }
}

extension NSApplication {
    /// In front of other apps, also after Hide. An app without a Dock icon has nothing
    /// else that shows it again.
    func comeForward() {
        if isHidden { unhide(nil) }
        activate()
    }
}
