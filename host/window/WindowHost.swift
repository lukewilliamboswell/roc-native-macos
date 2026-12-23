import AppKit
import HostCore
import HostDrawing
import HostObserve
import Synchronization

/// The view tree's attachment, input and layout state for one native window.
@MainActor
final class WindowHost {
    private static var nextID: UInt64 = 1
    let windowID: UInt64
    let generation: UInt64
    let window: NSWindow
    var declarationNode: Node? {
        guard let root else { return nil }
        return root.name == "ui-window" ? root : root.children.first { $0.name == "ui-window" }
    }
    let probes: Probes
    let observationID = Observe.current?.nextID() ?? 0
    private(set) weak var host: Host?
    private(set) weak var root: Node?
    private var content: ContentView?
    private var pageTop: NSLayoutConstraint?
    private var effectView: NSVisualEffectView?
    private var appearanceSize: NSSize?
    private var attachmentConstraints: [NSLayoutConstraint] = []
    private var bottomConstraints: [NSLayoutConstraint] = []
    private var fittingEdges: [NSLayoutConstraint] = []
    private var presentationEdges: [NSLayoutConstraint] = []
    private(set) weak var statusBar: Node?
    var hovered: [Node] = []
    /// Whether the last sync found a scroll area or list (the window then
    /// stops growing to fit its content).
    var flexible = false
    /// Whether an attribute that can move or resize a view changed since
    /// the last layout pass (`sync`).
    var relayout = false
    var loopDirty = true
    let keyFocus = KeyFocus()
    var responderShortcut: ResponderShortcut?
    /// The keys that wait behind a gesture here.
    var keptKeys = 0
    /// Where the focus was before a later click moved it.
    var focusBeforeKeys: KeptFocus?
    /// The window that an earlier one of them opened.
    weak var keysGoTo: NSWindow?
    var focusSheetCount = 0
    let alerts = AlertPresentations()
    let sheets = SheetPresentations()
    lazy var toolbar = ToolbarDelegate(owner: self)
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
    /// The size requests in `work` that no update has taken yet.
    var sizeRequests = SizeRequests()
    private static var activeFrameNames: Set<String> = []
    private let frameStorage: LocalStorage?
    private var frameName: String?
    private weak var frameDeclaration: Node?
    private var frameNeedsRestore = false
    private var settingFrame = false
    private(set) var restoredFromSavedFrame = false
    private var restoredFit: NSSize?
    private var windowAttributes: [String: String]?
    private(set) var declaration: WindowDeclaration?
    private var startupApplied = false
    private var reloadSize: NSSize?
    private var startupUsesExplicitSize = false
    private var frameLimits: WindowFrame?
    private var plainTitle: String?
    private var plainStyle: NSWindow.StyleMask?
    private var plainCollectionBehavior: NSWindow.CollectionBehavior?
    private var presentation = WindowPresentation()
    // Save the page size because changing the title bar while presented can
    // change how much of the outer frame the page occupies.
    private var specNormalFrame: (topLeft: NSPoint, usable: NSSize)?
    var state: WindowState { presentation.state }
    var appearance: WindowAppearance { declaration?.appearance ?? WindowAppearance() }
    var rootPadding: String { state == .fullScreen || appearance.titleBar == .overContent ? "0 0 0 0" : "20 20 20 20" }
    var startsMinimized: Bool { declaration?.state == .minimized }
    private var canZoom: Bool {
        declaration?.resizable != false && (declaration == nil || startupUsesExplicitSize || restoredFromSavedFrame || flexible)
    }
    var hasWindowDeclaration: Bool { declaration != nil }
    var hasAttachedSheet: Bool {
        window.attachedSheet != nil || drivenSheet != nil || drivenAlert != nil || focusSheetCount != 0
    }
    private var workBaseline = WorkCounters()
    private var pendingWork = WorkCounters()
    /// What was drawn since the last row of idle work.
    private var drawing = WorkCounters()
    private var pendingSizeRequests = SizeRequests()
    private var activeWork: WorkSpan?

    /// A pass takes the work since the last sync and collects its own refresh
    /// and layout. AppKit may start another pass synchronously inside it.
    final class WorkSpan {
        fileprivate var counts: WorkCounters
        fileprivate(set) var sizeRequests: SizeRequests
        fileprivate(set) var changes: SyncChanges
        fileprivate let outer: WorkSpan?

        fileprivate init(_ counts: WorkCounters, _ sizeRequests: SizeRequests, _ changes: SyncChanges, outer: WorkSpan?) {
            self.counts = counts
            self.sizeRequests = sizeRequests
            self.changes = changes
            self.outer = outer
        }
    }
    /// The window's page: a scroll view over the document that holds the
    /// root stack, which scrolls only when the window is smaller than its
    /// content needs (a screen too small for it).
    private(set) var page = NSScrollView()
    private(set) var document = FlippedView()

