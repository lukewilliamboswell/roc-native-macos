import AppKit

/// The view tree's attachment, input and layout state for one native window.
@MainActor
final class WindowHost {
    let window: NSWindow
    let probes: Probes
    let observationID = Observe.current?.nextID() ?? 0
    private(set) weak var host: Host?
    private(set) weak var root: Node?
    private var content: ContentView?
    private var attachmentConstraints: [NSLayoutConstraint] = []
    /// A spec's recorder stays with the window when the page reloads.
    var specRecording: SpecRecording?
    var hovered: [Node] = []
    /// Whether the last sync found a scroll area or list (the window then
    /// stops growing to fit its content).
    var flexible = false
    /// Whether an attribute that can move or resize a view changed since
    /// the last layout pass (`sync`).
    var relayout = false
    var loopDirty = true
    let keyFocus = KeyFocus()
    var focusSheetCount = 0
    let alerts = AlertPresentations()
    let sheets = SheetPresentations()
    weak var sheetOwner: WindowHost?
    var sheetID: UInt64?
    private(set) var popovers: [PopoverHost] = []
    var closedForPopovers = false
    var alertFocusHeld = false
    #if HOST_TEST
    var didShowNativeAlert: ((NSAlert) -> Void)?
    var showsNativeSheetsForTests = false
    #endif
    var syncChanges = SyncChanges()
    var work = WorkCounters()
    private var workBaseline = WorkCounters()
    private var pendingWork = WorkCounters()
    private var activeWork: WorkSpan?

    /// A pass takes the work since the last sync and collects its own refresh
    /// and layout. AppKit may start another pass synchronously inside it.
    final class WorkSpan {
        fileprivate var counts: WorkCounters
        fileprivate let outer: WorkSpan?

        fileprivate init(_ counts: WorkCounters, outer: WorkSpan?) {
            self.counts = counts
            self.outer = outer
        }
    }
    /// The window's page: a scroll view over the document that holds the
    /// root stack, which scrolls only when the window is smaller than its
    /// content needs (a screen too small for it).
    private(set) var page = NSScrollView()
    private(set) var document = FlippedView()

    init(_ window: NSWindow, probes: Probes = .empty) {
        self.window = window
        self.probes = probes
        window.autorecalculatesKeyViewLoop = true
    }

