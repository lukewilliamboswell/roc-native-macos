// The native macOS host of the platform.
//
// The reactive engine is pure Roc (roc-signals' engine package). Its
// only output is the roc-signals command stream (design.md, Appendix B of
// roc-signals): this host decodes the subset the `Ui` vocabulary produces,
// keeps a small node tree mirroring what the engine built, and gives each
// `ui-*` element a live AppKit view. AppKit events go back into the engine
// as turns (`roc_engine_event`), and timers requested with `SERVICE_FX` come back as
// effect results.
//
// The host owns three things between calls, exactly as the roc-signals Wasm
// host does: the opaque engine state box, the last command list and the
// work record list. It never interprets the state.
//
// The ABI comes from glue/SwiftGlue.roc: `roc_swift_abi.h` declares the
// symbols and record layouts, which Swift imports as `RocABI`, and
// `RocGlueCore.swift` builds and reads Roc lists and wraps the page procedures.

import AppKit
import HostCore
import HostDrawing
import HostObserve
// MARK: - Applying commands to AppKit

@MainActor
package final class Host: NSObject {
    let elements = ElementRegistry()
    let engine = EngineInstance()
    let turnQueue = TurnQueue()
    /// What the hand does on the drawing surfaces and the app has yet to hear.
    package private(set) lazy var movement = SurfaceMovement(
        mustWait: { [weak self] surface in self?.mustWait(in: surface) == true },
        post: { [weak self] body in self?.post(body) })
    var lifecycle = WindowLifecycle()
    weak var terminationOwner: WindowHost?
    var lifecycleCommands: [WindowLifecycle.Command] = []
    var declaredWindowGeneration: UInt64 = 0
    var quitScheduled = false
    var quitAfterTurn = false
    /// The quit was let go on, and it is decided when the turns have ended.
    var quitGoesOn = false
    weak var drivenQuitAlert: DrivenQuitAlert?
    var committingDrafts = false
    var terminateApplication: (() -> Void)?
    var replyToTermination: ((Bool) -> Void)?
    /// Brings the app to the front with a beep. Nil in a spec.
    var callForPerson: (() -> Void)?
    lazy var quitWait: QuitWait = {
        // A spec answers for the person, and its clock stands still, so nothing takes long.
        if specSteps != nil {
            let wait = QuitWait(later: { _ in }) { [unowned self] in DrivenQuitAlert($0, in: self, $1) }
            follow(wait)
            return wait
        }
        let ask: QuitWait.Ask = { NativeQuitAlert($0, $1) }
        let wait = QuitWait(ask: Settings.current.alerts ? ask : nil)
        follow(wait)
        return wait
    }()

    func follow(_ wait: QuitWait) {
        wait.isQuitting = { [weak self] in self?.isQuitting == true }
        wait.gaveUpAnswer = { [weak self] in self?.lifecycle.quitAnyway() }
    }

    var isQuitting: Bool { lifecycle.terminationPending || lifecycle.leaving }
    /// The page gives the quit back in this turn. Without a window it can't, also when this turn took the last one away.
    var givesQuitBack: Bool {
        !lifecycleCommands.isEmpty && lifecycleCommands.allSatisfy { $0 == .cancel } && quitWait.canStay && !lifecycle.windowClosed && !hasNoWindow
    }
    /// The page declares no window any more, which ends the app.
    var hasNoWindow: Bool {
        isMultiWindow ? documentWindows.isEmpty : declaredWindowGeneration != 0 && documentWindows.first?.declarationNode == nil
    }
    // Fileless sessions start before any host. Cache their flags with
    // the active tick so node writes still test just one Boolean.
    private(set) var trackingWork = WorkSentry.current != nil
    private(set) var trackingWrites = WorkSentry.current != nil || Signposts.active
    package var observation: ObserveTick? {
        didSet {
            trackingWork = observation != nil || WorkSentry.current != nil
            trackingWrites = trackingWork || Signposts.active
        }
    }
    package let pending: Pending
    let pageHandles = HandleTable(.page, closesElsewhere: true, record: Observe.current?.handleTable("page"))
    private let pageHandleRange: PageHandleRange
    let ownership = WindowOwnership()
    weak var windowDelegate: AppDelegate?
    var documentWindows: [WindowHost] { ownership.windows }
    var isMultiWindow: Bool { ownership.mode == .multiWindow }
    var activeWindow: WindowHost? { ownership.active }
    /// The window that a command of the menu bar or a status item is for. A key can have
    /// waited, and the person can have gone to another window since.
    var commandWindow: WindowHost? { keyTaker ?? activeWindow }
    /// The window that work without one of its own counts for, also when all are hidden.
    var countedWindow: WindowHost? { eventWindow ?? activeWindow ?? documentWindows.first }
    // The final turn can still flush its work counters after closing the last
    // window. Never use this fallback to resolve events or choose a presenter.
    var closingWindow: WindowHost?
    var primaryWindow: WindowHost {
        guard let owner = documentWindows.first ?? closingWindow else {
            fatal("The page has no window yet")
        }
        return owner
    }
    var presentingWindows = false
    var awaitingPresentation: [WindowHost] = []
    weak var requestedFront: WindowHost?
    /// The app brings a window to the front.
    var raising = false
    /// The window of the input that has its turn now.
    private(set) weak var inputHeard: WindowHost?
    /// The key that waited and has its turn now.
    weak var keyGiven: PendingKey?
    /// The window that gets a key now which waited or came to another one. Never a sheet.
    weak var keyTaker: WindowHost?
    /// How many things the person has done in the windows of the app.
    var lastInput: UInt64 = 0
    private(set) lazy var editedPlaces = EditedPlaces(self)
    var launched = false
    var pendingTurnWork = WorkCounters()
    /// Collected from services since the main window's last idle row.
    private var serviceWork = WorkCounters()
    var specRecording: SpecRecording?
    let dockTile = DockTile(screen: Settings.current.screen)
    let statusItems = StatusItems(inMenuBar: Settings.current.alerts)
    lazy var menuMirror: Menus.Mirror = Menus.Mirror(standard: Menus.standard, blocked: { [weak self] node in
        self?.refusesCommands(at: node) != false
    }, toolbarMenuAvailable: { [weak self] node in
        self?.window(of: node)?.toolbar.isAvailable(node) == true
    }, localMenuAvailable: { [weak self] owner in
        guard let window = self?.window(of: owner), !window.hasAttachedSheet, !window.alertFocusHeld else { return false }
        return owner.attrs["enabled"] != "false"
    }, checked: { [weak self] node in
        self?.shown(node, "checked")
    }, refused: { [weak self] node in
        guard let self else { return }
        let mounted = node.flatMap { self.route($0) } != nil
        self.ignore("select", mounted ? .unavailable : .elementLeft, in: node.flatMap { self.window(of: $0) })
    }, built: { [weak self] node in
        guard let self, self.trackingWrites else { return }
        // An item beside the windows is in none of them.
        (self.window(of: node) ?? self.countedWindow)?.recordWrite(node)
    }, dispatch: { [weak self] node, type in
        guard let self, self.canTurn(), let id = self.route(node), let listener = node.listeners[type] else { return false }
        let edit = type == "change" ? self.flipping(node) : nil, owner = self.window(of: node)
        self.noteEdit(type, at: node, in: owner)
        self.send(id, listener.handler, [], sheetID: owner?.sheetID, edit: edit)
        if edit != nil { self.menuMirror.attribute(node, "checked") }
        return true
    })
    let announcer = Announcer()
    private var announcementNodes: [UInt32: Node] = [:]
    private var nextAnnouncementID: UInt32 = 0
    private typealias Announcement = (id: UInt32, text: String, politeness: Announcer.Politeness)
    private var pendingAnnouncements: [Announcement] = []
    private var syncedAnnouncements: [Announcement] = []
    private var syncDepth = 0
    private var postingAnnouncements = false
    var windows: [WindowHost] {
        let documents = documentWindows
        if documents.count == 1, documents[0].sheets.ordered.isEmpty { return documents }
        return documents + documents.flatMap { $0.sheets.ordered.map(\.content) }
    }
    /// The window of the input whose turn it is.
    var eventWindow: WindowHost?
    /// The input or answer whose turn it is.
    private(set) var turnEvent: QueuedEvent?
    /// Brings the app in front of others. Nil in a spec.
    var activateApp: (() -> Void)?
    var saidNothingShows = false
    /// The app is to quit, and no window can show the text that lost its place.
    var lostEditsStandAlone = false
    var lostEditWindow: Node?
    /// The controls that had the keyboard and that this batch has removed.
    var leftFocus: [LeftFocus] = []
    var rebuilding: RebuiltPart?
    var rebuiltParts: [RebuiltPart] = []
    let root = Node(.element("ui-vstack"))
    var nodes: [UInt32: Node] = [:]
    private(set) var refs: [UInt32: Node] = [:]
    /// Only named template targets need reverse entries. Dropping a row
    /// visits its aliases once, independent of how many other rows remain.
    private var referenceIDs: [ObjectIdentifier: [UInt32]] = [:]

    func bindReference(_ id: UInt32, to node: Node) {
        if let old = refs.updateValue(node, forKey: id) {
            if old === node { return }
            let key = ObjectIdentifier(old)
            referenceIDs[key]?.removeAll { $0 == id }
            if referenceIDs[key]?.isEmpty == true { referenceIDs.removeValue(forKey: key) }
        }
        referenceIDs[ObjectIdentifier(node), default: []].append(id)
    }

    var templates: [UInt32: Template] = [:]
    let grants: GrantTable
    let requests: Requests
    private(set) var serviceTable: ServiceTable!
    var byView: [ObjectIdentifier: Node] = [:]
    /// The system font, for what is in no `ui-font`.
    let pageFonts = FontScope(outer: nil, word: "proportional")
    /// Those that the batch gave another design.
    var changedFonts: [FontScope] = []
    var editingTokenField: TokenField?
    private var deferredTokenDetaches: [() -> Void] = []
    /// The native targets last given each wrapper's tooltip and help.
    var tooltipTargets: [ObjectIdentifier: TooltipTargets] = [:]
    /// Nodes whose view needs its children or text refreshed after a batch.
    var dirty: [Node] = []
    var textControls: [ObjectIdentifier: TextEditing] = [:]
    /// Text areas to scroll to their selection once a window shows them.
    var unseenText: Set<ObjectIdentifier> = []
    var dirtyText = Set<ObjectIdentifier>()
    /// The controls whose value the turn that runs can change, and those that
    /// show it before AppKit goes on, because more edits of theirs wait.
    var touchedControls: [Node] = []
    var lateControls: [Node] = []
    var isDraining = false
    /// Whether controls show themselves as they were for a key that waited.
    var hidesEdits = false
    /// Text controls whose text changed and whose edit the app has not got yet.
    var unheardText: [Node] = []
    var hearsTextLater = false
    private var dirtySurfaceAccessibility: [ObjectIdentifier: DrawingSurface] = [:]
    /// The spec this run performs (Spec.swift); nil otherwise.
    package var specSteps: SpecSteps?
    /// Keys the app declared that run something else, each a sentence.
    /// They stand until the app changes the key or takes the command away.
    var keyProblems: [String] {
        var seen = Set<String>()
        let shortcuts = shortcutProblems.sorted { $0.key < $1.key }.map(\.value)
        return (shortcuts + menuKeyProblems).filter { seen.insert($0).inserted }
    }
    /// By the order in which their shortcuts were mounted.
    var shortcutProblems: [UInt64: String] = [:]
    /// Shortcuts whose key runs a menu item of the app, which the app can want.
    var shadowedShortcuts: [UInt64: String] = [:]
    private var menuKeys = Menus.KeyedItems()
    var menuKeyProblems: [String] = []
    private(set) var announcedKeyProblems = Set<String>()
    weak var specPointerWindow: WindowHost?
    /// The effects a spec holds for its steps to answer (Simulated.swift).
    package var held: HeldEffects?
    let probes: Probes
    let bench: Bench?
    private let captureProbe: CaptureProbe?
    let documentKeys = DocumentKeys()
    /// The mounted `ui-edit-command`, `ui-paste-files` and `ui-paste-text` nodes, the newest last.
    var editCommands: [Node] = []
    /// Items to measure again (LayoutBridge.swift).
    var resized: [LayoutItem] = []
    /// While the containers of a turn are refreshed, the views that each will
    /// hold, or nil (LayoutBridge.swift).
    var holds: [(view: NSView, children: [NSView])]?
    var layingOut = false
    /// Whether a row is getting its views. A row has its own region, and its
    /// cell measures it.
    var realizing = false
    var sizePosted = false
    /// Scroll areas and lists that their window has not made room for yet.
    var opened: [Box] = []
    var inputMonitor: Any?
    /// The labels whose text is being edited.
    var openEditors: [EditableLabel] = []
    var lostEdits: [LostEdit] = []
    /// The control and the text of the `typing` that has its turn. The app knows that text.
    var hearing: (control: Node, text: String)?
    var clipboard = Clipboard.current
    /// An AppKit callback that has not returned left something in the queue.
    /// The next job of the main queue runs after it, whatever that job is.
    private var inCallback: Bool { callback == MainActorFIFO.shared.started }
    private var callback: UInt64?
    private var drainsAfterPass = false
    /// The input that the step which runs now is about.
    var keptInput: KeptInput?
    /// The press that AppKit follows now, if input waits before it.
    var press: Press?
    /// The open requests that load rows, by the list that asked for them.
    var loads: [UInt32: Set<ServiceRequest>] = [:]
    var stopPending = false
    private(set) var turnDepth = 0
    private var callingEngine = false
    /// No turn, batch or layout pass is running.
    var betweenTurns: Bool { turnDepth == 0 && syncDepth == 0 && !turnQueue.applying }
    var lifecycleCanSettle: Bool { betweenTurns && deferredTokenDetaches.isEmpty }

    /// The group of service answers that is open. See `collect`.
    private var answers: AnswerGroup?
    /// The answers of the group that is closing, until its commands have run.
    private var settling = CountedQueue()
    /// Whether that group takes another answer.
    var answerTurns = AnswerTurns()

    convenience init(window: NSWindow, services: ServiceRegistry = .core, grants: GrantTable? = nil,
                     probes: Probes = .empty) {
        self.init(windowHost: WindowHost(window, probes: probes), services: services, grants: grants)
    }

    init(windowHost: WindowHost? = nil, services: ServiceRegistry = .core, grants: GrantTable? = nil,
         launchProbes: Probes = .empty) {
        self.grants = grants ?? services.grants
        probes = windowHost?.probes ?? launchProbes
        pending = Pending()
        requests = Requests(pending: pending, probes: probes, recordsWork: Observe.current != nil) { Observe.current?.writer.gauges.effects($0) }
        bench = probes.observers.first { $0 is Bench } as? Bench
        captureProbe = probes.observers.first { $0 is CaptureProbe } as? CaptureProbe
        pageHandleRange = PageHandleRange(pageHandles)
        super.init()
        elements.install(on: self)
        root.id = 0
        nodes[0] = root
        if let windowHost { attachDocument(windowHost, root: root) }
        let context = ServiceContext(
            requests: requests, pageHandles: pageHandles, grants: self.grants, probes: probes,
            post: { [weak self] body in self?.post(body) },
            postAnswer: { [weak self] body in self?.postAnswer(body) },
            deliver: { [weak self, pageHandles] ticket, tag, body, handles, end, timer in
                if let self {
                    self.answer(ticket, tag: tag, body, handles: handles, end, timer: timer)
                } else {
                    for handle in handles { pageHandles.releaseUnsent(handle) }
                }
            },
            deliverAlone: { [weak self, pageHandles] subscriber, tag, body, handles in
                if let self {
                    self.answer(subscriber, tag: tag, body, handles: handles, .update, alone: true)
                } else {
                    for handle in handles { pageHandles.releaseUnsent(handle) }
                }
            },
            fromTimer: { [weak self] body in
                if let self { answeringFromTimer(body) } else { body() }
            },
            together: { [weak self] body in
                if let self { answeringTogether(limit: .max, body) } else { body() }
            },
            closeAnswers: { [weak self] in self?.closeAnswers() },
            hold: { [weak self] id, kind in self?.hold(id: id, kind) ?? false },
            denyHTTP: { [weak self] id, request, payload in self?.denyHTTP(id: id, request: request, payload: payload) },
            canTurn: { [weak self] in self?.canTurn() == true },
            applying: { [weak self] in self?.turnQueue.applying == true },
            say: { [weak self] line in self?.say(line) },
            fileService: { [weak self] in self?.fileService },
            openFiles: { [weak self] given, onStall, opened in
                // The requests themselves hold a quit, until the last one is read.
                self?.openFiles({ given }, for: nil, onStall: onStall) { files, claim in
                    claim.end()
                    opened(files)
                }
            },
            showWindow: { [weak self] in self?.showWindowForRequest() },
            givesQuitBack: { [weak self] in self?.givesQuitBack == true },
            takeQuitClaim: { [weak self] in self?.waiting.starting?.request.claim },
            answerNow: { [weak self] request, tag, body, outcome in self?.answerNow(request, tag: tag, body, outcome) },
            takeCopyAsk: { [weak self] in self?.waiting.starting?.request.copy },
            clipboard: { [weak self] in self?.clipboard ?? .current },
            declarations: { [weak self] in self?.engine.bootDeclarations },
            specTime: { [weak self] in self?.specSteps?.clock.now }
        )
        serviceTable = services.build(context: context, window: ServiceWindow(host: self))
        bench?.attach(self)
    }

    /// What the page posted, and the engine has no slot for yet.
    private(set) lazy var waiting = WaitingRequests(requests, say: { [weak self] in self?.say($0) })

    var liveTimerCount: Int { requests.taskCount(for: [3, 4]) }
    var mediaService: MediaService? { serviceTable?[16] as? MediaService }
    var fileService: FileService? { serviceTable[13] as? FileService }

    func window(of node: Node) -> WindowHost? {
        if !isMultiWindow, let first = documentWindows.first, first.sheets.ordered.isEmpty { return first }
        var cursor: Node? = node
        while let current = cursor {
            if let owner = current.sheetWindow ?? current.documentWindow { return owner }
            cursor = current.parent
        }
        return isMultiWindow ? nil : documentWindows.first
    }

    /// A control is always mounted inside a document or a sheet.
    func controlWindow(of node: Node) -> WindowHost {
        guard let window = window(of: node) else {
            fatal("Ui.windows accepts only windows and app-level declarations")
        }
        return window
    }

    func window(for window: NSWindow?) -> WindowHost? {
        guard let window else { return nil }
        let id = ObjectIdentifier(window)
        return windows.first { owner in
            ObjectIdentifier(owner.window) == id || owner.popovers.contains { $0.nativeWindow === window }
                || owner.toolbar.isShown(in: window)
        }
    }

    func start() {
        guard directTurn() == .run else { return }
        let previous = observeTick(nil)
        defer { endTick(previous) }
        activatePage(self)
        let v = engine.version
        if v != 28 { fatal("engine speaks protocol \(v), this host speaks 28") }
        // A spec mounts with its own virtual clock and environment.
        timed(.mount) {
            engine.mount(now: specSteps?.clock.now, specEnvironment: specSteps?.environment, grants: grants) { queries in
                guard let mediaService else {
                    if !queries.isEmpty { fatal("the host has no media service") }
                    return []
                }
                return mediaService.boot(queries, driven: specSteps != nil)
            }
        }
        drain()
        guard !turnQueue.retired else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(sheetEnded(_:)),
                                               name: NSWindow.didEndSheetNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(textWasStored(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(selectionMoved(_:)),
                                               name: NSTextView.didChangeSelectionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(popoverOwnerClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(childWindowOcclusionChanged(_:)),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        let presses: NSEvent.EventTypeMask = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        inputMonitor = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
            guard let self else { return event }
            return self.receive(event)
        }
    }

    #if HOST_TEST
    /// Each key that comes down is given to a window once, or ignored with a reason.
    private(set) var keysIgnored = 0
    var keysGiven = 0
    #endif

    /// A key or a mouse press before AppKit handles it.
    func receive(_ event: NSEvent) -> NSEvent? {
        let isKey = event.type == .keyDown || event.type == .keyUp
        if event.type != .keyUp { personActs(in: event.window.flatMap(owner(of:)), at: event.window) }
        let pending = isKey && event.window === NSApp.keyWindow ? event.window.map(newKey) : nil
        settleEarlierInput()
        guard isKey else {
            // A press that waits puts the focus there itself, in its turn.
            if press == nil { event.window.flatMap(window(for:))?.choosesFocus(event) }
            return event
        }
        if let pending, keepOrMove(event, pending) { return nil }
        #if HOST_TEST
        if event.type == .keyDown { keysGiven += 1 }
        #endif
        // A host-created Ui.alert has a native default-button fallback.
        if windows.contains(where: { $0.alertKey(event) }) { return nil }
        guard let origin = event.window, origin === NSApp.keyWindow else { return event }
        return key(event)
    }

    /// AppKit has handled the input before this one, unless that is what runs
    /// now. So what it began ends here, and what is ready has its turn.
    func settleEarlierInput() {
        if !turnQueue.applying {
            turnQueue.endStep()
            turnQueue.endKey()
        }
        movement.otherInput()
        settleInput()
    }

    /// Run what earlier input still waits for, so that the next one acts on
    /// what the person sees. A press can arrive from a run loop inside a turn,
    /// where nothing may run: its event is appended and runs when the turn ends.
    /// The answer of a service stays behind the press. It could move what the
    /// person has just aimed at.
    func settleInput() {
        closeAnswers()
        guard betweenTurns else { return }
        hearText()
        if !turnQueue.isEmpty { drain() }
    }

    /// Do `body` when AppKit has returned from the callback that reports some
    /// input. It has its place in the queue: after the events before it, and
    /// before the next key or press.
    /// `node` says which window the input was for.
    func afterInput(at node: Node? = nil, _ body: @escaping @MainActor @Sendable () -> Void) {
        guard canTurn() else { return }
        let owner = node.flatMap(window(of:)) ?? activeWindow
        personActs(in: node.flatMap(window(of:)))
        turnQueue.place(QueuedEvent(InputStep(body), in: owner.map(ObjectIdentifier.init)))
        waitForAppKit()
        drainAfterPass()
    }

    /// Input that waits runs when AppKit has returned: with the next job that
    /// needs the queue, and at the latest after the next pass of the main
    /// queue, whatever its jobs do.
    private func drainAfterPass() {
        post {}
        guard !drainsAfterPass else { return }
        drainsAfterPass = true
        MainActorFIFO.shared.afterPass { [weak self] in
            guard let self else { return }
            drainsAfterPass = false
            guard !turnQueue.isEmpty else { return }
            if inCallback { drainAfterPass() } else { drain() }
        }
    }

    /// Something in the queue needs AppKit to return first. What else this
    /// callback sends only takes its place, and posted work runs it all. A
    /// callback inside a turn, a batch or a step returns before that ends.
    private func waitForAppKit() {
        // Between two answers that share a turn, that turn is open and calls nothing.
        let open = answers?.nested == false ? 1 : 0
        if turnDepth == open, syncDepth == 0, !turnQueue.applying, !turnQueue.performing {
            callback = MainActorFIFO.shared.started
        }
    }

    @objc private func popoverOwnerClosed(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let owner = windows.first(where: { $0.window === window }) else { return }
        // One that hides in the Dock closes too, and comes back.
        guard !owner.leavingScreen else { return }
        owner.closedForPopovers = true
        owner.retirePopovers()
    }

    @objc private func childWindowOcclusionChanged(_ notification: Notification) {
        guard let native = notification.object as? NSWindow, ownership.window(for: native) == nil else { return }
        window(for: native)?.updateSurfaceTicking()
    }

    @objc private func sheetEnded(_ notification: Notification) {
        guard let owner = window(for: notification.object as? NSWindow) else { return }
        // AppKit posts this before exposing the next queued sheet.
        post { [weak self, weak owner] in
            owner?.restoreAlertKeys()
            owner?.restoreAlertFocus()
            self?.statusItems.refreshAvailability()
        }
    }

    /// Post work owned by this page in submission order. A body that posts
    /// another has counted it before finishing, even across FIFO batches.
    /// Events that wait run before the body.
    package func post(_ body: @escaping @MainActor @Sendable () -> Void) {
        post(sharingTurn: false, body)
    }

    /// Post work that needs no turn of its own, because it answers requests or
    /// starts jobs. It leaves an open group of answers open, and what it answers
    /// takes its place behind the events that wait.
    func postAnswer(_ body: @escaping @MainActor @Sendable () -> Void) {
        post(sharingTurn: true, body)
    }

    private func post(sharingTurn: Bool, _ body: @escaping @MainActor @Sendable () -> Void) {
        guard !turnQueue.retired else { return }
        pending.begin(.posted)
        MainActorFIFO.shared.post { [weak self, pending] in
            defer {
                pending.end(.posted)
                self?.endLostWaits()
                self?.settleWindowLifecycle()
            }
            if let self, !sharingTurn {
                self.closeAnswers()
                if !self.turnQueue.isEmpty { self.drain() }
            }
            guard self?.canTurn() == true else { return }
            body()
        }
    }

    // MARK: Turns

    func canTurn() -> Bool {
        if halted || engine.dropped { retireTurns() }
        return !turnQueue.retired && !lifecycle.exiting
    }

    func retireTurns() {
        dropServiceDeliveries()
        if let runLoop = Observe.current?.runLoop {
            for event in turnQueue.queued {
                if let input = event.input { runLoop.cancelQueuedInput(input) }
            }
        }
        turnQueue.retire()
        dockTile.clear()
        announcer.reload()
        pendingAnnouncements.removeAll()
        syncedAnnouncements.removeAll()
        announcementNodes.removeAll()
        for owner in documentWindows { endPresentations(owner) }
        pending.cancelAllWaiters()
    }

    func directTurn() -> TurnQueue.Disposition {
        closeAnswers()
        guard canTurn() else { return .dropped }
        if !turnQueue.isEmpty, !inCallback { drain() }
        return turnQueue.sendDirect()
    }

    /// Every event takes its place in the queue at once. `nextTurn` leaves
    /// it there until AppKit has returned from the callback that sent it.
    enum EventOrder { case immediate, nextTurn }

    /// An action is one thing that a person does, and it ends what they were
    /// typing. A passing event leaves the text alone: a report that a view makes
    /// by itself, or a key that the text can use. A report is of no input, so it
    /// doesn't wait for a gesture before it: the next one would then join it in the queue.
    enum EventKind { case action, passing, report }

    func send(_ node: UInt32, _ handler: UInt32, _ payload: [UInt8], as turn: TurnKind = .event,
              sheetID: UInt64? = nil, popoverDismissalID: UInt64? = nil, windowEvent: WindowEvent? = nil,
              textInput: TextInput? = nil, edit: ControlEdit? = nil, event kind: EventKind = .action, order: EventOrder = .immediate,
              passesGestures: Bool = false, asksRows: Bool = false) {
        guard canTurn() else { return }
        let source = kind == .action && windowEvent == nil ? nodes[node].flatMap(appElement(of:)) : nil
        let front = source == nil ? nil : commandWindow
        if kind == .action, windowEvent == nil { personActs(in: sheetID.flatMap(sheetWindow) ?? front ?? nodes[node].flatMap(window(of:))) }
        if kind == .action { endDrafts() }
        let order: EventOrder = committingDrafts ? .nextTurn : order
        var event = QueuedEvent(node: node, handler: handler, payload: payload, sheetID: sheetID,
                                popoverDismissalID: popoverDismissalID, windowEvent: windowEvent, textInput: textInput, edit: edit)
        if node != Wire.effectNode {
            // The app decides about its windows without waiting for a row.
            event.isAction = kind == .action
            event.asksRows = passesGestures || asksRows
            event.isAppCommand = source != nil
            event.fromStatusItem = source == "ui-status-item"
            if windowEvent == nil, !passesGestures, kind != .report { event.window = (front ?? origin(of: event) ?? activeWindow).map(ObjectIdentifier.init) }
            event.input = observeInput(in: event.window, queued: order == .nextTurn)
        }
        switch order {
        case .nextTurn:
            turnQueue.place(event)
            // No callback of AppKit's sends the text that a click ends.
            if !committingDrafts { waitForAppKit() }
            drainAfterPass()
        case .immediate:
            deliver(event, as: turn)
        }
    }

    /// A step is about earlier input. What the person types now comes later.
    private func endDrafts() {
        if !turnQueue.performing { commitDrafts() }
    }

    private func deliver(_ event: QueuedEvent, as kind: TurnKind) {
        closeAnswers()
        guard turnQueue.send(event) == .run else {
            if !inCallback { drain() }
            return
        }
        let previous = observeTick(origin(of: event) ?? primaryWindow)
        defer { endTick(previous) }
        run(event, as: kind)
        drain()
    }

    /// Several events, one engine turn each and in order, with one layout
    /// pass after the last: a pointer move can both leave and enter a view.
    func send(_ events: [QueuedEvent], as kind: TurnKind) {
        closeAnswers()
        guard canTurn(), !events.isEmpty else { return }
        let window = (origin(of: events[0]) ?? activeWindow).map(ObjectIdentifier.init)
        let input = observeInput(in: window)
        if turnQueue.mustWait(in: window) {
            for var event in events {
                event.input = input
                event.window = window
                _ = turnQueue.send(event)
            }
            if !inCallback { drain() }
            return
        }
        let previous = observeTick(origin(of: events[0]) ?? countedWindow)
        defer { endTick(previous) }
        let targets = events.map { nodes[$0.node] }
        for i in events.indices {
            guard canTurn() else { return }
            var event = events[i]
            event.input = input
            let layout = i == events.count - 1
            // An earlier event of the group can remove the element of a later one.
            let mounted = nodes[event.node] === targets[i]
            if !mounted { cancelInput(of: event) }
            if !mounted || !run(event, as: kind, layout: layout), layout {
                // An earlier event can close a presentation and leave its
                // owner with changes that still need their final layout.
                withinTurn { sync() }
            }
        }
        drain()
    }

    /// Ask again about the keys that this batch changed, and say each new
    /// problem once.
    private func checkKeys(menuKeysMoved: Bool) {
        if menuKeysMoved, !turnQueue.retired { findLostMenuKeys() }
        findShadowedKeys(menuKeysMoved: menuKeysMoved)
        guard menuKeysMoved else { return }
        for problem in menuKeyProblems { announceKeyProblem(problem) }
    }

    /// A shortcut is judged when it comes or changes, and when another item
    /// has its key. The menu bar is read once for all of them. Whether an item
    /// is available can change at any time, so a press asks again
    /// (`hiddenShortcut`).
    private func findShadowedKeys(menuKeysMoved: Bool) {
        guard menuKeysMoved && !documentKeys.isEmpty || documentKeys.hasChanged else { return countShortcutVisits() }
        guard let bar = NSApp?.mainMenu else {
            _ = documentKeys.takeChanged()
            return
        }
        let items = Menus.KeyedItems(in: bar)
        let chords = items.changedKeys(since: menuKeys).flatMap(Keymap.chords(typing:))
        for window in windows { documentKeys.menuChanged(chords, in: window) }
        menuKeys = items
        menuKeys.letGo()
        for key in documentKeys.takeChanged() { findShadowedKey(on: key, among: items) }
        countShortcutVisits()
    }

    private func addWork(in target: WindowHost? = nil, _ update: (inout WorkCounters) -> Void) {
        if let owner = target ?? countedWindow {
            update(&owner.work)
        } else {
            update(&pendingTurnWork)
        }
    }

    private func countShortcutVisits() {
        let visits = documentKeys.takeVisits()
        addWork { $0.shortcutVisit += visits }
    }

    func announceKeyProblem(_ problem: String) {
        if announcedKeyProblems.insert(problem).inserted { say("\(problem).") }
    }

    private func nativeInput() -> (Observe, ObserveRunLoop, NSEvent, WindowHost)? {
        guard let session = Observe.current, session.recordsInput, let runLoop = session.runLoop,
              specSteps == nil, let event = runLoop.dispatchedInput, event.windowNumber > 0,
              let window = windows.first(where: { $0.window.windowNumber == event.windowNumber }) else { return nil }
        return (session, runLoop, event, window)
    }

    private func observeInput(in target: ObjectIdentifier?, queued: Bool = false) -> Int64? {
        let queued = queued || turnQueue.mustWait(in: target)
        // The event that AppKit dispatches now is a later one.
        if let keptInput { return keptInput.cause?.claim(queued: true) }
        guard let (session, runLoop, event, window) = nativeInput() else { return nil }
        return runLoop.send(event, window: window.observationID, at: session.now(), queued: queued, id: session.nextID)
    }

    func deferInput(in native: NSWindow?, wheel event: NSEvent? = nil) -> ObserveRunLoop.DeferredInput? {
        guard let session = Observe.current, session.recordsInput, let runLoop = session.runLoop,
              specSteps == nil, let current = runLoop.dispatchedInput, let native,
              let window = window(for: native) else { return nil }
        if let event {
            guard event === current, event.type == .scrollWheel else { return nil }
        } else {
            guard current.windowNumber == native.windowNumber,
                  current.type == .leftMouseDown || current.type == .leftMouseUp || current.type == .keyDown else { return nil }
        }
        return runLoop.deferInput(current, window: window.observationID, at: session.now(), id: session.nextID)
    }

    /// The window of the input that an event comes from. Nil for the answer of a service.
    private func inputWindow(of event: QueuedEvent) -> WindowHost? {
        guard event.service == nil else { return nil }
        if let id = event.window { return windows.first { ObjectIdentifier($0) == id } }
        return origin(of: event)
    }

    /// The window that an event is from. What its turn asks for opens there.
    func origin(of event: QueuedEvent) -> WindowHost? {
        if let id = event.sheetID { return sheetWindow(id: id) }
        if event.isAppCommand, let front = windows.first(where: { ObjectIdentifier($0) == event.window }) ?? activeWindow { return front }
        return nodes[event.node].flatMap(window(of:))
    }

    @discardableResult
    private func run(_ event: QueuedEvent, as kind: TurnKind, layout: Bool = true) -> Bool {
        if event.windowEvent != nil, !canDeliverWindowEvent(event) {
            ignored(event, .surfaceUnavailable)
            return false
        }
        if let id = event.sheetID, sheetWindow(id: id) == nil {
            ignored(event, .surfaceUnavailable)
            return false
        }
        if let id = event.popoverDismissalID, !windows.contains(where: { owner in
            owner.popovers.contains { $0.canDeliverDismissal(id) }
        }) {
            ignored(event, .surfaceUnavailable)
            return false
        }
        if let input = event.textInput { recordEdit(input, handler: event.handler) }
        if event.isAction, event.windowEvent == nil { answersQuit(in: origin(of: event)) }
        // Text that is still being typed is input too, though it is no action.
        if event.isAction && event.windowEvent == nil || event.textInput != nil { takesAnswerBack(event) }
        var event = event
        if let edit = event.edit {
            guard let value = edit.change(edit.control.value(of: edit.attr)) else {
                ignored(event, .nothingLeft)
                return false
            }
            event.payload = event.payload.isEmpty ? Array(edit.payload(value).utf8) : [value == "true" ? 1 : 0]
            beginEdit(edit, value, handler: event.handler)
        }
        let previous = hearing
        hearing = (event.textInput?.node as? Node).map { ($0, String(decoding: event.payload, as: UTF8.self)) }
        defer { hearing = previous }
        timed(kind, layout: layout, event: event) {
            engine.event(node: event.node, handler: event.handler, payload: event.payload)
        }
        return true
    }

    /// Why something that a person did has no meaning any more.
    enum IgnoredInput: String {
        case elementLeft = "its element left the page"
        case surfaceUnavailable = "its window, sheet or popover closed or changed"
        case notLoaded = "its row did not load"
        case noTarget = "nothing that has the focus takes it any more"
        case questionChanged = "the alert asks something else now"
        case nothingLeft = "what it was for is gone"
        case unavailable = "it is not available any more"
        case cannotSelect = "the app does not let anyone select it any more"
    }

    /// Record input that the app does not hear, so that a capture and a spec
    /// can tell. A value that changes continuously is no single action.
    func ignore(_ type: String, _ reason: IgnoredInput, in owner: WindowHost?) {
        guard !["hover", "window", "window-state", "shader", "size", "surface-scroll", "surface-zoom", "surface-hover", "picture-failed"].contains(type) else { return }
        #if HOST_TEST
        if type == "keydown" { keysIgnored += 1 }
        #endif
        addWork(in: owner) { $0.inputIgnored += 1 }
        Observe.current?.log("notice", "Ignored \(type): \(reason.rawValue).")
    }

    private func ignored(_ event: QueuedEvent, _ reason: IgnoredInput, at node: Node? = nil, in owner: WindowHost? = nil,
                         type knownType: String? = nil) {
        cancelInput(of: event)
        // The control still shows what the app won't hear.
        if let node = event.textInput?.node as? Node { updateText(node) }
        if let edit = event.edit, let node = edit.control as? Node { settling(node, hadTurn: true) }
        guard event.service == nil, event.node != Wire.effectNode, event.windowEvent?.name != "activate" else { return }
        let node = node ?? nodes[event.node]
        var type = knownType ?? event.windowEvent?.name
        if type == nil {
            node?.walk { inner in
                if type == nil { type = inner.listeners.first { $0.value.handler == event.handler }?.key }
            }
        }
        ignore(type ?? "an event", reason, in: owner ?? node.flatMap { window(of: $0) })
    }

    private func cancelInput(of event: QueuedEvent) {
        if let input = event.input { Observe.current?.runLoop?.cancelQueuedInput(input) }
    }

    /// The events that wait, one turn each. Answers of services that follow one
    /// another share a turn, which ends before anything else has one.
    func drain() {
        guard !turnQueue.applying, !turnQueue.performing else { return }
        callback = nil
        var ticking = false, previous: ObserveTick?
        let wasDraining = isDraining
        isDraining = true
        func endTicking() {
            if ticking { endTick(previous) }
            ticking = false
        }
        defer {
            endTicking()
            isDraining = wasDraining
            showEditsAgain()
            showLateControls()
            endLostWaits()
            settleWindowLifecycle()
        }
        while true {
            let next = canTurn() ? turnQueue.next : nil
            let front = NSApp.keyWindow, outer = inputHeard
            inputHeard = next.flatMap(inputWindow)
            defer {
                if let now = NSApp.keyWindow, now !== front { keysFollow(to: now) }
                inputHeard = outer
            }
            if let next, let delivery = next.service {
                if let answers, delivery.alone || answers.loads != isLoad(delivery.request) {
                    closeAnswers()
                    continue
                }
                // The group can outlive this call, and has a tick of its own.
                endTicking()
                _ = turnQueue.drain()
                // Cancel and teardown remove queued frames before this point.
                precondition(canDeliver(delivery))
                collect(next, delivery)
            } else if answers != nil, next != nil || !answersStayOpen {
                // The commands of the group can send events, and can take away
                // the element that the next one is for.
                closeAnswers()
            } else if next != nil, let event = turnQueue.drain() {
                if let step = event.step, step.givesKey {
                    endTicking()
                    turnQueue.beginKey()
                    hideEdits()
                    showLateControls()
                    step.body()
                    // AppKit has returned, as before the next key that a person presses.
                    settleInput()
                    turnQueue.endKey()
                    continue
                }
                if let step = event.step {
                    showLateControls()
                    turnQueue.beginStep()
                    step.body()
                    turnQueue.endStep()
                    continue
                }
                if !ticking, observation?.isInCurrentRunLoop != true, Observe.current != nil {
                    previous = observeTick(origin(of: event) ?? countedWindow)
                    ticking = true
                }
                run(event, as: .event)
            } else {
                return
            }
        }
    }

    // MARK: Answers that share a turn

    /// An answer has its place in the queue, and runs now unless AppKit has to
    /// return first.
    func drainAnswers() {
        if !inCallback { drain() }
    }

    /// Whether more answers can follow now.
    private var answersStayOpen: Bool { answers?.nested == false && answerTurns.staysOpen }

    /// Answers that `body` gives share turns, at most `limit` in each, or as many as
    /// other answers.
    package func answeringTogether(limit: Int? = nil, _ body: () -> Void) {
        let previous = answerTurns.beginTogether(limit)
        body()
        if answerTurns.endTogether(previous) { closeAnswers() }
        guard !answerTurns.staysOpen else { return }
        if !turnQueue.isEmpty, !inCallback { drain() }
    }

    /// Answers that a timer of the run loop gives share a turn that ends with
    /// `body`. A timer can fire in a run loop that a job of the main queue runs,
    /// and what it answers must not wait for the end of that job.
    func answeringFromTimer(_ body: () -> Void) {
        answeringTogether(body)
        guard !answerTurns.isGiving else { return }
        closeAnswers()
        if !turnQueue.isEmpty, !inCallback { drain() }
    }

    /// Run the handler of one answer. The first one of a group begins the turn.
    /// `closeAnswers` ends it: the engine then refreshes once what they all
    /// wrote, and the window is laid out once.
    private func collect(_ event: QueuedEvent, _ delivery: ServiceDelivery) {
        if answers == nil {
            let nested = turnDepth > 0 || syncDepth > 0 || observation?.isInCurrentRunLoop == true
            let previous = nested ? nil : observeTick(countedWindow)
            let turn = beginTurn(delivery.timer ? .timer : .event, event: event)
            answers = AnswerGroup(turn: turn, previous: previous, nested: nested, loads: isLoad(delivery.request))
            answerTurns.open(endsWithPass: !nested && MainActorFIFO.shared.atEndOfPass { [weak self] in
                guard let self else { return }
                closeAnswers()
                if !turnQueue.isEmpty { drain() }
            })
        }
        turnQueue.collect()
        answers?.members.append(event)
        answers?.causes.append(delivery.request)
        answers?.payloadBytes += event.payload.count
        if delivery.last {
            requests.collectedLast(delivery.request)
            dropServiceDeliveries(for: delivery.request)
        }
        callEngine(in: answers!.turn) {
            engine.collect(request: delivery.request.id, record: event.payload, handles: delivery.handles)
        }
        if delivery.alone { requests.heard(delivery.request) }
        if answerTurns.join() || delivery.alone { closeAnswers() }
    }

    /// End the turn that the collected answers share. Every other turn does
    /// this first, because the engine accepts nothing else before it.
    func closeAnswers() {
        guard let group = answers, !turnQueue.applying else { return }
        precondition(!callingEngine, "an answer's handler cannot end its group")
        answers = nil
        answerTurns.close()
        settling = group.members
        turnQueue.settle()
        let batch = callEngine(in: group.turn) { halted ? [] : engine.settle() }
        requests.answering(group.causes) { endTurn(group.turn, batch: batch, answers: group) }
        if !group.nested { endTick(group.previous) }
    }

    /// The answers of a group that its own commands did not cancel are
    /// delivered. An answer can cancel the request of a later one: the engine
    /// then drops that one, and its request is no longer in flight here.
    private func finishAnswers() {
        var delivered = settling
        settling = CountedQueue()
        for answer in delivered.all() {
            guard let delivery = answer.service, requests.contains(delivery.request) else { continue }
            finishDelivery(delivery, payload: answer.payload)
        }
        let visits = delivered.takeVisits() + turnQueue.takeVisits()
        addWork { $0.queueVisit += visits }
    }

    enum InputSource {
        case native
        case deferred(ObserveRunLoop.DeferredInput?)
    }

    /// What the person puts in a sheet keeps the app open, but another tab and an
    /// open section only show something else. Not all of it has a turn as an action, so it
    /// takes back an answer to a quit here too.
    func noteEdit(_ type: String, at node: Node, in owner: WindowHost?) {
        guard let owner, ["input", "change", "commit", "edit-departure", "typing", "drop", "paste"].contains(type),
              node.name != "ui-disclosure", node.attrs["tabs"] == nil else { return }
        if owner.sheetID != nil { owner.wasEdited = true }
        lifecycle.changed((owner.sheetOwner ?? owner).windowID)
    }

    /// Dispatch an AppKit event of `type` at `target`: the nearest element at
    /// or above it that listens for `type` handles it, routed through the
    /// nearest node at or above that element with an engine id.
    func dispatch(_ type: String, at target: Node, text: String = "", flag: Bool = false, size: (UInt32, UInt32) = (0, 0),
                  input: InputSource = .native, textInput: TextInput? = nil, edit: ControlEdit? = nil,
                  recordsEdit: Bool = true, event kind: EventKind = .action, order: EventOrder = .immediate) {
        if !lostEdits.isEmpty, answersLostEdit(type, at: target, text: text) { return }
        if target.id == nil, drivenQuitAlert?.answers(target) == true { return }
        guard let owner = window(of: target) else {
            var heard = false
            var cursor: Node? = target
            while let node = cursor, !heard { heard = node.listeners[type] != nil; cursor = node.parent }
            if heard { ignore(type, .elementLeft, in: nil) }
            return
        }
        var cursor: Node? = target
        while let node = cursor, window(of: node) === owner {
            if let listener = node.listeners[type] {
                guard let id = route(node) else { return ignore(type, .elementLeft, in: owner) }
                if recordsEdit { noteEdit(type, at: node, in: owner) }
                let payload: [UInt8]
                switch listener.kind {
                case 10: payload = [0, 0]  // Click: no modifiers, not a link
                case 5: payload = [flag ? 1 : 0]  // OpenState
                case 7:  // Size
                    var bytes: [UInt8] = []
                    Wire.putU32(&bytes, size.0)
                    Wire.putU32(&bytes, size.1)
                    payload = bytes
                default: payload = Array(text.utf8)  // Text
                }
                switch input {
                case .native:
                    send(id, listener.handler, payload, sheetID: owner.sheetID, textInput: textInput, edit: edit, event: kind, order: order,
                         passesGestures: type == "window",
                         // The input behind it waits for what this asks a worker.
                         asksRows: type == "gesture" && node.attrs["view-order"] == nil)
                case let .deferred(cause):
                    guard canTurn() else { return }
                    if kind == .action { endDrafts() }
                    // A gesture waits for the rows that this event asks for.
                    let window = type == "window" ? nil : ObjectIdentifier(owner)
                    let input = cause?.claim(queued: turnQueue.mustWait(in: window))
                    var event = QueuedEvent(node: id, handler: listener.handler, payload: payload, input: input, sheetID: owner.sheetID)
                    event.window = window
                    event.asksRows = type == "window"
                    deliver(event, as: .event)
                }
                return
            }
            cursor = node.parent
        }
    }

    /// The menu bar or the status item that has the node. They belong to the app and
    /// not to the window that declares them.
    private func appElement(of node: Node) -> String? {
        var cursor: Node? = node
        while let current = cursor {
            if current.name == "ui-menu-bar" || current.name == "ui-status-item" { return current.name }
            cursor = current.parent
        }
        return nil
    }

    /// Whether the menu bar and the app's status items wait for a sheet or an alert, of
    /// the window that a command is for or of the one that declares them.
    func refusesCommands(at node: Node) -> Bool {
        let owners = [commandWindow, window(of: node)].compactMap { $0 }
        if owners.isEmpty { return documentWindows.isEmpty }
        return owners.contains { owner in
            owner.sheetOwner != nil || owner.attachedSheet != nil
                || owner.drivenSheet != nil || owner.drivenAlert != nil || owner.alertFocusHeld
        }
    }

    /// The engine id an event at `node` is routed through: the nearest node
    /// at or above it with one (a row template's clones have none).
    func route(_ node: Node) -> UInt32? {
        var cursor: Node? = node
        while let c = cursor, c.id == nil { cursor = c.parent }
        // The engine can have given the id of a removed node to another.
        guard let id = cursor?.id, nodes[id] === cursor else { return nil }
        return id
    }

    /// Run one engine call and apply its batch, laying the window out unless
    /// `layout` is false (a later turn will); `ROC_TRACE=1` reports how long
    /// each half took, and `ROC_BENCH=1` records each phase (Bench.swift).
    func timed(_ kind: TurnKind = .event, layout: Bool = true,
               event: QueuedEvent? = nil, handles: Bool = false, _ call: () -> [UInt8]) {
        let turn = beginTurn(kind, layout: layout, event: event, handles: handles)
        endTurn(turn, batch: callEngine(in: turn, call))
    }

    /// A turn that has begun. Its engine calls are measured with
    /// `callEngine(in:)`, and `endTurn` applies its one batch.
    private struct RunningTurn {
        let kind: TurnKind
        let layout: Bool
        let event: QueuedEvent?
        let handles: Bool
        let tick: ObserveTick?
        let turn: ObserveTick.Turn?
        let previousWindow: WindowHost?
        let previousEvent: QueuedEvent?
        let previousInput: Int64?
        /// The number of the last request before this turn, and the last ticket.
        let requests: (sent: UInt64, waiting: UInt64)
        let suspended: SuspendedWork
    }

    /// Service answers that share a turn.
    private struct AnswerGroup {
        let turn: RunningTurn
        let previous: ObserveTick?
        /// Whether it began inside another turn, which it cannot outlive.
        let nested: Bool
        /// Whether its answers are those of the rows of a list.
        let loads: Bool
        var members = CountedQueue()
        /// The requests of the members, which what the turn asks for comes from.
        var causes: [ServiceRequest] = []
        var payloadBytes = 0
    }

    private func beginTurn(_ kind: TurnKind, layout: Bool = true, event: QueuedEvent?, handles: Bool = false) -> RunningTurn {
        precondition(answers == nil, "the open group of answers must end first")
        let suspended = enterTurn()
        let previousWindow = eventWindow
        eventWindow = event.flatMap(origin(of:))
        let previousEvent = turnEvent
        turnEvent = event
        let tick = observation
        let previousInput = tick?.input
        tick?.input = event?.input
        let turn = tick?.beginTurn(ObserveTick.turnKind(event, handles: handles))
        probes.report(at: turn?.uptime) { $0.turnBegan(kind, at: $1) }
        addWork { $0.rocTurn += 1 }
        return RunningTurn(kind: kind, layout: layout, event: event, handles: handles, tick: tick, turn: turn,
                           previousWindow: previousWindow, previousEvent: previousEvent, previousInput: previousInput, requests: (requests.latest, waiting.latest), suspended: suspended)
    }

    private func callEngine<Result>(in running: RunningTurn, _ call: () -> Result) -> Result {
        let event = running.event
        return Signposts.measure(.turn(id: running.turn?.id ?? 0,
                                       kind: ObserveTick.turnKind(event, handles: running.handles).rawValue,
                                       node: event?.node ?? 0, handler: event?.recipient ?? 0)) {
            callEngine(call)
        }
    }

    private func endTurn(_ running: RunningTurn, batch: [UInt8], answers group: AnswerGroup? = nil) {
        let tick = running.tick, turn = running.turn
        probes.report { $0.engineReturned(batchBytes: batch.count, at: $1) }
        let engineCPU = tick.map { _ in HostClock.threadCPU() }
        tick?.engineReturned()
        let observedEnd = tick.map { tick in
            if let captureProbe, captureProbe.session === tick.session { return captureProbe.engineDone }
            return tick.session.now()
        }
        if let tick, let input = tick.input, let turn, let observedEnd {
            tick.session.runLoop?.engineEnded(input: input, turn: turn.id, at: observedEnd)
        }
        let readers = engine.takeReadersTested()
        addWork { $0.readersTested += readers }
        pageHandles.flushRouteTraces()
        var totals: [UInt8: CommandTotals] = [:]
        LayoutCounts.charging(countedWindow) {
            totals = applyBatch(batch, layout: running.layout, mount: running.kind == .mount)
        }
        let ended = tick.map { _ in HostClock.now() }
        if let tick, let turn, let observedEnd, let ended {
            let applied = captureProbe?.session === tick.session ? captureProbe?.appliedAt : nil
            tick.finishTurn(turn, engineDone: observedEnd, engineCPU: engineCPU, event: running.event, handles: running.handles,
                            answers: group?.members.count ?? 0,
                            payloadBytes: group?.payloadBytes,
                            bytes: batch.count, readers: readers, layout: running.layout, totals: totals, appliedAt: applied, endedAt: ended)
        }
        probes.report(at: ended) { $0.turnEnded(at: $1) }
        tick?.input = running.previousInput
        eventWindow = running.previousWindow
        turnEvent = running.previousEvent
        followLoads(after: running.requests, askedBy: running.event.flatMap { $0.asksRows ? $0.node : nil },
                    answered: group?.members)
        leaveTurn(running.suspended)
    }

    /// Layout may synchronously run another turn after the engine has
    /// returned. Teardown waits for those nested turns and layouts to finish.
    func withinTurn(_ perform: () -> Void) {
        let suspended = enterTurn()
        perform()
        leaveTurn(suspended)
    }

    private typealias SuspendedWork = [(WindowHost, WindowHost.WorkSpan)]

    private func enterTurn() -> SuspendedWork {
        turnDepth += 1
        let suspended = !trackingWork ? [] : windows.compactMap { window in
            window.suspendSyncWork().map { (window, $0) }
        }
        if trackingWork, turnDepth == 1 {
            for window in windows { recordIdleWork(of: window, turnBegan: true) }
        }
        return suspended
    }

    private func leaveTurn(_ suspended: SuspendedWork) {
        for (window, span) in suspended { window.resumeSyncWork(span) }
        if trackingWork, turnDepth == 1 {
            for window in windows { window.collectWork() }
        }
        turnDepth -= 1
        finishTurnOrSync()
    }

    /// Take the work that services counted on their own threads. It belongs
    /// to the main window, since a service serves the app, and to no update,
    /// whenever it arrives.
    func collectServiceWork() {
        guard let serviceTable, let main = documentWindows.first ?? closingWindow else { return }
        var work = WorkCounters()
        for handler in serviceTable.handlers { handler.takeWork(into: &work) }
        serviceWork.add(work)
        // How often the host wakes for nothing depends on the Mac, and says
        // nothing about a step of a spec.
        work.wakeWithoutTurn = 0
        main.addWorkOutsideUpdates(work)
    }

    /// Close `window`'s idle work where a turn, or an update outside one,
    /// begins. A running turn's own work belongs to its update instead.
    func recordIdleWork(of window: WindowHost, turnBegan: Bool = false) {
        guard turnBegan || turnDepth == 0 else { return }
        var (idle, sizes) = window.takeIdleWork()
        if window === documentWindows.first ?? closingWindow {
            collectServiceWork()
            idle.add(serviceWork)
            serviceWork = WorkCounters()
        }
        guard let session = observation?.session ?? Observe.current else { return }
        session.recordIdle(window: window.observationID, work: idle)
        if !sizes.isEmpty { session.recordSizeRequests(window: window.observationID, at: session.now(), sizes.rows) }
    }

    func callEngine<Result>(_ call: () -> Result) -> Result {
        precondition(!callingEngine, "cannot enter a running page engine")
        callingEngine = true
        defer { callingEngine = false }
        return call()
    }

    // MARK: The batch

    func applyBatch(_ batch: [UInt8], layout: Bool, mount: Bool = false) -> [UInt8: CommandTotals] {
        guard !turnQueue.retired else {
            settling = CountedQueue()
            probes.report { $0.batchApplied(commands: 0, nodesChanged: 0, at: $1) }
            return [:]
        }
        addWork { $0.commandBytes += Int64(batch.count) }
        // File handles Roc released during the call are dropped once the
        // batch, whose commands may still name them, has been applied.
        defer { releaseHandles() }
        let tick = observation
        // The first document may not exist until we see the root command.
        // Attribute the batch to the windows which take part in this sync.
        func recordBatch() {
            if trackingWork {
                for window in windows { window.syncChanges.addBatch(bytes: batch.count, mount: mount) }
            }
        }
        guard !batch.isEmpty else {
            if mount, documentWindows.isEmpty { updateWindowDeclaration() }
            recordBatch()
            reconcileText()
            finishAnswers()
            probes.report { $0.batchApplied(commands: 0, nodesChanged: 0, at: $1) }
            // An earlier attribute can require layout without marking an owner dirty.
            if layout { sync() }
            return [:]
        }
        let commandTurn = tick?.session.recordsCommands == true ? tick?.session.currentTurn ?? 0 : 0
        var commands: [UInt8: CommandTotals] = [:]
        var commandCount = 0
        let dirtyBefore = dirty.count
        turnQueue.beginApply()
        var r = Reader(batch)
        let flags = r.u8()
        if flags > 1 { fatal("unknown batch flags \(flags)") }
        var acknowledge = false
        var opportunities: [UInt64] = []
        var menuKeysMoved = false
        while !r.done, !turnQueue.retired {
            let commandStart = r.at
            commandCount += 1
            let op = r.u8()
            switch op {
            case 1: // INST node parent before tpl holes...
                let id = r.u32(), parent = r.u32(), before = r.u32(), tpl = r.u32()
                guard let template = templates[tpl] else { fatal("INST of unknown template \(tpl)") }
                let into = before == 0 ? node(parent) : (node(before).parent ?? node(parent))
                let row: Node
                if into.view is RowContainer, template.deferrable {
                    // A list row is only its hole values until the table
                    // first shows it (`materialize`), so a list of a million
                    // rows holds a million small nodes, not their trees.
                    row = Node(template.root.kind)
                    row.attrs = template.root.attrs
                    row.listeners = template.root.listeners
                    var values: [String?] = []
                    for hole in template.holes {
                        switch hole.kind {
                        case 1, 6: values.append(r.str())
                        case 2: values.append(r.presence())
                        default: values.append(nil)
                        }
                    }
                    row.lazy = LazyRow(template: template, values: values)
                    row.id = id
                    nodes[id] = row
                } else {
                    row = template.root.clone()
                    row.id = id
                    nodes[id] = row
                    for hole in template.holes {
                        var target = row
                        for index in hole.path { target = target.children[index] }
                        row.holes.append(Node.Target(node: target, attr: hole.attr))
                        switch hole.kind {
                        case 1: target.text = r.str()
                        case 2: setAttr(target, hole.attr!, r.presence(), record: false)
                        case 3: break
                        case 4: let pid = r.u32(); target.id = pid; nodes[pid] = target
                        case 5: bindReference(r.u32(), to: target)
                        case 6: setAttr(target, hole.attr!, r.str(), record: false)
                        default: fatal("unknown hole kind \(hole.kind)")
                        }
                    }
                }
                insert(row, parent: parent, before: before, template: template)
                for path in template.documentKeys {
                    documentKeys.mounted(path.reduce(row) { $0.children[$1] }, asksMenu: true)
                }
                row.documentWindow?.canBeTab(besideRowsOf: tpl)
            case 2: // TEXT node hole str
                let row = node(r.u32()), hole = Int(r.u8())
                if let lazy = row.lazy {
                    lazy.values[hole] = r.str()
                    recordNodeWrite(row)
                } else {
                    let target = row.holes[hole].node
                    target.text = r.str()
                    Menus.Mirror.validatePlacement(target)
                    ToolbarDelegate.validatePlacement(target)
                    recordNodeWrite(target)
                    markText(target)
                }
            case 3: // HATTR node hole presence [value]
                let row = node(r.u32()), index = Int(r.u8())
                setHoleAttr(row, at: index, expectedKind: 2, value: r.presence())
            case 4: // MOVE node before
                let n = node(r.u32()), before = r.u32()
                guard let parent = n.parent else { break }
                n.detach()
                parent.insert(n, before: before == 0 ? nil : node(before))
                if let name = parent.name, Menus.elementNames.contains(name) { menuMirror.mark(parent) }
                window(of: parent)?.toolbar.mark(parent)
                (parent.view as? RowContainer)?.rowModel.moved(n, in: parent)
                recordNodeWrite(n)
                markChildren(parent, structure: true)
            case 5: // REMOVE node
                remove(node(r.u32()))
            case 6: // CLEAR parent site
                let parent = node(r.u32()); _ = r.u32()
                let children = parent.children
                for child in children { leavesPlace(child) }
                for child in children { forget(child) }
                parent.removeAllChildren()
                if let name = parent.name, Menus.elementNames.contains(name) { menuMirror.mark(parent) }
                window(of: parent)?.toolbar.mark(parent)
                (parent.view as? RowContainer)?.rowModel.cleared()
                markChildren(parent, structure: !children.isEmpty)
            case 7: // TEMPLATE tpl len bytes
                let tpl = r.u32()
                templates[tpl] = Host.decodeTemplate(r.raw(Int(r.u32())))
            case 8: // ELEM node parent before name container
                let id = r.u32(), parent = r.u32(), before = r.u32(), name = r.expandedName()
                _ = r.u8()
                let n = Node(.element(name))
                n.id = id
                nodes[id] = n
                insert(n, parent: parent, before: before, createView: true)
            case 9: // ATTR node name presence [value]
                let n = node(r.u32()), name = r.expandedName()
                setAttr(n, name, r.presence())
            case 10: // TEXTNODE node parent before text
                let id = r.u32(), parent = r.u32(), before = r.u32()
                let n = Node(.text)
                n.id = id
                n.text = r.str()
                nodes[id] = n
                insert(n, parent: parent, before: before)
            case 11: // LISTEN node handler type kind policies
                let n = node(r.u32()), handler = r.u32(), type = r.str(), kind = r.u8()
                let policies = r.u32()
                let before = n.listeners[type]?.handler
                n.listen(type, handler: handler, kind: kind, policies: policies)
                if n.hearsDocument(type) { documentKeys.mounted(n, asksMenu: type == "keydown" && before != handler) }
                if type == "size", let surface = n.view as? DrawingSurface { surface.sizeListenerAdded() }
                recordNodeWrite(n)
            case 12: // SETTEXT node text
                let n = node(r.u32()), t = r.str()
                if case .element = n.kind {
                    for child in n.children { forget(child) }
                    n.removeAllChildren()
                    let t2 = Node(.text); t2.text = t; n.append(t2)
                    Menus.Mirror.validatePlacement(t2)
                    ToolbarDelegate.validatePlacement(t2)
                    window(of: n)?.toolbar.mark(n)
                    recordNodeWrite(t2)
                    markChildren(n, structure: true)
                } else {
                    n.text = t
                    Menus.Mirror.validatePlacement(n)
                    ToolbarDelegate.validatePlacement(n)
                    markText(n)
                }
                recordNodeWrite(n)
            case 14: // CANCEL id
                let id = r.u64()
                trace("CANCEL id \(id)")
                cancelEffect(id: id)
            case 18: // REF op node ...
                let op = r.u8(), id = r.u32()
                switch op {
                case 6: _ = r.raw(3)
                case 7: for _ in 0..<2 { if r.u8() == 3 { _ = r.u32() } }; _ = r.u8()
                default: break
                }
                if let operation = KeyFocus.Operation(wire: op), let target = refs[id] ?? nodes[id] {
                    if let owner = window(of: target) {
                        if target.name == "ui-window" {
                            if operation == .focus { requestedFront = owner }
                        } else {
                            owner.requestFocus(target, operation)
                        }
                    }
                }
            case 21: // PROP node prop value
                let n = node(r.u32()), prop = r.u8(), value = r.str()
                setAttr(n, Host.propertyName(prop), value)
            case 22: // HPROP node hole value
                let row = node(r.u32()), index = Int(r.u8())
                setHoleAttr(row, at: index, expectedKind: 6, defaultAttr: "value", value: r.str())
            case 23: // RELEASE node
                _ = r.u32()
            case 24: // TRANSITION n types
                for _ in 0..<r.u32() { _ = r.str() }
            case 25: // GUARD on
                lifecycle.guardOn = r.u8() != 0
            case 26: // COMMENT node parent before data
                let id = r.u32(), parent = r.u32(), before = r.u32()
                _ = r.str()
                let n = Node(.comment)
                n.id = id
                nodes[id] = n
                insert(n, parent: parent, before: before)
            case 28: // STARTUP mode entry
                _ = r.u8(); _ = r.u32()
            case 29: // STARTUP_ACK
                acknowledge = true
            case 30: // STARTUP_COMPLETE
                break
            case 31: // OPPORTUNITY action generation
                let action = r.u8(), generation = r.u64()
                if action == 1 { opportunities.append(generation) }
            case 32: // SERVICE_FX id kind progress_ms handles body
                let id = r.u64(), kind = r.u16(), progressMS = r.u32()
                trace("SERVICE_FX id \(id) kind \(Int(kind))")
                var envelope = serviceEnvelope(&r)
                effect(id: id, kind: kind, progressMS: progressMS, handles: envelope.handles, &envelope.body)
            case 33: // SERVICE_CMD kind handles body
                let kind = r.u16()
                var envelope = serviceEnvelope(&r)
                serviceCommand(kind: kind, handles: envelope.handles, &envelope.body)
            case 34: // SERVICE_WAIT ticket kind progress_ms handles body
                let ticket = r.u64(), kind = r.u16(), progressMS = r.u32()
                trace("SERVICE_WAIT ticket \(ticket) kind \(Int(kind))")
                var envelope = serviceEnvelope(&r)
                waitForSlot(ticket: ticket, kind: kind, progressMS: progressMS, handles: envelope.handles, &envelope.body)
            case 35: // SERVICE_SEND ticket id
                let ticket = r.u64(), id = r.u64()
                trace("SERVICE_SEND ticket \(ticket) id \(id)")
                sendWaiting(ticket: ticket, id: id)
            case 36: // SERVICE_DROP ticket
                let ticket = r.u64()
                trace("SERVICE_DROP ticket \(ticket)")
                dropWaiting(ticket: ticket)
            case 37: // NOTICE text
                say(r.str())
            case 38: // UNLISTEN node type
                let n = node(r.u32()), type = r.str()
                let wasDoc = n.hearsDocument(type)
                guard let removed = n.listeners.removeValue(forKey: type) else { break }
                recordNodeWrite(n)
                if wasDoc {
                    if !n.hearsDocument("keydown") && !n.hearsDocument("keyup") {
                        if let key = documentKeys.released(n) {
                            shortcutProblems.removeValue(forKey: key.order)
                            shadowedShortcuts.removeValue(forKey: key.order)
                        }
                    } else {
                        documentKeys.changed(n, asksMenu: type == "keydown")
                    }
                }
                if type == "hover" || type == "surface-hover" {
                    if n.listeners["hover"] == nil && n.listeners[SurfaceInput.hover.rawValue] == nil {
                        window(of: n)?.forgetHover(n)
                    }
                    if type == "surface-hover", let surface = n.view as? DrawingSurface {
                        surface.clearHover()
                    }
                }
                if type == "surface-pointer", let surface = n.view as? DrawingSurface {
                    surface.clearPress()
                }
                if type == "size", let surface = n.view as? DrawingSurface {
                    surface.sizeListenerRemoved()
                }
                if let id = n.id {
                    for event in turnQueue.forget(node: id, handler: removed.handler) {
                        ignored(event, .nothingLeft, at: n, in: window(of: n), type: type)
                    }
                }
            default:
                fatal("command \(op) is not supported by this host")
            }
            if commandTurn != 0 {
                commands[op, default: CommandTotals()].count += 1
                commands[op, default: CommandTotals()].bytes += r.at - commandStart
            }
        }
        if turnQueue.retired { changedFonts = [] } else {
            spreadFonts()
            menuKeysMoved = Observe.first("menus") { menuMirror.rebuildMarked() }
            // The page can open its first window after this, or none at all.
            let insertions = menuMirror.takeInsertions()
            addWork { $0.menuItemInsert += insertions }
            updateWindowDeclaration()
            // Every window and sheet of the batch has its node now.
            documentKeys.file { self.window(of: $0) }
            countShortcutVisits()
            recordBatch()
            Observe.first("toolbar") { for window in windows { window.toolbar.reconcile() } }
            if Menus.showFind(windows.contains { $0.toolbar.hasSearch }) { menuKeysMoved = true }
            if Menus.showPanes(sidebar: windows.contains { $0.panes?.has("sidebar") == true },
                               inspector: windows.contains { $0.panes?.has("inspector") == true }) { menuKeysMoved = true }
            reconcileText()
        }
        passFocusOn()
        let accessibilityChanges = reconcileSurfaceAccessibility()
        // Freeze this batch before a layout or probe calls into another turn.
        announcer.endBatch { pendingAnnouncements.append(($0, $1, $2)) }
        finishAnswers()
        turnQueue.endApply()
        serviceTable[8]?.batchApplied()
        if !unheardText.isEmpty { hearTextLater() }
        // The engine accepts no other event before this one, and layout can send some.
        if acknowledge { turnQueue.acknowledge() }
        probes.report { $0.batchApplied(commands: commandCount, nodesChanged: max(0, dirty.count - dirtyBefore), at: $1) }
        guard !turnQueue.retired else { return commands }
        if layout { sync() }
        if !turnQueue.retired {
            for surface in accessibilityChanges { surface.postAccessibilityLayoutChanged() }
        }
        // Both ask what the window can do, which the batch has now declared.
        checkKeys(menuKeysMoved: menuKeysMoved)
        for generation in opportunities {
            post { [weak self] in
                guard let self, self.canTurn() else { return }
                var payload: [UInt8] = [255]
                Wire.putU64(&payload, generation)
                self.send(EngineInstance.effectNode, 0, payload, event: .passing)
            }
        }
        return commands
    }

    package func markSurfaceAccessibility(_ surface: DrawingSurface) {
        dirtySurfaceAccessibility[ObjectIdentifier(surface)] = surface
    }

    private func reconcileSurfaceAccessibility() -> [DrawingSurface] {
        guard !dirtySurfaceAccessibility.isEmpty else { return [] }
        let dirty = dirtySurfaceAccessibility
        dirtySurfaceAccessibility = [:]
        guard !turnQueue.retired else { return [] }
        return dirty.compactMap { id, surface in
            guard byView[id] != nil, surface.reconcileAccessibility() else { return nil }
            return surface
        }
    }

    func sync() {
        // Rebuilding an enclosing stack would also detach its field editor.
        // Finish pending token detaches before applying the native layout.
        guard deferredTokenDetaches.isEmpty else { return }
        syncDepth += 1
        defer {
            syncDepth -= 1
            finishTurnOrSync()
        }
        // A group of hover turns shares one layout. Announcements prepared
        // after this pass starts wait for a pass of their own.
        if !pendingAnnouncements.isEmpty {
            syncedAnnouncements.append(contentsOf: pendingAnnouncements)
            pendingAnnouncements.removeAll(keepingCapacity: true)
        }
        if !lostEdits.isEmpty { openLostEdits() }
        syncWindows()
        statusItems.refreshAvailability()
        seeText()
        if !lostEdits.isEmpty { focusLostEdits() }
        if presentingWindows { presentDocuments() }
    }

    private func finishTurnOrSync() {
        guard turnDepth == 0, syncDepth == 0 else { return }
        if stopPending { finishStop() }
        settleWindowLifecycle()
        guard !postingAnnouncements, !syncedAnnouncements.isEmpty else { return }
        postingAnnouncements = true
        defer { postingAnnouncements = false }
        while !syncedAnnouncements.isEmpty {
            let messages = syncedAnnouncements
            syncedAnnouncements = []
            for (id, text, politeness) in messages {
                // Only the same logical mount may deliver a prepared message.
                guard !turnQueue.retired, announcementNodes[id] != nil else { continue }
                announce(text, politeness, in: announcementWindow(id))
            }
        }
    }

    /// Have VoiceOver say this.
    func announce(_ text: String, _ politeness: Announcer.Politeness = .polite, in window: @autoclosure () -> NSWindow) {
        if let specSteps {
            specSteps.announcements.append((text, politeness))
        } else {
            WindowHost.postAnnouncement(text, politeness: politeness, to: window())
        }
    }

    func announcementWindow(_ id: UInt32) -> NSWindow {
        if let node = announcementNodes[id], node.parent != nil, let owner = window(of: node), !owner.isHidden { return owner.window }
        return NSApp.mainWindow ?? primaryWindow.window
    }

    /// `ROC_TRACE=1` reports effect requests and cancellations on stderr.
    func trace(_ line: @autoclosure () -> String) {
        probes.note(line)
    }

    private func setHoleAttr(_ row: Node, at index: Int, expectedKind: UInt8, defaultAttr: String? = nil, value: String?) {
        if let lazy = row.lazy, lazy.template.holes[index].kind == expectedKind {
            lazy.values[index] = value
            if let name = lazy.template.holes[index].attr, StackKind.affectsDeferredRowState(row, name) {
                markListSelection(above: row, layout: name != "selected")
            }
            recordNodeWrite(row)
        } else {
            materialize(row)
            let hole = row.holes[index]
            let attr = defaultAttr.map { hole.attr ?? $0 } ?? hole.attr!
            setAttr(hole.node, attr, value)
        }
    }

    /// The attribute an element property row (`PROP`, `HPROP`) stands for.
    static func propertyName(_ prop: UInt8) -> String {
        switch prop {
        case 2: return "checked"
        case 4: return "keymap-down"
        case 5: return "keymap-up"
        default: return "value"
        }
    }

    func node(_ id: UInt32) -> Node {
        guard let n = nodes[id] else { fatal("command names unknown node \(id)") }
        return n
    }

    func insert(_ n: Node, parent: UInt32, before: UInt32, createView: Bool = false, template: Template? = nil) {
        let p: Node
        let b: Node? = before == 0 ? nil : node(before)
        if let b, let bp = b.parent { p = bp } else { p = node(parent) }
        p.insert(n, before: b)
        if template == nil { takesPlace(n, in: p, before: b) }
        prepareWindowRoot(n, parent: p)
        Menus.Mirror.validatePlacement(n)
        ToolbarDelegate.validatePlacement(n)
        if let template {
            if template.hasPresentationNodes { n.walk(mountPresentationNode) }
            // A list row gets views when first shown. Its independently
            // presented sheet needs views even if the row is offscreen.
            let row = p.view is RowContainer
            if !row || template.hasPresentationNodes {
                n.walk { child in
                    if row, window(of: child)?.sheetOwner == nil { return }
                    if waitsForSight(child) { return }
                    // A control's font and title cost as much as itself.
                    Observe.first(child.name ?? "text") {
                        makeView(child)
                        child.attrs.forEach { applyAttr(child, $0.key, $0.value) }
                    }
                    markChildren(child)
                }
            }
        } else {
            mountPresentationNode(n)
            if createView, !waitsForSight(n) { makeView(n) }
        }
        if trackingWrites { n.walk(recordNodeWrite) }
        (p.view as? RowContainer)?.rowModel.inserted(n, in: p)
        markChildren(p, changed: n)
    }

    /// Whether the node is in a row or a tile that has not been in sight yet. It gets
    /// its views then, with the rest of the row.
    func waitsForSight(_ node: Node) -> Bool {
        var cursor: Node? = node
        while let current = cursor {
            if current.elementKind?.ownsSeparateWindow == true { return false }
            if let rows = current.parent?.view as? RowContainer { return !rows.isRealized(current) }
            cursor = current.parent
        }
        return false
    }

    func mountPresentationNode(_ node: Node) {
        ToolbarDelegate.validatePlacement(node)
        Menus.Mirror.validatePlacement(node)
        elementKind(for: node)?.mount(node)
    }

    func mountAnnouncement(_ node: Node, as kind: Announcer.Kind) {
        nextAnnouncementID += 1
        let id = nextAnnouncementID
        announcementNodes[id] = node
        node.announcementID = id
        announcer.mount(id, kind)
        for name in ["text", "announcement", "seq", "politeness"] {
            if let value = node.attrs[name] { applyAnnouncementAttr(node, name, value) }
        }
    }

    func unmountAnnouncement(_ node: Node) {
        guard let id = node.announcementID else { return }
        announcer.forget(id)
        announcementNodes.removeValue(forKey: id)
    }

    func remove(_ n: Node) {
        let parent = n.parent
        let window = window(of: n) ?? countedWindow ?? closingWindow
        if trackingWork { window?.syncChanges.addPath(to: n) }
        (parent?.view as? RowContainer)?.rowModel.removed(n)
        if let parent, let name = parent.name, Menus.elementNames.contains(name) { menuMirror.mark(parent) }
        window?.toolbar.mark(parent)
        if turnQueue.applying { leavesPlace(n) }
        n.detach()
        forget(n, in: window)
        if let parent { markChildren(parent, changed: n) }
    }

    /// Give a list row that has none its views, with every attribute and
    /// text the engine has set on it so far.
    func realize(_ row: Node) {
        let outer = (realizing, holds)
        realizing = true
        // The outermost view of a row is refreshed first.
        holds = nil
        defer { (realizing, holds) = outer }
        materialize(row)
        func walk(_ n: Node, _ visit: (Node) -> Void) {
            visit(n)
            // The rows of a list inside get their views when they come in sight.
            if n.view is RowContainer { return }
            for child in n.children { walk(child, visit) }
        }
        walk(row) { n in
            makeView(n)
            n.attrs.forEach { applyAttr(n, $0.key, $0.value) }
        }
        walk(row) { n in
            if n.view != nil || n.elementKind?.refreshesWithoutViewOnRealize == true { refresh(n) }
        }
        if !turnQueue.applying {
            for surface in reconcileSurfaceAccessibility() { surface.postAccessibilityLayoutChanged() }
        }
    }

    /// Build a deferred list row's nodes from its template and hole
    /// values, as `INST` builds any other row's.
    func materialize(_ row: Node) {
        guard let lazy = row.lazy else { return }
        controlWindow(of: row).work.rowMaterialize += 1
        row.lazy = nil
        Self.fill(row, from: lazy)
        // The row itself counted when it was inserted.
        if trackingWrites { for child in row.children { child.walk(recordNodeWrite) } }
    }

    static func fill(_ row: Node, from lazy: LazyRow) {
        let template = lazy.template
        for child in template.root.children { row.append(child.clone()) }
        for (i, hole) in template.holes.enumerated() {
            var target = row
            for index in hole.path { target = target.children[index] }
            row.holes.append(Node.Target(node: target, attr: hole.attr))
            let value = lazy.values[i]
            switch hole.kind {
            case 1: target.text = value ?? ""
            case 2, 6:
                // No views yet: `realize` applies every attribute.
                if let value { target.attrs[hole.attr!] = value } else { target.attrs.removeValue(forKey: hole.attr!) }
            default: break
            }
        }
    }

    /// Keep an active field editor attached until AppKit returns from the
    /// native callback which caused the engine to retire it.
    func deferTokenDetach(in view: NSView, _ detach: @escaping () -> Void) -> Bool {
        guard let field = editingTokenField, field === view || field.isDescendant(of: view) else { return false }
        if deferredTokenDetaches.isEmpty {
            pending.begin(.posted)
            // This job owns native teardown even if the page retires before
            // AppKit returns. A retired page has no layout left to run.
            MainActorFIFO.shared.post { [self] in
                defer {
                    pending.end(.posted)
                    settleWindowLifecycle()
                }
                closeAnswers()
                let detaches = deferredTokenDetaches
                deferredTokenDetaches.removeAll(keepingCapacity: true)
                for detach in detaches { detach() }
                if !turnQueue.retired, canTurn() { sync() }
            }
        }
        deferredTokenDetaches.append(detach)
        return true
    }

    /// Retire a tile's native views when AppKit recycles its item. The
    /// engine still owns its nodes and can edit them before it reappears.
    func releaseTileViews(_ row: Node) {
        let window = controlWindow(of: row)
        for field in openEditors where field.leaves(with: row) { field.end() }
        for control in window.typedIn where byView[ObjectIdentifier(control)]?.isInside(row) == true { giveUp(control) }
        if let view = shownView(row), deferTokenDetach(in: view, { [weak self, weak row, weak view] in
            if let row, view?.superview == nil { self?.releaseTileViews(row) }
        }) { return }
        func recycle(_ node: Node) {
            let kind = node.elementKind
            guard kind?.ownsSeparateWindow != true else { return }
            kind?.recycle(node, in: window)
            for child in node.children { recycle(child) }
        }
        func release(_ node: Node, with gone: NSView?) {
            guard node.elementKind?.ownsSeparateWindow != true else { return }
            let gone = forgetView(node, in: window, with: gone)
            for child in node.children { release(child, with: gone) }
            node.view = nil
            node.item = nil
        }
        window.leaveHover(row)
        recycle(row)
        release(row, with: nil)
    }

    /// `gone` is the view above that has left already. All that is in it goes with
    /// it, because AppKit would do much work to take each view out of the others.
    /// Answers the view that those below `node` go with.
    private func forgetView(_ node: Node, in window: WindowHost, with gone: NSView?) -> NSView? {
        leaveFonts(node)
        node.elementKind?.detach(node)
        guard let view = node.view else { return gone }
        let leaves = gone.map { !view.isDescendant(of: $0) } ?? true
        let shown = leaves && window.toolbar.shows(view) ? view.window : nil
        // The keyboard passes on from the view while its node is still known.
        if leaves, shown != nil || view.window === window.window { window.focusWillChange(in: view) }
        window.work.viewRemove += 1
        byView.removeValue(forKey: ObjectIdentifier(view))
        guard leaves else { return gone }
        if !deferTokenDetach(in: view, { view.removeFromSuperview() }) { view.removeFromSuperview() }
        if let shown { window.toolbar.returnKeyboard(from: shown) }
        return view
    }

    /// Drop a removed subtree's ids and views from the host's indexes. Its
    /// nodes let go of their parents, which they hold strongly.
    func forget(_ n: Node, in owner: WindowHost? = nil) {
        let rootWindow = owner ?? window(of: n) ?? countedWindow ?? closingWindow
        if owner == nil, trackingWrites { rootWindow?.syncChanges.addPath(to: n) }
        // Before any view leaves its window, which would end the edit.
        for field in openEditors where field.leaves(with: n) { field.leave() }
        let kept = keepTyped(under: n)
        // A sheet root owns its views, but the presenting document owns
        // the queue from which the sheet must be retired.
        let presenter = rootWindow?.sheetOwner ?? rootWindow
        let sheets = presenter?.sheets.ordered.filter { entry in
            var cursor: Node? = entry.node
            while let node = cursor {
                if node === n { return true }
                cursor = node.parent
            }
            return false
        } ?? []
        func forgetNode(_ d: Node, in containing: WindowHost?, with left: NSView? = nil) {
            var gone = left
            if !referenceIDs.isEmpty, let ids = referenceIDs.removeValue(forKey: ObjectIdentifier(d)) {
                for id in ids { refs.removeValue(forKey: id) }
            }
            let document = d.documentWindow
            let window = d.sheetWindow ?? document ?? containing
            if let document { endPresentations(document) }
            if let window {
                if trackingWrites { window.syncChanges.remove(d) }
                d.elementKind?.unmount(d, in: window)
            }
            let above = d.parent
            var untold: String?
            d.parent = nil
            d.noteRemoved()
            if let id = d.id, nodes[id] === d {
                nodes.removeValue(forKey: id)
                loads[id] = nil
                for event in turnQueue.forget(node: id) {
                    if let label = committedLabel(of: event, under: d) {
                        cancelInput(of: event)
                        let inRow = LostEdit.isInRow(label) || (label.view as? EditableLabel)?.editedInRow == true
                        lostEdit(.init(finished: String(decoding: event.payload, as: UTF8.self)), inRow: inRow, from: window?.window)
                    } else if let control = (event.edit?.control ?? event.textInput?.node) as? Node, kept.contains(where: { $0 === control }) {
                        // A control in a row from a template has the events of the row.
                        cancelInput(of: event)
                    } else if let text = event.textInput?.edited, d.name != "ui-secure-field", textEditing(d) != nil {
                        // Such as dictated text, which no key gave.
                        cancelInput(of: event)
                        untold = text
                    } else {
                        ignored(event, .elementLeft, at: d, in: window)
                    }
                }
                if let untold { lostEdit(.init(finished: untold), inRow: LostEdit.isInRow(above), from: window?.window, at: d) }
            }
            if let window {
                (window.sheetOwner ?? window).kept.forget(d)
                gone = forgetView(d, in: window, with: left)
            }
            // Most nodes hear nothing, so they need no search.
            if !d.listeners.isEmpty, let key = documentKeys.released(d) {
                shortcutProblems.removeValue(forKey: key.order)
                shadowedShortcuts.removeValue(forKey: key.order)
            }
            window?.forgetHover(d)
            for child in d.children { forgetNode(child, in: window, with: gone) }
            if let document { closeDocument(document) }
        }
        if let presenter, !sheets.isEmpty {
            unmountSheets(sheets, from: presenter) { forgetNode(n, in: rootWindow) }
            statusItems.refreshAvailability()
        } else {
            forgetNode(n, in: rootWindow)
        }
    }
}