    init(_ window: NSWindow, probes: Probes = .empty, frameStorage: LocalStorage? = nil) {
        self.frameStorage = frameStorage ?? (Settings.current.storage == .standard ? nil : LocalStorage.current)
        windowID = Self.nextID
        generation = Self.nextID
        Self.nextID += 1
        self.window = window
        self.probes = probes
        window.isRestorable = false
        window.autorecalculatesKeyViewLoop = true
    }

    /// A reload uses the same window, with the new host's root and views.
    func attach(_ host: Host, root: Node, stack: NSStackView) {
        precondition(self.host == nil)
        self.host = host
        (window as? HostWindow)?.windowHost = self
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
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor),
            fillWidth, fillHeight,
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
        ]
        fittingEdges = [
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ]
        let trailing = stack.trailingAnchor.constraint(equalTo: document.trailingAnchor)
        let bottom = stack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        // Fixed-size app content can leave blank space in a presented window.
        // Give the window's own size priority over stretching the stack.
        trailing.priority = .init(499)
        bottom.priority = .init(499)
        presentationEdges = [trailing, bottom,
            stack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor),
        ]
        if sheetOwner == nil {
            attachmentConstraints.append(document.widthAnchor.constraint(greaterThanOrEqualToConstant: 320))
        }
        bottomConstraints = [page.bottomAnchor.constraint(equalTo: content.bottomAnchor)]
        let edges = presentation.canFit ? fittingEdges : presentationEdges
        NSLayoutConstraint.activate(attachmentConstraints + bottomConstraints + edges)
        window.contentView = content
        self.content = content
        updatePageTop()
        updateMaterial(appearance.material)
    }

    /// A wrapper is the sole visible root. The engine's conditional sites
    /// can place empty text anchors beside it.
    func configure(_ children: [Node]) {
        let wrapper = children.first { $0.name == "ui-window" }
        if let wrapper {
            guard wrapper.children.filter({ $0.name == "ui-status-bar" }).count <= 1 else {
                fatal("Ui.window status_bar allows only one bar per window")
            }
            for child in children where child !== wrapper {
                if child.name == "ui-window", let name = wrapper.attrs["frame-name"], !name.isEmpty,
                   child.attrs["frame-name"] == name {
                    Self.duplicateFrameName(name)
                }
                switch child.kind {
                case .comment: continue
                case .text where child.text.isEmpty: continue
                default: fatal("Ui.window must be the outermost element")
                }
            }
        }
        if wrapper !== frameDeclaration || (wrapper == nil && frameName != nil) {
            detachFrameName()
            frameDeclaration = wrapper
            if let name = wrapper?.attrs["frame-name"] {
                guard !name.isEmpty else { fatal("Ui.window: frame name must not be empty") }
                guard !name.utf8.contains(0) else { fatal("Ui.window: frame name must not contain NUL") }
                guard Self.activeFrameNames.insert(name).inserted else {
                    Self.duplicateFrameName(name)
                }
                frameName = name
                frameNeedsRestore = true
                relayout = true
            }
        }
        guard wrapper?.attrs != windowAttributes else { return }
        windowAttributes = wrapper?.attrs
        let previousAppearance = appearance
        let previousSize = usableContentSize
        guard let attrs = windowAttributes else {
            declaration = nil
            frameLimits = nil
            if let plainTitle, let plainStyle {
                window.title = plainTitle
                window.subtitle = ""
                window.styleMask = plainStyle
                window.contentMaxSize = WindowFrame.unbounded
            }
            if let plainCollectionBehavior { window.collectionBehavior = plainCollectionBehavior }
            applyAppearance(from: previousAppearance, previousSize: previousSize)
            relayout = true
            return
        }
        if plainTitle == nil {
            plainTitle = window.title
            plainStyle = window.styleMask
            plainCollectionBehavior = window.collectionBehavior
        }
        let next = WindowDeclaration(attrs)
        if !presentation.startupApplied, next.state == .fullScreen, !next.resizable {
            fatal("a FixedSize window cannot open in FullScreen")
        }
        let previous = declaration
        declaration = next
        if window.title != next.title { window.title = next.title }
        if window.subtitle != next.subtitle { window.subtitle = next.subtitle }
        if previous?.resizable != next.resizable {
            if next.resizable { window.styleMask.insert(.resizable) }
            else { window.styleMask.remove(.resizable) }
            var behavior = window.collectionBehavior
            behavior.subtract([.fullScreenPrimary, .fullScreenAuxiliary, .fullScreenNone])
            behavior.insert(next.resizable ? .fullScreenPrimary : .fullScreenNone)
            window.collectionBehavior = behavior
        }
        applyAppearance(from: previousAppearance, previousSize: previousSize)
        if previous?.minimum != next.minimum || previous?.maximum != next.maximum || previous?.resizable != next.resizable {
            relayout = true
        }
    }

    private func applyAppearance(from previous: WindowAppearance, previousSize: NSSize) {
        let next = appearance
        if next.scheme != previous.scheme {
            let name = next.scheme.appearanceName(overriddenBy: Settings.current.appearance)
            window.appearance = name.flatMap { NSAppearance(named: $0) }
            for entry in sheets.ordered { entry.content.window.appearance = window.appearance }
        }
        if next.material != previous.material { updateMaterial(next.material) }
        if next.titleBar != previous.titleBar {
            if presentation.canFit, appearanceSize == nil { appearanceSize = previousSize }
            pageTop?.isActive = false
            updateNativeTitleBar()
            updatePageTop()
            _ = updateRootPadding()
            relayout = true
        }
    }

    private func updateMaterial(_ material: WindowMaterial?) {
        guard let material else {
            effectView?.removeFromSuperview()
            effectView = nil
            return
        }
        if let effectView {
            effectView.material = material.native
            return
        }
        guard let content else { return }
        let effectView = NSVisualEffectView()
        effectView.material = material.native
        effectView.blendingMode = .behindWindow
        effectView.state = .followsWindowActiveState
        effectView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(effectView, positioned: .below, relativeTo: page)
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: content.topAnchor),
            effectView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            effectView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        self.effectView = effectView
    }

    private func updateNativeTitleBar() {
        // AppKit owns the style mask during a native full-screen transition.
        guard !presentation.fullScreenTransitionInFlight, !window.styleMask.contains(.fullScreen) else { return }
        let extendsToTop = appearance.titleBar != .standard
        let wasSettingFrame = settingFrame
        settingFrame = true
        if window.styleMask.contains(.fullSizeContentView) != extendsToTop {
            if extendsToTop { window.styleMask.insert(.fullSizeContentView) }
            else { window.styleMask.remove(.fullSizeContentView) }
        }
        if window.titlebarAppearsTransparent != extendsToTop { window.titlebarAppearsTransparent = extendsToTop }
        settingFrame = wasSettingFrame
    }

    private func updatePageTop() {
        guard let content else { return }
        pageTop?.isActive = false
        // With OverContent, the page and its scroll clip both reach the top.
        let overlaps = appearance.titleBar == .overContent
        page.automaticallyAdjustsContentInsets = !overlaps
        if overlaps { page.contentInsets = NSEdgeInsets() }
        let guide = appearance.titleBar == .transparent ? window.contentLayoutGuide as? NSLayoutGuide : nil
        let top = page.topAnchor.constraint(equalTo: guide?.topAnchor ?? content.topAnchor)
        top.isActive = true
        pageTop = top
    }

    /// Update the bar's layout. Host.forget removes the old native view
    /// and keeps its token field editor attached through an AppKit callback.
    func setStatusBar(_ node: Node?) {
        guard statusBar !== node, let content else { return }
        NSLayoutConstraint.deactivate(bottomConstraints)
        statusBar = node
        if let bar = node?.view {
            content.addSubview(bar)
            bottomConstraints = [
                page.bottomAnchor.constraint(equalTo: bar.topAnchor),
                bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ]
        } else {
            bottomConstraints = [page.bottomAnchor.constraint(equalTo: content.bottomAnchor)]
        }
        NSLayoutConstraint.activate(bottomConstraints)
        relayout = true
    }

    func resizeForSpec(_ requested: NSSize) {
        guard presentation.canFit else { return }
        let room = windowRoom()
        let size = frameLimits?.clamp(requested)
            ?? NSSize(width: min(requested.width, room.width), height: min(requested.height, room.height))
        if declaration?.resizable != false { setWindowSize(nativeSize(size)) }
        window.contentView?.layoutSubtreeIfNeeded()
        recordMovedOrResizedFrame()
    }

    func moveForSpec(_ offset: NSPoint) {
        guard presentation.canFit else { return }
        let screen = SpecScreen.frame(for: window)
        let requested = NSPoint(x: screen.minX + offset.x, y: screen.maxY - offset.y)
        window.setFrameTopLeftPoint(requested)
        recordMovedOrResizedFrame()
    }

    private static func duplicateFrameName(_ name: String) -> Never {
        fatal("Ui.window: frame name \(Host.quote(name)) is already in use")
    }

    func detachFrameName() {
        if let frameName {
            if frameStorage == nil { _ = window.setFrameAutosaveName("") }
            Self.activeFrameNames.remove(frameName)
        }
        frameName = nil
        frameDeclaration = nil
        frameNeedsRestore = false
        restoredFromSavedFrame = false
        restoredFit = nil
    }

    func recordMovedOrResizedFrame() {
        guard let frameStorage, let frameName, !frameNeedsRestore, !settingFrame, presentation.canFit else { return }
        frameStorage.set(LocalStorage.windowFramePrefix + frameName, window.frameDescriptor)
    }

    private func restoreFrame() -> NSRect? {
        guard frameNeedsRestore, let frameName, presentation.canFit else { return nil }
        frameNeedsRestore = false
        // The previous page's limits must not affect the saved frame before
        // the new page measures and clamps it.
        frameLimits = nil
        window.contentMinSize = .zero
        window.contentMaxSize = WindowFrame.unbounded
        if let frameStorage {
            if let descriptor = frameStorage.get(LocalStorage.windowFramePrefix + frameName),
               let saved = WindowFrame.savedRect(descriptor) {
                window.setFrame(from: descriptor)
                restoredFromSavedFrame = true
                return saved
            }
        } else {
            restoredFromSavedFrame = window.setFrameUsingName(frameName)
            _ = window.setFrameAutosaveName(frameName)
            if restoredFromSavedFrame { return window.frame }
        }
        return nil
    }

    func userResizeFrame(_ size: NSSize) -> NSSize {
        guard presentation.canFit, let frameLimits else { return size }
        let frame = NSRect(origin: .zero, size: size)
        let content = frameLimits.clamp(usableSize(window.contentRect(forFrameRect: frame).size))
        return window.frameRect(forContentRect: NSRect(origin: .zero, size: nativeSize(content))).size
    }

    private func setWindowSize(_ size: NSSize) {
        if size != content?.frame.size {
            work.windowResize += 1
            window.setContentSize(size)
        }
    }

    private var titleBarHeight: CGFloat {
        guard appearance.titleBar == .transparent, let content else { return 0 }
        return appearance.titleBar.contentInset(content.frame.height, layoutHeight: window.contentLayoutRect.height)
    }

    var usableContentSize: NSSize { usableSize(content?.frame.size ?? .zero) }

    private func usableSize(_ native: NSSize) -> NSSize {
        NSSize(width: native.width, height: max(0, native.height - titleBarHeight))
    }

    private func nativeSize(_ usable: NSSize) -> NSSize {
        NSSize(width: usable.width, height: usable.height + titleBarHeight)
    }

    private func openingScreen(for position: WindowDeclaration.Position) -> (NSPoint, NSRect)? {
        guard case let .at(offset) = position else { return nil }
        let frames: [NSRect]
        let visible: [NSRect]
        if simulatesPresentation {
            frames = [SpecScreen.frame(for: window)]
            visible = frames
        } else {
            let screens = NSScreen.screens
            frames = screens.map(\.frame)
            visible = screens.map(\.visibleFrame)
        }
        guard let primary = frames.first else { return nil }
        let requested = NSPoint(x: primary.minX + offset.x, y: primary.maxY - offset.y)
        guard let index = WindowFrame.nearestScreen(to: requested, frames: frames) else { return nil }
        return (requested, visible[index])
    }

    private func measureWindow(_ declaration: WindowDeclaration, fit: NSSize, current: NSSize, flexible: Bool) {
        let originalFrame = window.frame
        settingFrame = true
        defer {
            settingFrame = false
            if window.frame != originalFrame { recordMovedOrResizedFrame() }
        }
        let savedFrame = restoreFrame()
        let reloaded = reloadSize
        reloadSize = nil
        let opening = !startupApplied && reloaded == nil && savedFrame == nil
        if opening || (!startupApplied && savedFrame != nil) { startupUsesExplicitSize = declaration.size != nil }
        startupApplied = true
        let screen = opening ? openingScreen(for: declaration.position) : nil
        let restoredScreen: NSRect?
        if let savedFrame {
            if simulatesPresentation {
                restoredScreen = SpecScreen.frame(for: window)
            } else {
                let frames = NSScreen.screens.map(\.visibleFrame)
                let center = NSPoint(x: savedFrame.midX, y: savedFrame.midY)
                restoredScreen = WindowFrame.nearestScreen(to: center, frames: frames).map { frames[$0] }
            }
        } else {
            restoredScreen = nil
            if presentation.canFit, restoredFit != fit { restoredFit = nil }
        }
        let room = (restoredScreen ?? screen?.1).map { usableSize(window.contentRect(forFrameRect: $0).size) } ?? windowRoom()
        let limits = WindowFrame(fit: fit, minimum: declaration.minimum, maximum: declaration.maximum, room: room)
        frameLimits = limits
        let target = savedFrame.map { limits.clamp(usableSize(window.contentRect(forFrameRect: $0).size)) }
            ?? reloaded.map(limits.clamp)
            ?? limits.sync(fit: fit, current: current, opening: opening ? declaration.size : nil,
                           keepCurrent: !opening && (startupUsesExplicitSize || flexible || restoredFit != nil))
        updateNativeLimits(limits)
        if presentation.canFit { setWindowSize(nativeSize(target)) }
        if let savedFrame {
            let position = NSPoint(x: savedFrame.minX, y: savedFrame.maxY)
            window.setFrameTopLeftPoint(restoredScreen.map {
                WindowFrame.clampTopLeft(position, frame: window.frame.size, visible: $0)
            } ?? position)
            // Wrapping content may have a different fit at the restored width.
            content?.layoutSubtreeIfNeeded()
            restoredFit = fittingContentSize()
        } else if opening {
            switch declaration.position {
            case .system:
                if host?.isMultiWindow == true {
                    host?.placeDocument(self)
                } else if !simulatesPresentation {
                    _ = window.cascadeTopLeft(from: .zero)
                }
            case .centered: window.center()
            case .at:
                if let (requested, visible) = screen {
                    window.setFrameTopLeftPoint(WindowFrame.clampTopLeft(requested, frame: window.frame.size, visible: visible))
                }
            }
        }
    }

    private func updateNativeLimits(_ limits: WindowFrame) {
        // Widen first if an axis moves above the former upper limit.
        // Lower the minimum before tightening its corresponding maximum.
        let previous = window.contentMaxSize
        let current = content?.frame.size ?? .zero
        let limit = nativeSize(limits.maximum)
        let maximum = presentation.canFit ? limit : NSSize(
            width: max(limit.width, current.width), height: max(limit.height, current.height))
        let widened = NSSize(width: max(previous.width, maximum.width), height: max(previous.height, maximum.height))
        if previous != widened { window.contentMaxSize = widened }
        let minimum = nativeSize(limits.minimum)
        if window.contentMinSize != minimum { window.contentMinSize = minimum }
        if widened != maximum { window.contentMaxSize = maximum }
    }

    func toolbarGeometryChanged(previousSize: NSSize) {
        if presentation.canFit, appearanceSize == nil { appearanceSize = previousSize }
        invalidateRoom()
    }

    private func invalidateRoom() {
        relayout = true
        // Each open sheet uses its parent's room as its own upper bound.
        for entry in sheets.ordered { entry.content.relayout = true }
    }

    func close(retiringWorkIn steps: SpecSteps?) {
        // Its views count here until the last of them is gone.
        LayoutCounts.charging(self) {
            detach()
            work.windowClose += 1
            Observe.current?.recordClose(window: observationID)
            window.close()
        }
        steps?.retiredWork.add(work)
    }

    func detach() {
        host?.recordIdleWork(of: self)
        detachFrameName()
        // A new page can declare a window after the old page used a plain root.
        // Keep the old content size through the new page's first measurement.
        reloadSize = usableContentSize
        toolbar.detach()
        presentation.resetReport()
        retirePopovers()
        content?.windowHost = nil
        pageTop?.isActive = false
        pageTop = nil
        effectView?.removeFromSuperview()
        effectView = nil
        appearanceSize = nil
        NSLayoutConstraint.deactivate(attachmentConstraints + bottomConstraints + fittingEdges + presentationEdges)
        attachmentConstraints.removeAll()
        bottomConstraints.removeAll()
        fittingEdges.removeAll()
        presentationEdges.removeAll()
        statusBar?.view?.removeFromSuperview()
        statusBar = nil
        responderShortcut = nil
        (window as? HostWindow)?.windowHost = nil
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
        if let sheetOwner {
            let room = sheetOwner.windowRoom()
            guard room != WindowFrame.unbounded, window.toolbar?.isVisible == true else { return room }
            // Keep the owner's limit on the sheet's frame, including its toolbar.
            let plainFrame = NSWindow.frameRect(forContentRect: NSRect(origin: .zero, size: room),
                                                styleMask: window.styleMask)
            return usableSize(window.contentRect(forFrameRect: plainFrame).size)
        }
        if simulatesPresentation {
            if appearance.titleBar == .standard, window.toolbar == nil { return SpecScreen.room }
            return usableSize(window.contentRect(forFrameRect: SpecScreen.frame(for: window)).size)
        }
        guard let screen = window.screen else { return WindowFrame.unbounded }
        return usableSize(window.contentRect(forFrameRect: screen.visibleFrame).size)
    }

    /// Size the window again for the room it has now: after it moves to
    /// another screen, or a screen's arrangement or resolution changes.
    func refit() {
        invalidateRoom()
        guard let host else { return }
        let standalone = host.observation?.isInCurrentRunLoop != true && Observe.current != nil
        let previous = standalone ? host.observeTick(self) : nil
        defer { if standalone { host.endTick(previous) } }
        host.sync()
        sizePresentedSpecWindow()
    }

    /// Count `node` as changed in the running update, or in the next one.
    /// A list builds its rows during layout, after the update took the
    /// changes of its turns, and pays for them in the same update.
    func recordWrite(_ node: Node) {
        if let activeWork { activeWork.changes.write(node) } else { syncChanges.write(node) }
    }

    func takeSyncChanges() -> SyncChanges {
        let changes = syncChanges
        syncChanges = SyncChanges()
        return changes
    }

    /// Move the work done since the last call into this window's running
    /// update, or keep it for the next one.
    func collectWork() {
        let delta = WorkCounters.delta(from: workBaseline, to: work)
        workBaseline = work
        if let activeWork {
            activeWork.counts.add(delta)
            activeWork.sizeRequests.add(sizeRequests.take())
        } else {
            pendingWork.add(delta)
            pendingSizeRequests.add(sizeRequests.take())
        }
    }

    /// AppKit's layout work since the last turn or update ended, such as
    /// each frame of a live resize. No change caused it, so the next update
    /// is not charged for it. Work kept from a turn that deferred its layout
    /// stays for that update.
    func takeIdleWork() -> (work: WorkCounters, sizes: SizeRequests) {
        let kept = pendingWork, keptSizes = pendingSizeRequests.take()
        collectWork()
        var idle = drawing
        drawing = WorkCounters()
        for op in WorkBudget.layout {
            idle[op] = pendingWork[op] - kept[op]
            pendingWork[op] = kept[op]
        }
        let sizes = pendingSizeRequests
        pendingSizeRequests = keptSizes
        return (idle, sizes)
    }

    /// Add work that belongs to no update, now or later.
    func addWorkOutsideUpdates(_ extra: WorkCounters) {
        work.add(extra)
        workBaseline.add(extra)
    }

    /// AppKit draws when it chooses to, so the text it draws is the work of
    /// no update, even if one is running.
    func countDrawing(_ units: Int) {
        var drawn = WorkCounters()
        drawn.textDraw = Int64(units)
        addWorkOutsideUpdates(drawn)
        drawing.add(drawn)
    }

    /// It belongs to no update, but to the step of a spec that made the view
    /// draw, because the next step waits for it.
    func countDecode() {
        work.pictureDecode += 1
        workBaseline.pictureDecode += 1
        drawing.pictureDecode += 1
    }

    /// The views in the window, with its toolbar's items.
    var heldViews: Int64 { work.liveViews + Int64(toolbar.itemCount) }

    func beginSyncWork() -> WorkSpan {
        collectWork()
        let span = WorkSpan(pendingWork, pendingSizeRequests.take(), takeSyncChanges(), outer: activeWork)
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

    /// Close this layout pass before recording its counts. If AppKit
    /// started it inside another pass, resume the enclosing span.
    func endSyncWork(_ span: WorkSpan) -> WorkCounters {
        collectWork()
        activeWork = span.outer
        return span.counts
    }

    func resumeSyncWork(_ span: WorkSpan) {
        collectWork()
        activeWork = span
    }

    func shown() {
        applyStartupState()
        updateSurfaceTicking()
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

    private var simulatesPresentation: Bool {
        Settings.current.screen == .virtual || host?.specSteps != nil
    }

    func applyStartupState() {
        if let requested = presentation.takeStartup(declaration?.state ?? .normal) {
            if simulatesPresentation {
                setSpecWindowState(requested)
            } else {
                switch requested {
                case .normal: break
                case .minimized: window.miniaturize(nil)
                case .zoomed: if !presentation.zoomed { window.zoom(nil) }
                case .fullScreen:
                    fullScreenWillChange()
                    window.toggleFullScreen(nil)
                }
                // AppKit completes a move to the Dock in its did callback.
                if requested == .minimized && !presentation.minimized { return }
            }
        }
        reportWindowState()
    }

    /// In a spec the frame and presentation change without entering a Space or the Dock.
    func setSpecWindowState(_ requested: WindowState) {
        let couldFit = presentation.canFit
        // A content change can remove the last flexible child while zoomed.
        // Check eligibility only when starting a new zoom.
        let zoomed = requested == .zoomed && (presentation.zoomed || canZoom)
        let fillsRoom = requested == .fullScreen || zoomed
        if fillsRoom && specNormalFrame == nil {
            let frame = window.frame
            specNormalFrame = (NSPoint(x: frame.minX, y: frame.maxY), usableContentSize)
        }
        presentation.minimized = requested == .minimized
        presentation.zoomed = zoomed
        presentation.finishFullScreen(requested == .fullScreen)
        updatePresentationEdges()
        if presentation.canFit, let frame = specNormalFrame {
            specNormalFrame = nil
            setWindowSize(nativeSize(frame.usable))
            window.setFrameTopLeftPoint(frame.topLeft)
        }
        sizePresentedSpecWindow()
        updateSurfaceTicking()
        presentationChanged(couldFit: couldFit)
    }

    private func sizePresentedSpecWindow() {
        guard simulatesPresentation, state == .zoomed || state == .fullScreen else { return }
        let room = appearance.titleBar == .standard && window.toolbar == nil
            ? SpecScreen.room : window.contentRect(forFrameRect: SpecScreen.frame(for: window)).size
        let maximum = window.contentMaxSize
        window.contentMaxSize = NSSize(width: max(maximum.width, room.width), height: max(maximum.height, room.height))
        setWindowSize(room)
        let screen = SpecScreen.frame(for: window)
        window.setFrameTopLeftPoint(NSPoint(x: screen.minX, y: screen.maxY))
    }

    func standardFrame(_ defaultFrame: NSRect) -> NSRect {
        guard !presentation.zoomed, declaration != nil, !startupUsesExplicitSize, !restoredFromSavedFrame, !flexible,
              let frameLimits else { return defaultFrame }
        let fit = frameLimits.clamp(fittingContentSize())
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: nativeSize(fit))).size
        return NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height)
    }

    func shouldZoom() -> Bool {
        guard declaration?.resizable != false, !simulatesPresentation, canZoom || presentation.zoomed else { return false }
        let couldFit = presentation.canFit
        presentation.zoom(canZoom: canZoom)
        // AppKit asks before setting the frame. A handler may change what fits
        // or cause a nested layout, so let AppKit finish a native resize first.
        presentationChanged(couldFit: couldFit, afterNativeResize: true)
        return true
    }

    func resized(inLiveResize: Bool) {
        let couldFit = presentation.canFit
        presentation.resize(inLiveResize: inLiveResize)
        if inLiveResize { presentationChanged(couldFit: couldFit, afterNativeResize: true) }
        recordMovedOrResizedFrame()
    }

    func miniaturizationChanged(_ minimized: Bool) {
        guard !simulatesPresentation else { return }
        let couldFit = presentation.canFit
        presentation.minimized = minimized
        updateSurfaceTicking()
        presentationChanged(couldFit: couldFit)
    }

    func fullScreenWillChange() {
        guard !simulatesPresentation else { return }
        presentation.fullScreenTransitionInFlight = true
        updatePresentationEdges()
    }

    func fullScreenDidChange(_ entered: Bool) {
        guard !simulatesPresentation else { return }
        let couldFit = presentation.canFit
        presentation.finishFullScreen(entered)
        if !entered, appearance.titleBar != .standard || window.styleMask.contains(.fullSizeContentView) {
            pageTop?.isActive = false
            updateNativeTitleBar()
            updatePageTop()
        }
        presentationChanged(couldFit: couldFit)
    }

    private func presentationChanged(couldFit: Bool, afterNativeResize: Bool = false) {
        updatePresentationEdges()
        let needsLayout = updateRootPadding() || (!couldFit && presentation.canFit)
        let applying = host?.turnQueue.applying == true
        if needsLayout {
            if afterNativeResize && !applying {
                host?.post { [weak self] in
                    if self?.presentation.canFit == true { self?.refit() }
                }
            } else {
                relayout = true
                if !applying { refit() }
            }
        }
        reportWindowState(afterNativeResize: afterNativeResize)
    }

    private func updateRootPadding() -> Bool {
        guard let host, let root, sheetOwner == nil, root.attrs["padding"] != rootPadding else { return false }
        host.setAttr(root, "padding", rootPadding)
        host.markChildren(root)
        return true
    }

    private func updatePresentationEdges() {
        let fitting = presentation.canFit
        guard let isFitting = fittingEdges.first?.isActive, isFitting != fitting else { return }
        NSLayoutConstraint.deactivate(fitting ? presentationEdges : fittingEdges)
        NSLayoutConstraint.activate(fitting ? fittingEdges : presentationEdges)
    }

    private func reportWindowState(afterNativeResize: Bool = false) {
        guard let host, host.canTurn(), let node = declarationNode,
              let id = node.id, let listener = node.listeners["window-state"], let state = presentation.takeReport() else { return }
        let order: Host.EventOrder = afterNativeResize || host.turnQueue.applying ? .nextTurn : .immediate
        host.send(id, listener.handler, Array(state.rawValue.utf8), event: .passing, order: order)
    }

    func updateSurfaceTicking() {
        guard let host else { return }
        for surface in host.allSurfaces() {
            if host.window(for: surface.window) === self { surface.updateTicking() }
        }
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

    var needsFullLayout: Bool { relayout && root != nil && content != nil }

    func measureIfNeeded() {
        guard relayout else { return }
        measure()
        sizePresentedSpecWindow()
    }

    static func postAnnouncement(_ text: String, politeness: Announcer.Politeness, to window: NSWindow) {
        let priority = politeness == .polite ? NSAccessibilityPriorityLevel.medium : .high
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    func measure() {
        guard let root, let host else { return }
        relayout = false
        var unsettled: [Box] = []
        let flexibleNow = layoutPass(root, host, &unsettled)
        if let statusBar { _ = layoutPass(statusBar, host, &unsettled) }
        if let content {
            work.layoutPass += 1
            // Twice: the first pass gives flows and wrapping labels their
            // widths, and with them their heights (`Flow`, `Label`).
            content.layoutSubtreeIfNeeded()
            content.layoutSubtreeIfNeeded()
            // The bar shares the document's width and takes its own height.
            // The page scrolls its document where it cannot fit.
            let fit = fittingContentSize()
            let current = appearanceSize ?? usableContentSize
            appearanceSize = nil
            if let declaration {
                measureWindow(declaration, fit: fit, current: current, flexible: flexibleNow && flexible)
            } else {
                let room = windowRoom()
                let height = sheetOwner == nil && flexibleNow && flexible ? max(fit.height, current.height) : fit.height
                let width = sheetOwner == nil ? max(fit.width, window.contentLayoutRect.width) : fit.width
                let minimum = NSSize(width: min(fit.width, room.width), height: min(fit.height, room.height))
                let size: NSSize
                let restored = reloadSize
                reloadSize = nil
                if startupApplied, let restored {
                    size = WindowFrame(fit: minimum, minimum: .zero, maximum: WindowFrame.unbounded, room: room).clamp(restored)
                } else {
                    size = NSSize(width: min(width, room.width), height: min(height, room.height))
                }
                window.contentMinSize = minimum
                if presentation.canFit { setWindowSize(size) }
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
            let width = fittingContentSize().width
            if let declaration, let frameLimits {
                let fit = NSSize(width: width, height: frameLimits.minimum.height)
                let limits = WindowFrame(fit: fit, minimum: declaration.minimum, maximum: declaration.maximum, room: windowRoom())
                self.frameLimits = limits
                updateNativeLimits(limits)
            } else {
                window.contentMinSize = NSSize(width: min(width, windowRoom().width), height: window.contentMinSize.height)
            }
        }
        flexible = flexibleNow
    }

    private func fittingContentSize() -> NSSize {
        work.fittingSize += 1
        let fit = document.measuredFit(for: self)
        guard let bar = statusBar?.view else { return fit }
        work.fittingSize += 1
        let barFit = bar.measuredFit(for: self)
        return NSSize(width: max(fit.width, barFit.width), height: fit.height + barFit.height)
    }

    func popover(_ node: Node) -> PopoverHost? { popovers.first { $0.node === node } }

    func mountPopover(_ node: Node) {
        guard node.popoverPresented, popover(node) == nil, !closedForPopovers, let host else { return }
        popovers.append(PopoverHost(node) { [weak host] popover, dismissalID in
            guard let host, host.canTurn(), let listener = node.listeners["dismiss"],
                  let id = host.route(node) else { return false }
            let queued = host.turnQueue.mustWait(in: host.window(of: node).map(ObjectIdentifier.init))
            host.send(id, listener.handler, [], popoverDismissalID: dismissalID)
            if queued {
                host.afterInput(at: node) { [weak popover] in popover?.answerDismissal(dismissalID) }
            } else {
                popover.answerDismissal(dismissalID)
            }
            return true
        })
    }

    func forgetPopover(_ node: Node) {
        guard let index = popovers.firstIndex(where: { $0.node === node }) else { return }
        popovers.remove(at: index).retire(host: host)
    }

    func retirePopovers() {
        let retiring = popovers.reversed()
        popovers.removeAll()
        for popover in retiring { popover.retire(host: host) }
    }

    func syncPopovers(measure: Bool) {
        guard !popovers.isEmpty, let host, !host.turnQueue.retired, !host.lifecycle.leaving else { return }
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
            popover.sync(anchor: node.popoverAnchor.flatMap { host.presentationView($0, visibleRow: true) },
                         content: content.flatMap(host.shownView),
                         owner: self, driven: host.specSteps != nil, measure: measure) {
                guard let content else { return }
                var unsettled: [Box] = []
                _ = layoutPass(content, host, &unsettled)
            }
        }
    }
}