    /// A reload uses the same window, with the new host's root and views.
    func attach(_ host: Host, root: Node, stack: NSStackView) {
        precondition(self.host == nil)
        self.host = host
        self.root = root
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = ContentView()
        content.windowHost = self
        // The root stack fills the page's document, which fills the window
        // and grows past it only when the content needs more than the
        // window has: on a screen too small for the content, the page
        // scrolls rather than cut it off (`sync`).
        page.hasVerticalScroller = true
        page.hasHorizontalScroller = true
        page.autohidesScrollers = true
        page.drawsBackground = false
        page.translatesAutoresizingMaskIntoConstraints = false
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        page.documentView = document
        content.addSubview(page)
        let clip = page.contentView
        let fillWidth = document.widthAnchor.constraint(equalTo: clip.widthAnchor)
        let fillHeight = document.heightAnchor.constraint(equalTo: clip.heightAnchor)
        // Below the priority that holds a window's size (500, what
        // AppKit calls windowSizeStayPut), so filling never resizes the
        // window, and so below a view's resistance to compression (750):
        // what cannot shrink makes the document taller than the window,
        // and the page scrolls it.
        fillWidth.priority = .init(490)
        fillHeight.priority = .init(490)
        attachmentConstraints = [
            page.topAnchor.constraint(equalTo: content.topAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            fillWidth, fillHeight,
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ]
        if sheetOwner == nil {
            attachmentConstraints.append(document.widthAnchor.constraint(greaterThanOrEqualToConstant: 320))
        }
        NSLayoutConstraint.activate(attachmentConstraints)
        window.contentView = content
        self.content = content
    }

    func detach() {
        retirePopovers()
        content?.windowHost = nil
        NSLayoutConstraint.deactivate(attachmentConstraints)
        attachmentConstraints.removeAll()
        setFocus(nil)
        keyFocus.reset()
        focusSheetCount = 0
        alertFocusHeld = false
        loopDirty = true
        root?.view?.removeFromSuperview()
        work.viewRemove += work.liveViews
        content = nil
        hovered.removeAll()
        flexible = false
        relayout = false
        syncChanges = SyncChanges()
        host = nil
        root = nil
        page = NSScrollView()
        document = FlippedView()
    }

    func forgetHover(_ node: Node) {
        if !hovered.isEmpty { hovered.removeAll { $0 === node } }
    }

    /// The most content the window may show: its screen's visible frame
    /// (less the menu bar and the Dock) less the title bar. A spec's window
    /// is on a virtual screen instead (`SpecScreen`), so the same steps size
    /// the window the same way on any display.
    func windowRoom() -> NSSize {
        let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if let sheetOwner { return sheetOwner.windowRoom() }
        if Settings.current.screen == .virtual { return SpecScreen.room }
        guard let screen = window.screen else { return unbounded }
        return window.contentRect(forFrameRect: screen.visibleFrame).size
    }

    /// Size the window again for the room it has now: after it moves to
    /// another screen, or a screen's arrangement or resolution changes.
    func refit() {
        relayout = true
        for entry in sheets.ordered { entry.content.relayout = true }
        guard let host else { return }
        let standalone = host.observation?.isInCurrentRunLoop != true && Observe.current != nil
        let previous = standalone ? host.observeTick(self) : nil
        defer { if standalone { host.endTick(previous) } }
        host.sync()
    }

    func takeSyncChanges() -> SyncChanges {
        let changes = syncChanges
        syncChanges = SyncChanges()
        return changes
    }

    private func collectWork() {
        let delta = WorkCounters.delta(from: workBaseline, to: work)
        workBaseline = work
        if let activeWork {
            activeWork.counts.add(delta)
        } else {
            pendingWork.add(delta)
        }
    }

    func beginSyncWork() -> WorkSpan {
        collectWork()
        let span = WorkSpan(pendingWork, outer: activeWork)
        pendingWork = WorkCounters()
        activeWork = span
        return span
    }

    /// An engine call inside a sync opens its own span before applying any
    /// commands. A turn that defers layout leaves its work for the next sync.
    func suspendSyncWork() -> WorkSpan? {
        guard let activeWork else { return nil }
        collectWork()
        self.activeWork = nil
        return activeWork
    }

    func resumeSyncWork(_ span: WorkSpan) {
        collectWork()
        activeWork = span
    }

    func shown() {
        guard let host, host.bench != nil, let content = window.contentView else { return }
        let previous = host.observeTick(self, activity: .show)
        let started = HostClock.now()
        content.layoutSubtreeIfNeeded()
        let display = displayForBench()
        let layout = HostClock.elapsed(from: started, to: display.start)
        host.observation?.syncNs += Int64(layout)
        host.observation?.layoutNs += Int64(layout)
        host.endTick(previous)
        probes.report(at: display.end) { $0.windowShown(layout: layout, display: display.duration, at: $1) }
    }

    /// Bench forces a display, changing the workload. The capture and HUD
    /// use the same interval.
    func displayForBench() -> (start: UInt64, end: UInt64, duration: UInt64, drawing: Bool) {
        let drawing = window.viewsNeedDisplay
        work.displayForced += 1
        let tick = host?.observation
        let start = HostClock.now()
        window.displayIfNeeded()
        let end = HostClock.now()
        let duration = HostClock.elapsed(from: start, to: end)
        tick?.forcedDisplayNs += Int64(duration)
        return (start, end, duration, drawing)
    }

    func sync(_ pass: (tick: ObserveTick?, changes: SyncChanges, work: WorkSpan,
                       started: Int64, arrange: Int64)? = nil) {
        let full = relayout && root != nil && content != nil
        let layoutStart = full ? pass?.tick?.session.now() : nil
        if relayout { measure() }
        syncFocus()
        syncPopovers(measure: full)
        if let pass {
            let (tick, changes, span, started, arrange) = pass
            let end = tick?.session.now() ?? Int64(HostClock.now())
            let layout = layoutStart.map { end - $0 } ?? 0
            tick?.layoutNs += layout
            collectWork()
            activeWork = span.outer
            let id = tick?.recordSync(window: observationID, start: started, end: end, turns: changes.turns,
                                      bytes: changes.bytes, changed: changes.changed, structure: changes.structure,
                                      removed: changes.removed, full: full, mount: changes.mount, arrange: arrange,
                                      layout: layout, paths: changes.paths.joined(separator: "\n"), work: span.counts)
            WorkSentry.current?.report(id: id, changes: changes, duration: end - started, work: span.counts)
        }
        probes.report { $0.layoutEnded(measured: full, at: $1) }
    }

    func measure() {
        guard let root, let host else { return }
        relayout = false
        var unsettled: [Box] = []
        let flexibleNow = layoutPass(root, host, &unsettled)
        if let content {
            work.layoutPass += 1
            // Twice: the first pass gives flows and wrapping labels their
            // widths, and with them their heights (`Flow`, `Label`).
            content.layoutSubtreeIfNeeded()
            content.layoutSubtreeIfNeeded()
            // What the content needs, measured on the page's document
            // alone; the window gives it that, within the room its screen
            // has, and the page scrolls what does not fit.
            work.fittingSize += 1
            let fit = document.fittingSize
            let current = content.frame.size
            let room = windowRoom()
            let height = sheetOwner == nil && flexibleNow && flexible ? max(fit.height, current.height) : fit.height
            let width = sheetOwner == nil ? max(fit.width, window.contentLayoutRect.width) : fit.width
            let size = NSSize(width: min(width, room.width), height: min(height, room.height))
            window.contentMinSize = NSSize(width: min(fit.width, room.width), height: min(fit.height, room.height))
            if size != current {
                work.windowResize += 1
                window.setContentSize(size)
            }
        }
        // The window now has room for each new scroll area's opening sizes.
        var settledOpeningWidth = false
        for box in unsettled {
            box.settled = true
            let preferences = host.constraints[ObjectIdentifier(box)]
            preferences?["opening-height"]?.priority = .init(49)
            if let opening = preferences?["opening-width"] {
                opening.priority = .init(49)
                settledOpeningWidth = true
            }
        }
        if settledOpeningWidth {
            // The opening preference sizes the window but must not set the
            // minimum width AppKit enforces during a user resize.
            work.fittingSize += 1
            let width = min(document.fittingSize.width, windowRoom().width)
            window.contentMinSize = NSSize(width: width, height: window.contentMinSize.height)
        }
        flexible = flexibleNow
    }

    func popover(_ node: Node) -> PopoverHost? { popovers.first { $0.node === node } }

    func mountPopover(_ node: Node) {
        guard node.popoverPresented, popover(node) == nil, !closedForPopovers, let host else { return }
        popovers.append(PopoverHost(node) { [weak host] popover, dismissalID in
            guard let host, host.canTurn(), let listener = node.listeners["dismiss"],
                  let id = host.route(node) else { return false }
            let queued = host.turnQueue.applying
            host.send(id, listener.handler, [], popoverDismissalID: dismissalID)
            if queued {
                host.post { [weak host, weak popover] in
                    // Some direct turns leave ordinary callbacks for the next send.
                    host?.drain()
                    popover?.answerDismissal(dismissalID)
                }
            } else {
                popover.answerDismissal(dismissalID)
            }
            return true
        })
    }

    func forgetPopover(_ node: Node) {
        guard let index = popovers.firstIndex(where: { $0.node === node }) else { return }
        popovers.remove(at: index).retire()
    }

    func retirePopovers() {
        let retiring = popovers.reversed()
        popovers.removeAll()
        for popover in retiring { popover.retire() }
    }

    private func syncPopovers(measure: Bool) {
        guard !popovers.isEmpty, let host, !host.turnQueue.retired else { return }
        // Reconcile outer popovers before nested anchors get their windows.
        func depth(_ node: Node) -> Int {
            var depth = 0
            var parent = node.parent
            while let next = parent { depth += 1; parent = next.parent }
            return depth
        }
        for popover in popovers.sorted(by: { depth($0.node) < depth($1.node) }) {
            let node = popover.node
            guard node.popoverPresented else { forgetPopover(node); continue }
            let content = node.popoverContent
            popover.sync(anchor: node.popoverAnchor.flatMap(host.shownView), content: content.flatMap(host.shownView),
                         owner: self, driven: host.specSteps != nil, measure: measure) {
                guard let content else { return }
                var unsettled: [Box] = []
                _ = layoutPass(content, host, &unsettled)
            }
        }
    }

    /// Whether `n` holds a scroll area or list outside any other one. A
    /// vertical stack that does, and whose distribution is `gravity`, fills
    /// its height (`.fill`), so the scroll area, which hugs least, takes the
    /// slack; so does a stack with a child that fills along it. Any other
    /// keeps its children at their natural sizes (`.gravityAreas`).
    private func layoutPass(_ n: Node, _ host: Host, _ unsettled: inout [Box], insideScroll: Bool = false) -> Bool {
        let box = n.view as? Box
        if let box, !box.settled {
            unsettled.append(box)
            if let scroll = box as? ScrollBox { host.setScrollOpeningWidth(scroll, n) }
        }
        if n.name == "ui-popover" {
            return n.popoverAnchor.map { layoutPass($0, host, &unsettled, insideScroll: insideScroll) } ?? false
        }
        // A scroll area's descendants can have opening preferences too.
        // A list's rows realize on demand and do not enter this layout pass.
        if box != nil, !(box is ScrollBox) { return true }
        let inside = insideScroll || box != nil
        var any = box != nil || n.view is SplitBox
        for child in n.children where child.layoutName != nil && child.name != "ui-sheet" {
            if layoutPass(child, host, &unsettled, insideScroll: inside) { any = true }
        }
        if !inside, let stack = n.view as? NSStackView, (n.attrs["distribution"] ?? "gravity") == "gravity" {
            // A child that fills along the stack (a spacer, or a `fill`
            // width in a horizontal stack, height in a vertical one) takes
            // the stack's spare room: the stack fills (`.fill`) and the
            // child, which hugs least, grows.
            let along = stack.orientation == .vertical ? "height" : "width"
            let grows = n.children.compactMap(host.shownNode).contains { $0.name == "ui-spacer" || ($0.attrs[along] ?? "auto").hasPrefix("fill") }
            let distribution: NSStackView.Distribution = grows || (any && stack.orientation == .vertical) ? .fill : .gravityAreas
            if stack.distribution != distribution { stack.distribution = distribution }
        }
        return any
    }
}
