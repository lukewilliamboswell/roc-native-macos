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
    /// The split view around the page, for a window with a sidebar.
    private(set) var panes: WindowPanes?
    /// What the person chose for the panes of the page before a reload.
    private var paneChoices: (name: String?, sides: [String: WindowPanes.Choice]) = (nil, [:])
    private static let sizeWithPanes = NSSize(width: 900, height: 600)
    private var effectView: NSVisualEffectView?
    private var appearanceSize: NSSize?
    private(set) weak var statusBar: Node?
    private(set) var backdrop: BackdropView?
    var hovered: [Node] = []
    /// Whether the last sync found a scroll area or list (the window then
    /// stops growing to fit its content).
    var flexible = false
    /// Whether an attribute that can move or resize a view changed since
    /// the last layout pass (`sync`).
    var relayout = false
    /// Set while a layout, a sheet, an alert or a popover waits until this tab shows.
    var tabWait: TabWait?
    /// The person asked this tab to close while it was behind: the number of that input.
    var askedToClose: UInt64?
    var hadTabBar = false
    var loopDirty = true
    let keyFocus = KeyFocus()
    /// The control that the focus goes to once it has a place.
    var landing: FocusLanding?
    /// The focus went to another control while the person can still hold the key down.
    var ignoresHeldKey = false
    var responderShortcut: ResponderShortcut?
    /// The keys and commands that wait behind a gesture here, in their order.
    var pendingKeys: [PendingKey] = []
    var keptKeys: Int { pendingKeys.count }
    /// Return has asked the app whether to finish an inline edit. Later keys
    /// wait for that answer before AppKit chooses their responder.
    var pendingInlineReturns = 0
    /// What the person typed for controls that have gone since, until a sheet shows it.
    var missedKeys: [MissedKeys] = []
    /// The presses that wait there, in the window itself and in its popovers.
    var presses: [Press] = []
    /// Where the focus was in each of these windows before the first of them.
    var focusBeforePresses: [KeptFocus] = []
    /// The number of the last thing that the person did here, counted in all windows.
    var lastInput: UInt64 = 0
    /// The same for the last alert or file panel over it where the person did something.
    var lastPanelInput: (panel: ObjectIdentifier, number: UInt64)?
    var focusSheetCount = 0
    let alerts = AlertPresentations()
    let sheets = SheetPresentations()
    lazy var toolbar = ToolbarDelegate(owner: self)
    lazy var editAnswers = EditAnswers(owner: self)
    weak var sheetOwner: WindowHost?
    var sheetID: UInt64?
    private(set) var popovers: [PopoverHost] = []
    var closedForPopovers = false
    /// On the screen, in the Dock or behind a tab. `WindowOwnership` changes it.
    var isPresented = true
    var wantsHidden: Bool { declaration?.hidden == true }
    /// What waits for the layout until the hidden window shows.
    var kept = KeptLayout()
    /// The gestures that waited here have ended, so that the window can hide.
    var endedWaits = false
    var leavingScreen = false
    /// A sheet with no window on the screen to stand on.
    var standsAlone = false
    private enum FullScreenExit { case none, asked, failed }
    /// A window hides once it has left full screen, or as it is if macOS did not do that.
    private var fullScreenExit = FullScreenExit.none
    /// The person put something in this sheet.
    var wasEdited = false
    var alertFocusHeld = false
    /// Nil in a spec, which answers sheets and alerts that don't open.
    var sheetPresenter: (any SheetPresenting)? = Settings.current.alerts ? NativeSheets() : nil
    var attachedSheet: NSWindow? { sheet(over: window) }

    /// Over the window itself, or over one that stands on it.
    func sheet(over window: NSWindow) -> NSWindow? { sheetPresenter?.attached(to: window) ?? window.attachedSheet }
    var syncChanges = SyncChanges()
    var work = WorkCounters()
    /// What hears a key anywhere in this window (`DocumentKeys`).
    var shortcuts = ShortcutIndex()
    /// The size requests in `work` that no update has taken yet.
    var sizeRequests = SizeRequests()
    private static var activeFrameNames: Set<String> = []
    private let frameStorage: LocalStorage?
    var paneStorage: LocalStorage { frameStorage ?? .current }
    private var frameName: String?
    private weak var frameDeclaration: Node?
    private var frameNeedsRestore = false
    private var settingFrame = false
    private var widthBeforeFullScreen: CGFloat?
    private var widthBeforeZoom: CGFloat?
    /// AppKit moves a window to its zoomed frame and back as a live resize.
    private var isZooming = false
    /// The window's width, and the side last shown by hand, when the page replaces its panes.
    private var oldPanes: (width: CGFloat, shownByHand: String?)?
    /// The width that the window opened with, or that the person gave it. A
    /// window without a declaration follows its content, but not below this.
    private var chosenWidth: CGFloat
    private(set) var restoredFromSavedFrame = false
    private var windowAttributes: [String: String]?
    private(set) var declaration: WindowDeclaration?
    private var startupApplied = false
    private var reloadSize: NSSize?
    /// Whether the app or the person gave the window its size. Its content then only makes
    /// it larger. Otherwise the window follows its content.
    private var sizeIsChosen = false
    /// Whether the content needs another size than the window has, whose edge the person holds.
    private var fitsAfterDrag = false
    /// The displays that the window was last sized for.
    var displays = NSScreen.screens.map(\.frame)
    private var frameLimits: WindowFrame?
    private var plainTitle: String?
    private var plainStyle: NSWindow.StyleMask?
    private var plainCollectionBehavior: NSWindow.CollectionBehavior?
    private var presentation = WindowPresentation() {
        didSet { if presentation.minimized, !oldValue.minimized { minimizedAt = HostClock.now() } }
    }
    /// When the window last went to the Dock.
    private(set) var minimizedAt: UInt64 = 0
    // Save the page size because changing the title bar while presented can
    // change how much of the outer frame the page occupies.
    private var specNormalFrame: (topLeft: NSPoint, usable: NSSize)?
    var state: WindowState { presentation.state }
    var appearance: WindowAppearance { declaration?.appearance ?? WindowAppearance() }
    var rootPadding: String { state == .fullScreen || appearance.titleBar == .overContent ? "0 0 0 0" : "20 20 20 20" }
    var startsMinimized: Bool { declaration?.state == .minimized }
    private var canZoom: Bool {
        declaration?.resizable != false && (declaration == nil || sizeIsChosen || restoredFromSavedFrame || flexible)
    }
    var opensMinimized: Bool { startsMinimized && !presentation.startupApplied }
    var hasWindowDeclaration: Bool { declaration != nil }
    var hasAttachedSheet: Bool {
        attachedSheet != nil || drivenSheet != nil || drivenAlert != nil || focusSheetCount != 0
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
    private(set) var page = PageView()
    var document: RegionView { page.document }

    /// Without `frameStorage`, AppKit saves the frames.
    init(_ window: NSWindow, probes: Probes = .empty,
         frameStorage: LocalStorage? = Settings.current.storage == .standard ? nil : .current) {
        self.frameStorage = frameStorage
        windowID = Self.nextID
        generation = Self.nextID
        Self.nextID += 1
        self.window = window
        self.probes = probes
        chosenWidth = window.contentLayoutRect.width
        window.isRestorable = false
        window.autorecalculatesKeyViewLoop = false
    }

    /// A reload uses the same window, with the new host's root and views.
    func attach(_ host: Host, root: Node, stack: Stack) {
        precondition(self.host == nil)
        self.host = host
        // A reload gives the window to another page.
        shortcuts = ShortcutIndex()
        (window as? HostWindow)?.windowHost = self
        self.root = root
        let content = ContentView()
        content.windowHost = self
        content.onLayout = { [weak self] in self?.placePage() }
        page.document.hold(stack, root.item)
        page.document.onChange = { [weak self] in self?.relayout = true }
        content.addSubview(page)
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
        configurePanes(wrapper?.windowParts ?? children.flatMap { $0.name == "ui-font" ? $0.windowParts : [$0] })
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
                window.representedURL = nil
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
        if (window.representedURL as NSURL?)?.absoluteString != next.representedURL?.absoluteString {
            window.representedURL = next.representedURL as URL?
        }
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

    private func configurePanes(_ children: [Node]) {
        guard let host else { return }
        let next = children.first { $0.name == "ui-panes" }
        guard next != nil || panes != nil else { return }
        for child in children where next != nil && child !== next && child.name != "ui-status-bar" && child.name != "ui-backdrop" && !child.isWindowCommand && (child.name == "ui-panes" || host.layoutChild(child) != nil) {
            fatal("Ui.panes must be the app's whole view or the one child of Ui.window")
        }
        guard panes?.node !== next, let content else { return }
        let size = usableContentSize
        removePanes()
        if let next {
            let panes = WindowPanes(owner: self, node: next, choices: paneChoices.name == next.attrs["remember"] ? paneChoices.sides : [:])
            let controller = NSViewController()
            controller.view = content
            controller.addChild(panes)
            panes.view.frame = content.bounds
            panes.view.autoresizingMask = [.width, .height]
            content.addSubview(panes.view)
            panes.center.onLayout = { [weak self] in self?.placePage() }
            window.contentViewController = controller
            self.panes = panes
        } else {
            page.document.hold(root?.view, root?.item)
        }
        paneChoices = (nil, [:])
        movePage()
        if presentation.canFit, startupApplied, appearanceSize == nil { appearanceSize = size }
        updateNativeTitleBar()
        updatePageTop()
        toolbar.panesChanged()
        relayout = true
        loopDirty = true
    }

    private func removePanes() {
        guard let panes else { return }
        oldPanes = (usableContentSize.width, panes.roleShownByHand)
        self.panes = nil
        panes.detach()
        panes.view.removeFromSuperview()
        panes.removeFromParent()
        window.contentViewController = nil
        window.contentView = content
    }

    /// The page and the status bar are in the content pane, if there is one.
    private func movePage() {
        guard let holder = pageHolder else { return }
        holder.addSubview(page)
        backdrop?.stand(behind: page, in: holder)
        if let bar = statusBar?.view { holder.addSubview(bar) }
        holder.needsLayout = true
    }

    private var pageHolder: NSView? { panes?.center ?? content }

    private func applyAppearance(from previous: WindowAppearance, previousSize: NSSize) {
        let next = appearance
        if next.scheme != previous.scheme {
            let name = next.scheme.appearanceName(overriddenBy: Settings.current.appearance)
            window.appearance = name.flatMap { NSAppearance(named: $0) }
            for entry in sheets.ordered { entry.content.window.appearance = window.appearance }
        }
        if next.material != previous.material { updateMaterial(next.material) }
        if next.fill != previous.fill {
            updateFill()
            for entry in sheets.ordered { entry.content.updateFill() }
        }
        if next.titleBar != previous.titleBar {
            if presentation.canFit, appearanceSize == nil { appearanceSize = previousSize }
            updateNativeTitleBar()
            updatePageTop()
            _ = updateRootPadding()
            relayout = true
        }
    }

    /// A sheet has the colour of its window.
    private var fill: String? { sheetOwner?.appearance.fill ?? appearance.fill }

    func updateFill() {
        window.backgroundColor = WindowFill.color(fill)
        updateNativeTitleBar()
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
        effectView.frame = content.bounds
        effectView.autoresizingMask = [.width, .height]
        content.addSubview(effectView, positioned: .below, relativeTo: nil)
        self.effectView = effectView
    }

    private func updateNativeTitleBar() {
        guard !presentation.fullScreenTransitionInFlight else { return }
        // AppKit's own title bar would end the app's colour at a line below the toolbar.
        let isTransparent = appearance.titleBar != .standard || fill != nil
        if window.titlebarAppearsTransparent != isTransparent { window.titlebarAppearsTransparent = isTransparent }
        // AppKit owns the style mask in full screen.
        guard !window.styleMask.contains(.fullScreen) else { return }
        // A sidebar is as high as its window.
        let extendsToTop = appearance.titleBar != .standard || panes != nil
        withSettingFrame {
            if window.styleMask.contains(.fullSizeContentView) != extendsToTop {
                if extendsToTop { window.styleMask.insert(.fullSizeContentView) }
                else { window.styleMask.remove(.fullSizeContentView) }
            }
        }
    }

    private func updatePageTop() {
        guard let content else { return }
        // With OverContent, the page and its scroll clip both reach the top.
        let overlaps = appearance.titleBar == .overContent
        page.automaticallyAdjustsContentInsets = !overlaps
        if overlaps { page.contentInsets = NSEdgeInsets() }
        content.needsLayout = true
        panes?.center.needsLayout = true
    }

    /// The bar takes its own height at the bottom, and the page the rest,
    /// below a transparent title bar.
    private func placePage() {
        noticeTabBar()
        guard let holder = pageHolder else { return }
        let room = holder.bounds
        var bottom = 0.0
        if let bar = statusBar?.view as? StatusBarView, let item = statusBar?.item {
            bottom = item.measure(Double(room.width)).height
            bar.frame = NSRect(x: 0, y: 0, width: room.width, height: bottom)
            bar.place(item)
        }
        // In a pane the page scrolls below the title bar by itself.
        let top = panes == nil && appearance.titleBar == .transparent ? max(0, room.maxY - window.contentLayoutRect.maxY) : 0
        page.frame = NSRect(x: 0, y: bottom, width: room.width, height: max(0, room.height - top - bottom))
        page.place()
    }

    private func placePages() {
        placePage()
        // AppKit lays a side pane out only when its size changes.
        for side in panes?.pages ?? [] { side.place() }
    }

    /// Update the bar's layout. Host.forget removes the old native view
    /// and keeps its token field editor attached through an AppKit callback.
    func setStatusBar(_ node: Node?) {
        guard statusBar !== node, let holder = pageHolder else { return }
        statusBar = node
        if let bar = node?.view { holder.addSubview(bar) }
        node?.item?.region = node?.view
        holder.needsLayout = true
        relayout = true
    }

    func setBackdrop(_ view: BackdropView?) {
        guard backdrop !== view, let holder = pageHolder else { return }
        backdrop?.removeFromSuperview()
        backdrop = view
        view?.stand(behind: page, in: holder)
    }

    /// The width that a person gets who asks for this size.
    func allowedWidth(_ requested: NSSize) -> CGFloat {
        guard declaration?.resizable != false else { return usableContentSize.width }
        guard let frameLimits else { return requested.width }
        return makeLimits(fittingSize(at: frameLimits.clamp(requested).width)).clamp(requested).width
    }

    /// Whether the window keeps its size because it is zoomed, in full screen or in the Dock.
    var keepsSizeForItsState: Bool { !presentation.canFit }

    func resizeForSpec(_ requested: NSSize) {
        guard presentation.canFit else { return }
        let room = windowRoom()
        let size = resizeLimits(requested)?.clamp(requested)
            ?? NSSize(width: min(requested.width, room.width), height: min(requested.height, room.height))
        if declaration?.resizable != false {
            setWindowSize(nativeSize(size))
            takeChosenSize()
        }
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

    /// The last size that AppKit asked for in this drag of the window's edge, or in the last
    /// one, and what the page allows of it. AppKit asks for no less than the constraints of
    /// the views need, and for nothing in a drag that has no effect.
    private(set) var dragged: (asked: NSSize, allowed: NSSize)?

    func userResizeFrame(_ size: NSSize) -> NSSize {
        let asked = usableSize(window.contentRect(forFrameRect: NSRect(origin: .zero, size: size)).size)
        if window.inLiveResize {
            let limited = presentation.canFit
                ? min(max(asked.width, declaration?.minimum.width ?? 0), frameLimits?.maximum.width ?? asked.width) : asked.width
            panes?.makeRoom(in: limited, .edge)
            dragged = (asked, asked)
        }
        guard presentation.canFit else { return size }
        guard let limits = resizeLimits(asked) else { return size }
        let content = limits.clamp(asked)
        if window.inLiveResize { dragged = (asked, content) }
        return window.frameRect(forContentRect: NSRect(origin: .zero, size: nativeSize(content))).size
    }

    /// What the window may be at the width that someone asks for. Text wraps
    /// to that width, so the least height goes with it.
    private func resizeLimits(_ asked: NSSize) -> WindowFrame? {
        guard let frameLimits else { return nil }
        let limits = makeLimits(fittingSize(at: frameLimits.clamp(asked).width))
        self.frameLimits = limits
        updateNativeLimits(limits)
        return limits
    }

    private func makeLimits(_ fit: NSSize, room: NSSize? = nil) -> WindowFrame {
        var maximum = declaration?.maximum ?? WindowFrame.unbounded
        // The person can't make a window taller than a page in which every
        // height is fixed.
        if declaration == nil, panes == nil, root?.item?.tall.fixed == true { maximum.height = fit.height }
        return WindowFrame(fit: fit, minimum: declaration?.minimum ?? .zero, maximum: maximum, room: room ?? windowRoom())
    }

    /// Choose the window's size. The width comes first, because the height
    /// that the content needs goes with it.
    private func chooseSize(_ choose: (NSSize) -> (limits: WindowFrame, size: NSSize)) -> (limits: WindowFrame, size: NSSize) {
        // AppKit makes room for each side that is shown.
        let least = panes.map { fittingWidth + $0.sideWidth } ?? 0
        let width = max(least, choose(NSSize(width: fittingWidth, height: 0)).size.width)
        var (limits, size) = choose(fittingSize(at: presentation.canFit ? width : usableContentSize.width))
        size.width = max(least, size.width)
        return (limits, size)
    }

    private var isDragged: Bool { window.inLiveResize && !isZooming }

    /// Give the window the size that its content needs, or do so when the person lets go of its edge.
    private func fitWindow(_ size: NSSize) {
        guard isDragged else { return setWindowSize(size) }
        fitsAfterDrag = size != content?.frame.size
    }

    private func withSettingFrame<T>(_ body: () -> T) -> T {
        let wasSettingFrame = settingFrame
        settingFrame = true
        defer { settingFrame = wasSettingFrame }
        return body()
    }

    private func setWindowSize(_ size: NSSize) {
        if size != content?.frame.size {
            work.windowResize += 1
            withSettingFrame { window.setContentSize(size) }
        }
    }

    private var titleBarHeight: CGFloat {
        guard let content else { return 0 }
        let style: WindowTitleBar = panes != nil && appearance.titleBar == .standard ? .transparent : appearance.titleBar
        return style.contentInset(content.frame.height, layoutHeight: window.contentLayoutRect.height)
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

    private func measureWindow(_ declaration: WindowDeclaration, current: NSSize, flexible: Bool) {
        let originalFrame = window.frame
        defer {
            if window.frame != originalFrame { recordMovedOrResizedFrame() }
        }
        withSettingFrame {
            panes?.awaitFrame()
            let savedFrame = restoreFrame()
            let reloaded = reloadSize
            reloadSize = nil
            let opening = !startupApplied && reloaded == nil && savedFrame == nil
            let chosen = declaration.size ?? (panes == nil ? nil : Self.sizeWithPanes)
            if opening || (!startupApplied && savedFrame != nil) { sizeIsChosen = chosen != nil }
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
            }
            let room = (restoredScreen ?? screen?.1).map { usableSize(window.contentRect(forFrameRect: $0).size) } ?? windowRoom()
            let saved = savedFrame.map { usableSize(window.contentRect(forFrameRect: $0).size) }
            // The person made the remembered window smaller than what the scroll areas ask for.
            if let saved, sizeIsChosen || saved.height < naturalSize(makeLimits(fittingSize(at: fittingWidth), room: room)).height - 1, settleAreas() {
                host?.layoutResized()
            }
            let kept = (saved?.width ?? oldPanes?.width).map { max(min($0, room.width), declaration.minimum.width) }
            panes?.begin(in: kept, shownByHand: oldPanes?.shownByHand)
            oldPanes = nil
            let (limits, target) = chooseSize { fit in
                let limits = makeLimits(fit, room: room)
                return (limits, saved.map(limits.clamp) ?? reloaded.map(limits.clamp)
                    ?? limits.sync(fit: fit, current: current, opening: opening ? chosen : nil,
                                   keepCurrent: !opening && (sizeIsChosen || flexible || tabCount > 1)))
            }
            frameLimits = limits
            updateNativeLimits(limits)
            if presentation.canFit { fitWindow(nativeSize(target)) }
            if let savedFrame {
                let position = NSPoint(x: savedFrame.minX, y: savedFrame.maxY)
                window.setFrameTopLeftPoint(restoredScreen.map {
                    WindowFrame.clampTopLeft(position, frame: window.frame.size, visible: $0)
                } ?? position)
                content?.layoutSubtreeIfNeeded()
                // A window that was only moved still follows its content.
                let fit = naturalSize(limits), size = usableContentSize
                if abs(size.width - fit.width) >= 1 || abs(size.height - fit.height) >= 1 { sizeIsChosen = true }
            } else if opening {
                switch declaration.position {
                case .system:
                    if host?.isMultiWindow == true {
                        host?.placeDocument(self)
                    } else if !simulatesPresentation {
                        window.center()
                        let origin = window.frame.origin
                        window.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
                    }
                case .centered:
                    window.center()
                    let origin = window.frame.origin
                    window.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
                case .at:
                    if let (requested, visible) = screen {
                        window.setFrameTopLeftPoint(WindowFrame.clampTopLeft(requested, frame: window.frame.size, visible: visible))
                    }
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
        tabWait = nil
        kept = KeptLayout()
        endedWaits = false
        askedToClose = nil
        host?.recordIdleWork(of: self)
        detachFrameName()
        // A new page can declare a window after the old page used a plain root.
        // Keep the old content size through the new page's first measurement.
        reloadSize = usableContentSize
        paneChoices = (panes?.node.attrs["remember"], panes?.choices ?? [:])
        removePanes()
        toolbar.detach()
        presentation.resetReport()
        retirePopovers()
        content?.windowHost = nil
        effectView?.removeFromSuperview()
        effectView = nil
        appearanceSize = nil
        statusBar?.view?.removeFromSuperview()
        statusBar = nil
        backdrop?.removeFromSuperview()
        backdrop = nil
        responderShortcut = nil
        (window as? HostWindow)?.windowHost = nil
        setFocus(nil)
        keyFocus.reset()
        landing = nil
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
        page = PageView()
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
            if appearance.titleBar == .standard, panes == nil, window.toolbar == nil { return SpecScreen.room }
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

    /// As `countDecode`, for the marks of a surface that draws on demand.
    func countMarks(_ count: Int) {
        work.markDraw += Int64(count)
        workBaseline.markDraw += Int64(count)
        drawing.markDraw += Int64(count)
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
        if presentation.canFit, let frame = specNormalFrame {
            specNormalFrame = nil
            panes?.makeRoom(in: frame.usable.width, .width)
            setWindowSize(nativeSize(frame.usable))
            window.setFrameTopLeftPoint(frame.topLeft)
            recordMovedOrResizedFrame()
        }
        sizePresentedSpecWindow()
        updateSurfaceTicking()
        presentationChanged(couldFit: couldFit)
    }

    private func sizePresentedSpecWindow() {
        guard simulatesPresentation, state == .zoomed || state == .fullScreen else { return }
        let room = appearance.titleBar == .standard && panes == nil && window.toolbar == nil
            ? SpecScreen.room : window.contentRect(forFrameRect: SpecScreen.frame(for: window)).size
        let maximum = window.contentMaxSize
        window.contentMaxSize = NSSize(width: max(maximum.width, room.width), height: max(maximum.height, room.height))
        setWindowSize(room)
        let screen = SpecScreen.frame(for: window)
        window.setFrameTopLeftPoint(NSPoint(x: screen.minX, y: screen.maxY))
    }

    /// The size of a window that follows its content.
    private func naturalSize(_ limits: WindowFrame) -> NSSize {
        limits.clamp(fittingSize(at: limits.clamp(NSSize(width: fittingWidth, height: 0)).width))
    }

    func standardFrame(_ defaultFrame: NSRect) -> NSRect {
        guard !presentation.zoomed, declaration != nil, !sizeIsChosen, !restoredFromSavedFrame, !flexible,
              let frameLimits else { return defaultFrame }
        let fit = naturalSize(frameLimits)
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: nativeSize(fit))).size
        return NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height)
    }

    /// AppKit gives no frame that is narrower than the sides allow, so they go first.
    func zoomStarts() {
        isZooming = true
        if !zoomGoesBack {
            widthBeforeZoom = usableContentSize.width
        } else if let widthBeforeZoom {
            panes?.makeRoom(in: widthBeforeZoom, .zoom)
            window.layoutIfNeeded()
        }
    }

    func zoomEnded() {
        isZooming = false
        fitPanes()
    }

    /// After the person moves a zoomed window, AppKit zooms it again instead.
    private var zoomGoesBack: Bool { presentation.zoomed && window.isZoomed }

    func shouldZoom() -> Bool {
        guard declaration?.resizable != false, !simulatesPresentation, canZoom || presentation.zoomed else { return false }
        let couldFit = presentation.canFit
        if zoomGoesBack || !presentation.zoomed { presentation.zoom(canZoom: canZoom) }
        // AppKit asks before setting the frame. A handler may change what fits
        // or cause a nested layout, so let AppKit finish a native resize first.
        presentationChanged(couldFit: couldFit, afterNativeResize: true)
        return true
    }

    func resizeStarts() {
        dragged = nil
        panes?.resizeStarts()
    }

    /// Something other than the panes can have kept the window wider than asked.
    func resizeEnded() {
        if let dragged, let recording = Observe.current {
            let words = [dragged.asked, dragged.allowed, usableContentSize].map { "\(Int($0.width)) by \(Int($0.height))" }
            recording.log("notice", "Window \(observationID): AppKit asked for \(words[0]) points in a drag, the page allowed \(words[1]), and the window has \(words[2]).")
        }
        panes?.resizeEnded(at: usableContentSize.width)
        settle(inLiveResize: true)
        guard fitsAfterDrag else { return }
        fitsAfterDrag = false
        // AppKit still sets the window's last size.
        host?.post { [weak self] in self?.refit() }
    }

    /// The window has a new size.
    func resized(inLiveResize: Bool) {
        settle(inLiveResize: inLiveResize)
        if isPersonsSize { takeChosenSize() }
        recordMovedOrResizedFrame()
    }

    private func settle(inLiveResize: Bool) {
        let couldFit = presentation.canFit
        presentation.resize(inLiveResize: inLiveResize && !isZooming)
        if inLiveResize {
            panes?.restoreWidths()
            presentationChanged(couldFit: couldFit, afterNativeResize: true)
        } else {
            fitPanes()
        }
    }

    /// The window has the width that it will keep, whatever gave it that.
    func fitPanes() {
        if !presentation.fullScreenTransitionInFlight { panes?.fit() }
    }

    /// The most that the window can become when the person shows a pane.
    var widestForPanes: CGFloat {
        let now = usableContentSize.width
        return presentation.canFit ? max(now, frameLimits?.maximum.width ?? now) : now
    }

    /// Whether the person gave the window the size that it has now, with a drag, by tiling it or
    /// with another app. Every size counts that comes from neither the host's own work, a zoom,
    /// full screen nor a change of displays.
    private var isPersonsSize: Bool {
        guard let host, host.betweenTurns, !host.raising, sheetOwner == nil else { return false }
        return !settingFrame && !isZooming && presentation.startupApplied && presentation.canFit
            && displays == NSScreen.screens.map(\.frame)
    }

    private func takeChosenSize() {
        sizeIsChosen = true
        chosenWidth = usableContentSize.width
    }

    /// AppKit has moved the windows for the new displays by now.
    func displaysChanged() {
        refit()
        displays = NSScreen.screens.map(\.frame)
    }

    /// AppKit's own change of the title bar or the toolbar, which can change the window's size.
    func changeChrome(_ change: () -> Void) {
        withSettingFrame(change)
        recordMovedOrResizedFrame()
    }

    func miniaturizationChanged(_ minimized: Bool) {
        guard !simulatesPresentation else { return }
        if minimized { pointerLeft() }
        let couldFit = presentation.canFit
        presentation.minimized = minimized
        updateSurfaceTicking()
        presentationChanged(couldFit: couldFit)
    }

    func leaveDock() {
        guard simulatesPresentation else { return window.deminiaturize(nil) }
        let couldFit = presentation.canFit
        presentation.minimized = false
        updateSurfaceTicking()
        presentationChanged(couldFit: couldFit)
    }

    func fullScreenWillChange() {
        guard !simulatesPresentation else { return }
        if !presentation.fullScreen {
            widthBeforeFullScreen = usableContentSize.width
        } else if let widthBeforeFullScreen {
            // The least widths of the sides would keep the window from its size.
            panes?.makeRoom(in: widthBeforeFullScreen, .fullScreen)
        }
        presentation.fullScreenTransitionInFlight = true
    }

    /// Whether the window has left full screen, or can hide without that. AppKit moves
    /// it out of its Space, and the window hides in the layout after that.
    func leaveFullScreen() -> Bool {
        if simulatesPresentation {
            if state == .fullScreen { setSpecWindowState(.normal) }
            return true
        }
        guard !presentation.fullScreenTransitionInFlight else { return false }
        guard presentation.fullScreen, fullScreenExit != .failed else {
            fullScreenExit = .none
            return true
        }
        if fullScreenExit == .none {
            fullScreenExit = .asked
            window.toggleFullScreen(nil)
        }
        return false
    }

    /// A window that was hidden in the Dock is no longer there.
    func leftDock() {
        guard presentation.minimized else { return }
        presentation.minimized = false
        relayout = true
        reportWindowState(afterNativeResize: true)
    }

    func fullScreenDidFailToExit() {
        fullScreenDidChange(true)
        fullScreenExit = wantsHidden ? .failed : .none
    }

    func fullScreenDidChange(_ entered: Bool) {
        guard !simulatesPresentation else { return }
        fullScreenExit = .none
        defer { hideLater() }
        let couldFit = presentation.canFit
        presentation.finishFullScreen(entered)
        fitPanes()
        if !entered, panes != nil || appearance.titleBar != .standard || fill != nil || window.titlebarAppearsTransparent || window.styleMask.contains(.fullSizeContentView) {
            updateNativeTitleBar()
            updatePageTop()
        }
        presentationChanged(couldFit: couldFit)
    }

    /// AppKit tells only the tab that shows of a zoom, the Dock and full screen.
    /// Answers whether that fitted the window again.
    func takeStateOfTabs() -> Bool {
        guard !simulatesPresentation, tabCount > 1, !presentation.fullScreenTransitionInFlight else { return false }
        let couldFit = presentation.canFit
        presentation.minimized = window.isMiniaturized
        presentation.fullScreen = window.styleMask.contains(.fullScreen)
        if !presentation.fullScreen { presentation.zoomed = canZoom && window.isZoomed }
        presentationChanged(couldFit: couldFit)
        return !couldFit && presentation.canFit && host?.turnQueue.applying == false
    }

    private func presentationChanged(couldFit: Bool, afterNativeResize: Bool = false) {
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

    var needsFullLayout: Bool { relayout && root != nil && content != nil && !isUnseen }

    func measureIfNeeded() {
        guard relayout else { return }
        guard !isUnseen else { return waitForTab() }
        measure()
        sizePresentedSpecWindow()
    }

    static func postAnnouncement(_ text: String, politeness: Announcer.Politeness, to window: NSWindow) {
        let priority = politeness == .polite ? NSAccessibilityPriorityLevel.medium : .high
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    /// A window whose size the app or the person chose makes no room for the opening size of an area.
    func settleInChosenSize() {
        if startupApplied ? sizeIsChosen : declaration?.size != nil { _ = settleAreas() }
    }

    /// From now on no new scroll area asks for its opening size: the window has made room for it,
    /// or has a size that the app or the person chose. Says whether there was one.
    private func settleAreas() -> Bool {
        guard let host else { return false }
        let roots = ([page] + (panes?.pages ?? [])).compactMap { $0.document.item }
        var settled = false
        for box in host.opened where !box.settled && roots.contains(where: { $0 === host.byView[ObjectIdentifier(box)]?.item?.root }) {
            box.settled = true
            settled = true
        }
        return settled
    }

    func measure() {
        guard let root, let host else { return }
        relayout = false
        let tall = root.item?.tall
        let flexibleNow = panes != nil || tall?.area == true
        // A page in which nothing can use spare height gets none.
        let keeps = flexibleNow && flexible && (panes != nil || tall?.stretches == true)
        if content != nil {
            work.layoutPass += 1
            let current = appearanceSize ?? usableContentSize
            appearanceSize = nil
            if let panes {
                // AppKit lays out all that is in the panes to give them their widths.
                // What is new there has its place by then, or it would be laid out twice.
                placePages()
                panes.contentWidth = fittingWidth
            }
            if let declaration = declaration ?? (panes == nil ? nil : WindowDeclaration([:])) {
                measureWindow(declaration, current: current, flexible: keeps)
            } else {
                oldPanes = nil
                let restored = startupApplied ? reloadSize : nil
                reloadSize = nil
                let (limits, size) = chooseSize { fit in
                    let limits = makeLimits(fit)
                    let width = sheetOwner == nil ? max(fit.width, chosenWidth) : max(fit.width, sheetWidth)
                    let height = sheetOwner == nil && (keeps || sizeIsChosen) ? max(fit.height, current.height) : fit.height
                    return (limits, limits.clamp(restored ?? NSSize(width: width, height: height)))
                }
                frameLimits = limits
                updateNativeLimits(limits)
                if presentation.canFit { fitWindow(size) }
            }
        }
        panes?.open()
        // The window now has room for each new scroll area's opening sizes.
        let settled = settleAreas()
        host.layoutResized()
        relayout = false
        // An opening size sizes the window, and the person may then make it
        // smaller than that.
        if settled { _ = resizeLimits(usableContentSize) }
        flexible = flexibleNow
        placePages()
        // Lists show their rows, and controls place their inner views.
        content?.layoutSubtreeIfNeeded()
        fitPanes()
    }

    /// A sheet has no width of its own to wrap text in.
    private var sheetWidth: CGFloat { min(page.naturalWidth, windowRoom().width) }

    /// The least width that the content asks for.
    private var fittingWidth: CGFloat {
        max(sheetOwner == nil ? 320 : 0, page.fit().width, CGFloat(statusBar?.item?.measure().firmWide ?? 0))
    }

    /// That width, and the height that the content needs in a window `width`
    /// wide. The bar takes its own height.
    private func fittingSize(at width: CGFloat) -> NSSize {
        work.fittingSize += 1
        let least = fittingWidth, sides = panes?.sideWidth ?? 0
        let own = width >= least + sides ? width - sides : width
        let bar = statusBar?.item?.measure(Double(own)).firmTall ?? 0
        return NSSize(width: least, height: page.fit(width: Double(own)).height + CGFloat(bar))
    }

    /// AppKit asks for these controls again outside a turn.
    func layoutAsked(_ item: LayoutItem) {
        host?.measureAgain(item)
        relayout = true
        host?.layoutLater()
    }

    /// Something that kept the window on the screen has ended.
    func hideLater() {
        guard wantsHidden, isPresented else { return }
        host?.post { [weak self] in self?.host?.sync() }
    }

    /// The popovers go with the window, and come back with it while the page has them.
    func closePopovers() {
        for popover in popovers.reversed() { popover.leaveScreen() }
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
            guard !isUnseen else { waitForTab(); continue }
            let content = node.popoverContent
            popover.sync(anchor: node.popoverAnchor.flatMap { host.presentationView($0, visibleRow: true) },
                         content: content.flatMap(host.layoutChild),
                         owner: self, driven: host.specSteps != nil, measure: measure)
        }
    }
}
