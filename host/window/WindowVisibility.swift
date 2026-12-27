import AppKit
import HostCore
import HostObserve

/// A window that the page hides stays open, off the screen. Its turns still apply their
/// attributes and make views, but nothing in it is laid out until it shows again.
extension WindowHost {
    /// The page hides the window, or the one under this sheet.
    var isHidden: Bool { !standsAlone && !(sheetOwner ?? self).isPresented }
    /// Hidden or behind another tab. Either way nobody sees it, so it neither takes a
    /// size nor opens anything until it shows.
    var isUnseen: Bool { isHidden || (sheetOwner ?? self).isBehindTab }

    /// The one place that takes the window off the screen. AppKit's `orderOut` leaves a
    /// window in the Dock where it is, so that one closes. It keeps all that is in it,
    /// and nobody hears of a close.
    func leaveScreen() {
        leavingScreen = true
        defer { leavingScreen = false }
        if window.isMiniaturized {
            let delegate = window.delegate
            window.delegate = nil
            let others = window.tabGroup?.windows.filter { $0 !== window } ?? []
            window.close()
            // AppKit takes the tabs beside it out of the Dock.
            if let shown = others.first(where: { !$0.isMiniaturized && ($0.tabGroup?.selectedWindow ?? $0) === $0 }) { shown.miniaturize(nil) }
            window.delegate = delegate
        } else {
            window.orderOut(nil)
        }
    }
}

/// What changed in a hidden window, each thing once, until the window shows.
/// What leaves the page leaves this too, so it never outgrows the window.
struct KeptLayout {
    private enum Change { case node(Node), item(LayoutItem), box(Box) }
    private struct Kept {
        let order: Int
        let change: Change
    }

    private var kept: [ObjectIdentifier: Kept] = [:]
    private var count = 0

    private mutating func add(_ id: ObjectIdentifier, _ change: Change) {
        guard kept[id] == nil else { return }
        count += 1
        kept[id] = Kept(order: count, change: change)
    }

    mutating func add(_ node: Node) { add(ObjectIdentifier(node), .node(node)) }
    mutating func add(_ item: LayoutItem) { add(ObjectIdentifier(item), .item(item)) }
    @MainActor mutating func add(_ box: Box) { add(ObjectIdentifier(box), .box(box)) }

    @MainActor
    mutating func forget(_ node: Node) {
        guard !kept.isEmpty else { return }
        kept[ObjectIdentifier(node)] = nil
        if let item = node.item { kept[ObjectIdentifier(item)] = nil }
        if let view = node.view { kept[ObjectIdentifier(view)] = nil }
    }

    /// Give all of it back, in the order in which it came.
    @MainActor
    mutating func release(to host: Host) {
        for change in kept.values.sorted(by: { $0.order < $1.order }) {
            switch change.change {
            case .node(let node):
                host.dirty.append(node)
                // The layout for it is work of the turn that shows the window.
                host.recordNodeWrite(node)
            case .item(let item): host.resized.append(item)
            case .box(let box): host.opened.append(box)
            }
        }
        self = KeptLayout()
    }
}

extension Host {
    /// Where the window's changes wait, if it is hidden.
    private func hidden(_ node: Node) -> WindowHost? {
        guard ownership.hidden > 0, let owner = window(of: node), owner.isHidden else { return nil }
        return owner.sheetOwner ?? owner
    }

    /// Whether the change of this node waits until its window shows.
    func keepsLayout(of node: Node) -> Bool {
        guard let owner = hidden(node) else { return false }
        owner.kept.add(node)
        return true
    }

    /// Measure this item in the next layout, or once its window shows.
    func measureAgain(_ item: LayoutItem) {
        if ownership.hidden > 0, let view = item.view as? NSView,
           let owner = byView[ObjectIdentifier(view)].flatMap(hidden) {
            owner.kept.add(item)
        } else {
            resized.append(item)
        }
    }

    /// The scroll areas that a window has not made room for wait with it.
    func keepOpened() {
        opened.removeAll { box in
            guard let node = byView[ObjectIdentifier(box)], let owner = window(of: node) else { return true }
            if let hidden = hidden(node) { hidden.kept.add(box) }
            return !owner.isUnseen || owner.isHidden
        }
    }

