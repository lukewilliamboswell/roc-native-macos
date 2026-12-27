import AppKit
import HostCore
import HostObserve

/// A page owns the engine and its app-level declarations. Each document
/// owns a separate content stack, focus loop, sheet queue and native window.
extension Host {
    private func makeDocument() -> WindowHost {
        let owner = Observe.first("window") {
            LayoutCounts.opening {
                let window = HostWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                        styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                        backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.tabbingMode = .disallowed
                window.title = Menus.appName
                window.delegate = windowDelegate
                return WindowHost(window, probes: probes)
            }
        }
        awaitingPresentation.append(owner)
        return owner
    }

    func attachDocument(_ owner: WindowHost, root content: Node) {
        Observe.first("content") {
            LayoutCounts.charging(owner) { attach(owner, root: content) }
        }
    }

    private func attach(_ owner: WindowHost, root content: Node) {
        let stack = Stack(.vertical)
        content.view = stack
        let item = makeItem(for: content, stack)
        item.content = .stack(LayoutStack())
        content.item = item
        if content !== root { content.documentWindow = owner }
        ownership.add(owner)
        closingWindow = nil
        owner.work.add(pendingTurnWork)
        pendingTurnWork = WorkCounters()
        owner.work.viewCreate += 1
        owner.attach(self, root: content, stack: stack)
        for (name, value) in [("spacing", "12"), ("padding", owner.rootPadding), ("align", "fill")] {
            setAttr(content, name, value)
        }
    }

    private func isAnchor(_ n: Node) -> Bool {
        switch n.kind {
        case .comment: true
        case .text: n.text.isEmpty
        default: false
        }
    }

    private func checkGroupChild(_ n: Node) {
        if isAnchor(n) { return }
        switch n.name {
        case "ui-window", "ui-menu-bar", "ui-dock-tile", "ui-status-item": break
        default: fatal("Ui.windows accepts only windows and app-level declarations")
        }
    }

    /// Wait for the engine's root before allocating a default document.
    /// A conditional insertion site can precede the root itself.
    func prepareWindowRoot(_ node: Node, parent: Node) {
        if parent.name == "ui-windows" { checkGroupChild(node) }
        guard parent === root, !isAnchor(node) else { return }
        if node.name == "ui-windows" {
            beginWindowGroup()
        } else if isMultiWindow {
            if launched { fatal("The window mode cannot change after launch") }
            fatal("Ui.windows must be the outermost element")
        } else if documentWindows.isEmpty {
            attachDocument(makeDocument(), root: root)
        }
    }

    func beginWindowGroup() {
        guard ownership.selectMode(.multiWindow) else { fatal("The window mode cannot change after launch") }
        // A test can supply an initial window, and a development reload
        // can supply one from a previous single-window page.
        if let first = documentWindows.first, first.root === root {
            endPresentations(first)
            closeDocument(first)
            root.view = nil
        }
    }

    func openDocument(_ declaration: Node) {
        guard declaration.documentWindow == nil else { return }
        attachDocument(makeDocument(), root: declaration)
    }

    /// Check after the batch so LISTEN and all template holes are installed.
    func updateWindowDeclaration() {
        if let node = lostEditWindow, let siblings = node.parent?.children, siblings.contains(where: { $0 !== node && $0.name == "ui-window" }) {
            closeLostEditWindow()
        }
        if isMultiWindow {
            let children = root.children.filter { !isAnchor($0) }
            guard children.count == 1, let group = children.first, group.name == "ui-windows" else {
                if launched { fatal("The window mode cannot change after launch") }
                fatal("Ui.windows must be the outermost element")
            }
            if !launched && documentWindows.isEmpty { fatal("Ui.windows must open at least one window at launch") }
            for child in group.children { checkGroupChild(child) }
            for owner in documentWindows {
                guard let declaration = owner.declarationNode, declaration.listeners["close-request"] != nil else {
                    fatal("Each Ui.window inside Ui.windows must handle close")
                }
                Observe.first("declaration") { owner.configure([declaration]) }
                updateEdited(owner, declaration)
            }
        } else {
            if documentWindows.isEmpty { attachDocument(makeDocument(), root: root) }
            let owner = primaryWindow
            let wrapper = owner.declarationNode
            // Removing a lone declaration closes it. Replacing it with
            // another type of root would change the page's window mode.
            let hasContent = root.children.contains { !isAnchor($0) }
            if wrapper != nil || hasContent || ownership.mode == nil {
                guard ownership.selectMode(wrapper == nil ? .bare : .singleWindow) else {
                    fatal("The window mode cannot change after launch")
                }
            }
            Observe.first("declaration") { owner.configure(root.children) }
            updateEdited(owner, wrapper)
        }
        launched = true
    }

    func updateEdited(_ owner: WindowHost, _ declaration: Node?) {
        var edited: Bool
        if let declaration {
            let word = declaration.attrs["edited"] ?? "false"
            guard word == "true" || word == "false" else { fatal("ui-window: invalid edited state") }
            edited = word == "true"
        } else {
            edited = lifecycle.guardOn
        }
        if owner.holdsLostEdit { edited = true }
        guard owner.window.isDocumentEdited != edited else { return }
        owner.window.isDocumentEdited = edited
        if edited { lifecycle.marked(owner.windowID) }
    }