    /// Hide the windows that the page hides, before the layout. Those that it shows
    /// again are laid out first, so the caller gives them to `showWindows` after that.
    func followVisibility() -> [WindowHost] {
        var showing: [WindowHost] = []
        for owner in documentWindows {
            switch ownership.follow(owner) {
            case .stay: if !owner.wantsHidden { owner.endedWaits = false }
            case .hide: hide(owner)
            case .show:
                ownership.present(owner, true)
                owner.kept.release(to: self)
                if presentingWindows { showing.append(owner) } else { awaitingPresentation.append(owner) }
            }
        }
        return showing
    }

    private func hide(_ owner: WindowHost) {
        // A gesture that waits for a row ends first, as when the window closes. Its
        // turn can change the page, so the window hides in the layout after it.
        if holdsKeys(of: owner), !owner.endedWaits {
            owner.endedWaits = true
            post { [weak self, weak owner] in
                // The page can have shown the window again, and then the gesture still waits.
                guard let self, let owner, owner.host === self, owner.wantsHidden else { return }
                endWaits(in: owner)
                sync()
            }
            return
        }
        guard owner.leaveFullScreen() else { return }
        owner.endedWaits = false
        let wasMain = ownership.lastActivated === owner, tabs = owner.tabs
        let wasOpen = !awaitingPresentation.contains { $0 === owner }
        awaitingPresentation.removeAll { $0 === owner }
        ownership.present(owner, false)
        owner.closePopovers()
        if let root = owner.root { owner.leaveHover(root) }
        if wasOpen {
            owner.leaveScreen()
            owner.leftDock()
        }
        owner.updateSurfaceTicking()
        if let next = activeWindow { bench?.follow(next) }
        if wasMain { activateNext(after: tabs) }
        sayIfNothingShows()
    }

    /// The windows have their layout, so the person can see them.
    func showWindows(_ owners: [WindowHost]) {
        for owner in owners where owner.host === self && owner.isPresented {
            open(owner)
            // A text that lost its place waited for a window.
            if !lostEdits.isEmpty { post { [weak self] in self?.sync() } }
        }
    }

    /// Say once to the author that nothing brings a hidden app back.
    private func sayIfNothingShows() {
        guard ownership.hidden == documentWindows.count, !saidNothingShows else { return }
        post { [weak self] in
            guard let self, !saidNothingShows, ownership.hidden == documentWindows.count, !OpenRequests.current.isHeard,
                  let line = Self.nothingShows(dockIcon: NSApp.activationPolicy() != .accessory, statusItem: !statusItems.all.isEmpty) else { return }
            saidNothingShows = true
            say(line)
        }
    }

    /// What the author reads when every window is hidden and nothing takes `Reopened`.
    static func nothingShows(dockIcon: Bool, statusItem: Bool) -> String? {
        if !dockIcon {
            return "Every window is hidden, and nothing takes Reopened of App.events, so opening the app again shows none. It has no Dock icon, and macOS leaves a status item out when the menu bar is full."
        }
        return statusItem ? nil : "Every window is hidden, and nothing takes Reopened of App.events, so a click on the Dock icon shows none."
    }

    /// Something that the person did asks for a window that the page hides.
    func sayHidden(_ owner: WindowHost, _ what: String) {
        let line = "The window \(Host.quote(owner.window.title)) is hidden, so \(what). Write Visible in the same turn."
        say(line)
        Observe.current?.log("notice", line)
    }

    /// The person clicked the app's icon in the Dock or opened the app again. With a
    /// window on the screen or in the Dock, macOS does what is usual.
    func reopen(_ requests: OpenRequests) -> Bool {
        guard ownership.hidden == documentWindows.count, !documentWindows.isEmpty else { return true }
        requests.addReopened()
        return false
    }

    /// Whether the input that has its turn asks for the app in front of others.
    private var turnComesForward: Bool {
        guard let event = turnEvent else { return false }
        return event.fromStatusItem || (event.windowEvent?.name == "close-request" && lifecycle.asking)
    }

    /// Something opened. What the person chose in a status item, and a question about
    /// quitting, go in front of other apps. macOS does it for all else that asks.
    func comeForward(with owner: WindowHost? = nil, asked: Bool? = nil) {
        guard asked ?? turnComesForward, let activateApp else { return }
        activateApp()
        owner?.window.orderFrontRegardless()
    }

    /// Whether what this turn opens later, such as a file panel, comes forward too.
    var comesForward: Bool { turnComesForward }
}