    func placeDocument(_ owner: WindowHost) {
        // Several new documents can be sized before any is made main.
        let preceding = documentWindows.prefix { $0 !== owner }.filter(\.isPresented)
        guard let anchor = preceding.last(where: { candidate in awaitingPresentation.contains { $0 === candidate } })
                ?? ownership.lastActivated ?? preceding.last, anchor !== owner else {
            owner.window.center()
            return
        }
        // AppKit places the receiver at the given point and returns the
        // shifted point for the next window. Zero asks for the anchor's
        // current position, constrained to its visible screen.
        let next = anchor.window.cascadeTopLeft(from: .zero)
        _ = owner.window.cascadeTopLeft(from: next)
    }

    func beginPresenting() {
        presentingWindows = true
        presentDocuments()
    }

    /// Attach and size first. AppKit can send delegate messages synchronously
    /// while a window is being ordered, and a handler can close any document.
    func presentDocuments() {
        let opening = awaitingPresentation
        awaitingPresentation = []
        for owner in opening where owner.host === self { open(owner) }
        if let target = requestedFront {
            requestedFront = nil
            activateWindow(target)
        }
    }

    /// Put the window on the screen, for the first time or after it was hidden.
    func open(_ owner: WindowHost) {
        if !owner.hasWindowDeclaration { owner.window.center() }
        let minimized = owner.opensMinimized
        let focused = owner.focusResponder, revision = owner.keyFocus.focusRevision
        if specSteps != nil || minimized {
            owner.window.orderFrontRegardless()
            if specSteps != nil && !minimized { becameMain(owner) }
        } else {
            bringForward(owner)
            owner.refit()
        }
        guard owner.host === self else { return }
        // AppKit can move the keyboard, such as from a button to a list, when it shows a window
        // for the first time. The app's own focus stays, unless the app has moved it meanwhile.
        if let focused, owner.focusResponder !== focused, owner.keyFocus.focusRevision == revision { owner.setFocus(focused) }
        owner.shown()
        comeForward(with: owner)
    }

    func sheetWindow(id: UInt64) -> WindowHost? {
        for owner in documentWindows {
            if let entry = owner.sheets.entry(id: id) { return entry.content }
        }
        return nil
    }

    func endPresentations(_ owner: WindowHost) {
        fileService?.cancelWork(in: owner)
        quickLook?.close(in: owner)
        owner.retirePopovers()
        owner.alerts.retire()
        unmountSheets(owner.sheets.ordered, from: owner)
        owner.hovered.removeAll()
    }

    func closeDocument(_ owner: WindowHost) {
        guard ownership.window(for: owner.identity) === owner else { return }
        awaitingPresentation.removeAll { $0 === owner }
        if requestedFront === owner { requestedFront = nil }
        owner.root?.documentWindow = nil
        owner.detachFrameName()
        owner.window.delegate = nil
        let wasMain = ownership.lastActivated === owner
        let tabs = owner.tabs
        ownership.remove(owner)
        if documentWindows.isEmpty { closingWindow = owner }
        if let next = activeWindow {
            bench?.follow(next)
            if wasMain { activateNext(after: tabs) }
        }
        // Native teardown can end the token field's editing session. Its
        // callback may still be on the stack when it closes a document.
        let close = { [steps = specSteps] in
            owner.close(retiringWorkIn: steps)
        }
        if fileService?.panels.holds(owner, close) == true { return }
        if let field = editingTokenField, deferTokenDetach(in: field, close) { return }
        close()
    }

    /// The main window has gone. A driven app may never become the foreground
    /// application, so AppKit makes no other window main. Let a new presentation or
    /// explicit activation take priority.
    func activateNext(after tabs: NSWindowTabGroup?) {
        guard specSteps != nil else { return }
        post { [weak self] in
            guard let self, self.ownership.lastActivated == nil,
                  let next = tabs?.selectedWindow.flatMap(self.window(for:)) ?? self.activeWindow,
                  next.isPresented, next.state != .minimized else { return }
            self.activateWindow(next)
        }
    }

    /// The app does this, and not the person.
    private func bringForward(_ owner: WindowHost) {
        let before = raising
        raising = true
        owner.selectTab()
        owner.window.makeKeyAndOrderFront(nil)
        raising = before
        keysFollow(to: owner.window)
    }

    /// macOS asks for something that the app shows. When every window is in the Dock,
    /// the one that went there last comes back, or the person would see nothing.
    /// macOS brings the app forward, unless whoever asked did not want that.
    func showWindowForRequest() {
        guard documentWindows.allSatisfy({ $0.state == .minimized || $0.isUnseen }) else { return }
        documentWindows.filter { $0.isPresented && $0.state == .minimized }.max { $0.minimizedAt < $1.minimizedAt }?.leaveDock()
    }

    func activateWindow(_ owner: WindowHost) {
        guard canTurn(), ownership.window(for: owner.identity) === owner else { return }
        guard owner.isPresented else { return sayHidden(owner, "it cannot come to the front") }
        if owner.state == .minimized { owner.leaveDock() }
        if specSteps != nil {
            owner.selectTab()
            owner.window.orderFrontRegardless()
            becameMain(owner)
        } else {
            bringForward(owner)
        }
        comeForward(with: owner)
    }

    func becameMain(_ owner: WindowHost) {
        guard canTurn() else { return }
        let isNew = ownership.activate(owner)
        owner.cameForward()
        guard isNew, canTurn() else { return }
        bench?.follow(owner)
        sendWindowEvent("activate", to: owner)
    }

    func requestClose(_ owner: WindowHost) {
        guard ownership.window(for: owner.identity) === owner else { return }
        if shouldClose(owner.window) { owner.window.performClose(nil) }
    }
}
