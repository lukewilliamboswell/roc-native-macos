import AppKit
import HostCore
import HostObserve

/// A gesture can mean a row that the list has not loaded. It keeps its place in
/// `TurnQueue`, and the later input of its window stays behind it, so nothing
/// that the person does is lost or overtakes. The wait lasts as long as the
/// request that loads the row, and that ends by its answer, its failure, its
/// cancellation or the app's own timeout. It also ends when the list or its
/// window goes. The gesture then runs, and says itself when it finds no row.
extension Host {
    /// Keep the place of a gesture until `release`. `body` looks at the rows as
    /// they are then. It waits for the input of another window if `after` names one.
    func keepPlace(of view: NSView, after window: WindowHost? = nil, _ body: @escaping @MainActor @Sendable () -> Void) -> InputStep? {
        guard canTurn(), let owner = gestureWindow(of: view) else { return nil }
        personActs(in: owner)
        let step = InputStep(waits: true, for: byView[ObjectIdentifier(view)].flatMap(route), after: window.map(ObjectIdentifier.init),
                             asInput(of: view, body))
        turnQueue.place(QueuedEvent(step, in: ObjectIdentifier(owner)))
        return step
    }

    func release(_ step: InputStep) {
        // What a drag selects is known when AppKit returns, so the keys before the
        // press wait for that. The other windows go on.
        var press = press
        while let now = press {
            if now.delays(step, in: turnQueue) { return }
            press = now.outer
        }
        turnQueue.release(step)
        post {}
    }

    /// Do `body` in the order of the input. It reads what the gestures before it
    /// selected, so it stays behind all that has yet to run in the same window.
    func inOrder(of view: NSView, _ body: @escaping @MainActor @Sendable () -> Void) {
        guard canTurn() else { return }
        personActs(in: gestureWindow(of: view))
        finishEdit()
        guard let owner = gestureWindow(of: view), turnQueue.mustWait(in: ObjectIdentifier(owner)) else { return body() }
        turnQueue.arrive(QueuedEvent(InputStep(asInput(of: view, body)), in: ObjectIdentifier(owner)))
        if !waits(in: view) { post {} }
    }

    /// Do `body` in the order of the input of `view`, and also after all that has yet
    /// to run in the window of `other`.
    func inOrder(of view: NSView, after other: NSView, _ body: @escaping @MainActor @Sendable () -> Void) {
        finishEdit()
        guard let window = gestureWindow(of: other), window !== gestureWindow(of: view), mustWait(in: other),
              let step = keepPlace(of: view, after: window, body) else { return inOrder(of: view, body) }
        turnQueue.arrive(QueuedEvent(InputStep { [weak self] in self?.release(step) }, in: ObjectIdentifier(window)))
        post {}
    }

    func mustWait(in view: NSView) -> Bool {
        turnQueue.mustWait(in: gestureWindow(of: view).map(ObjectIdentifier.init))
    }

    /// Whether a gesture in the view's window waits for its row.
    func waits(in view: NSView) -> Bool {
        turnQueue.holds(gestureWindow(of: view).map(ObjectIdentifier.init))
    }

    /// No row comes when no request loads it and none is about to. The list
    /// asks for its rows in posted work, and what is ready can begin a request,
    /// so look when all of that is done.
    func endLostWaits() {
        guard pending.posted == 0, press == nil, canTurn(), !turnQueue.applying, !turnQueue.performing, !turnQueue.collecting else { return }
        let gestures = turnQueue.waiting()
        guard !gestures.isEmpty, !turnQueue.hasReady else { return }
        // What waits for another window waits also for what the gestures there lead to.
        let ended = gestures.filter { step in
            step.list.flatMap { loads[$0] }?.contains(where: isOpen) != true && !turnQueue.holds(step.window)
        }
        for step in ended { release(step) }
    }

    /// Note at the end of a turn which open requests load the rows of a list.
    /// They are those that began in the turn where it asked. When one of them
    /// was answered, or gave way to another, those that began in that turn follow
    /// it. No other request counts, so a gesture waits only for its own rows. An
    /// older post, to which an answer gave its slot, began in the turn that posted
    /// it. A timer can lead to a load, but one that only starts a timer again does not.
    /// Nor does one that waits for a person, such as a file panel.
    func followLoads(after latest: (sent: UInt64, waiting: UInt64), askedBy list: UInt32?, answered: CountedQueue?) {
        guard list != nil || !loads.isEmpty else { return }
        var answers: Set<ServiceRequest> = [], timers: Set<ServiceRequest> = []
        if var answered {
            for event in answered.all() {
                guard let delivery = event.service else { continue }
                answers.insert(delivery.request)
                if delivery.timer { timers.insert(delivery.request) }
            }
        }
        let personKinds = serviceTable.personKinds, besidesTimers = personKinds.union([TimerService.once])
        func begun(besides kinds: Set<UInt16>) -> Set<ServiceRequest> {
            waiting.open(since: latest.waiting, besides: kinds).union(requests.open(since: latest.sent, ticket: latest.waiting, besides: kinds))
        }
        for (other, followed) in loads where other != list {
            let open = followed.filter(isOpen)
            guard open.count < followed.count || !followed.isDisjoint(with: answers) else { continue }
            let onlyTimers = followed.subtracting(open).union(followed.intersection(answers)).isSubset(of: timers)
            follow(open.union(begun(besides: onlyTimers ? besidesTimers : personKinds)), for: other)
        }
        guard let list, let node = nodes[list] else { return }
        var open = (loads[list] ?? []).filter(isOpen).union(begun(besides: personKinds))
        // An app that does one job at a time asks for the gesture only once the job
        // before it has ended. A stream, a watch and a timer end nothing like that.
        if (node.view as? ListBox)?.isUndecided == true, begun(besides: besidesTimers).isEmpty {
            open.formUnion(waiting.open(since: 0, besides: besidesTimers))
            open.formUnion(requests.open(since: 0, besides: besidesTimers))
        }
        follow(open, for: list)
    }

    /// What a spec's clock has made overdue.
    func endOverdueDecisions() {
        for list in turnQueue.waiting().compactMap(\.list) { (nodes[list]?.view as? ListBox)?.endOverdueDecision() }
    }

    /// The answers of a list's loads don't share a turn with others. What begins
    /// in such a turn is then what these answers began.
    func isLoad(_ request: ServiceRequest) -> Bool { loads.values.contains { $0.contains(request) } }

    private func follow(_ requests: Set<ServiceRequest>, for list: UInt32) {
        loads[list] = requests.isEmpty ? nil : requests
    }

    /// Closing a window and quitting don't wait for rows. What stands behind a
    /// gesture can wait for another row, so look again after each.
    func endWaits(in owner: WindowHost?) {
        while canTurn(), let step = turnQueue.waiting(in: owner.map(ObjectIdentifier.init)).first {
            turnQueue.release(step)
            settleInput()
        }
        showMissedKeys()
    }

    // MARK: Keys behind a gesture

    func holdsKeys(of owner: WindowHost) -> Bool {
        canTurn() && (owner.keptKeys > 0 || turnQueue.holds(ObjectIdentifier(owner)))
    }

    /// The one answer to which window gets a key or a command, now that all before
    /// it has run. That can have opened a sheet, closed the window of the key or
    /// brought another one to the front, and the key is for what is in front then.
    /// But once the person works in another window, a key that they typed before that
    /// belongs to the one that they saw, and changes nothing where they are now.
    /// Nil when it has no window any more.
    private func front(for key: PendingKey) -> NSWindow? {
        func takes(_ window: NSWindow) -> Bool {
            guard window !== key.typed.window, let owner = owner(of: window) else { return true }
            // An alert is a window of AppKit's over the one of the app.
            if self.window(for: window) == nil, let last = owner.lastPanelInput, last.panel == ObjectIdentifier(window) {
                return last.number <= key.number
            }
            guard owner !== key.home else { return true }
            return owner.lastInput <= key.number
        }
        var front = [key.place, key.typed].first { !isLost($0) && $0.window.map(takes) == true }?.window
        if front == nil {
            // AppKit can still name the window that closes.
            front = [NSApp.keyWindow, key.place.below, key.typed.below, activeWindow?.window].lazy.compactMap { $0 }.first {
                $0 !== key.place.window && $0 !== key.typed.window && ($0.isVisible || self.window(for: $0)?.isHidden == false) && takes($0)
            }
        }
        while let window = front, let sheet = self.window(for: window)?.sheet(over: window), takes(sheet) { front = sheet }
        return front
    }

    private func isLost(_ place: PendingKey.Place) -> Bool {
        guard let window = place.window else { return true }
        return place.isOurs ? self.window(for: window)?.isHidden != false : !window.isVisible && owner(of: window) == nil
    }

    /// The person did something in this window: a key, a press, a command, a drop, or
    /// what VoiceOver does for them. What the app or a waiting key does is not theirs.
    func personActs(in owner: WindowHost?, at panel: NSWindow? = nil) {
        if !turnQueue.performing, !turnQueue.givingKey, !committingDrafts { movement.otherInput() }
        guard let owner, betweenTurns, !turnQueue.performing, !turnQueue.givingKey, !committingDrafts else { return }
        lastInput += 1
        owner.lastInput = lastInput
        if let panel, window(for: panel) == nil { owner.lastPanelInput = (ObjectIdentifier(panel), lastInput) }
    }

    /// An alert and a file panel are windows of AppKit's own, over one of the app.
    func owner(of window: NSWindow) -> WindowHost? {
        self.window(for: window) ?? window.sheetParent.flatMap { self.window(for: $0) } ?? windows.first { $0.attachedSheet === window }
    }

    /// The app's answer to the input that has its turn brings a window to the
    /// front, where a later press can have brought it already. The keys behind that
    /// input are for it, up to the next press, because that says itself where the
    /// person went.
    func keysFollow(to now: NSWindow) {
        guard let owner = inputHeard else { return }
        for key in owner.pendingKeys where key.press.map({ press in owner.presses.contains { $0 === press } }) != true {
            key.move(to: place(now))
        }
    }

    private func place(_ window: NSWindow) -> PendingKey.Place {
        PendingKey.Place(window: window, isOurs: self.window(for: window) != nil, below: window.sheetParent ?? window.parent)
    }

    /// A key that comes now, for this window.
    func newKey(for window: NSWindow) -> PendingKey { PendingKey(place(window), in: owner(of: window), number: lastInput) }

    /// A text changes, and the places of the presses in it move along.
    func placesFollow(_ change: TextChange, in storage: ObjectIdentifier) {
        for owner in windows {
            func follows(_ text: NSTextView?) -> Bool {
                guard let text, let node = editedNode(of: text) else { return false }
                return textEditing(node)?.applyingHostWrite != true
            }
            for press in owner.presses where follows(press.text(in: storage)) { press.follow(change) }
        }
    }

    /// A key that comes while a gesture in its window waits for a row is kept as
    /// it is. Only when its turn comes do the focus, the shortcuts and the text
    /// decide what it means, so `give` then does what AppKit does with a key.
    /// The other keys of the window stay behind it. `name` says what is lost when
    /// no window is there any more, or nil for a key that comes up.
    /// A key then goes to what is in front, unless it `staysHere`.
    private func keep(_ name: String?, _ key: PendingKey, in owner: WindowHost, staysHere: Bool = false,
                      give: @escaping @MainActor @Sendable (NSWindow) -> Void) -> Bool {
        guard holdsKeys(of: owner) else { return false }
        let input = KeptInput(cause: deferInput(in: owner.window))
        key.wait(in: owner)
        owner.pendingKeys.append(key)
        turnQueue.place(QueuedEvent(InputStep(givesKey: true) { [weak self, weak owner] in
            owner?.pendingKeys.removeAll { $0 === key }
            guard let self else { return }
            defer { showMissedKeysLater() }
            // Closing the window ends the wait also during a press in it.
            for press in owner?.presses ?? [] { press.land() }
            if let owner, owner.host === self {
                for press in owner.presses { press.holdEdit() }
                for focus in owner.focusBeforePresses { focus.show() }
                owner.focusBeforePresses = []
            }
            guard let front = front(for: key), !staysHere || !isLost(key.place) else {
                if let name { ignore(name, .surfaceUnavailable, in: nil) }
                return
            }
            // Another window can have input of its own that waits.
            if let other = self.owner(of: front), other !== owner, holdsKeys(of: other) {
                key.move(to: place(front))
                if keep(name, key, in: other, staysHere: staysHere, give: give) { return }
            }
            let previous = keptInput
            keptInput = input
            keyGiven = key
            commands(for: front) { give(front) }
            keptInput = previous
        }, in: ObjectIdentifier(owner)))
        post {}
        return true
    }

    func keepKey(named name: String?, in owner: WindowHost, give: @escaping @MainActor @Sendable () -> Void) -> Bool {
        keep(name, newKey(for: owner.window), in: owner) { _ in give() }
    }

    /// A command that takes the person away from the window is there whatever has
    /// focus, and must work when a load never ends. Before the window closes, the
    /// wait ends and what was typed arrives. Hiding it changes nothing there.
    func keepKey(_ event: NSEvent, _ key: PendingKey? = nil, in owner: WindowHost) -> Bool {
        if holdsKeys(of: owner) {
            switch Menus.leaving(event, from: owner.window) {
            case .closes: endWaits(in: owner)
            case .hides: return false
            case nil: break
            }
        }
        return keep(event.type == .keyDown ? "keydown" : nil, key ?? newKey(for: event.window ?? owner.window), in: owner) { [weak self] front in
            self?.give(event, to: front)
        }
    }

    /// AppKit chose the window of a key before the input in front of it ran. False
    /// when that is still the one, and AppKit goes on with the key.
    func keepOrMove(_ event: NSEvent, _ key: PendingKey) -> Bool {
        if let now = NSApp.keyWindow, now !== key.place.window { key.move(to: place(now)) }
        guard let front = front(for: key), let event = event.sent(to: front) else {
            if event.type == .keyDown { ignore("keydown", .surfaceUnavailable, in: nil) }
            return true
        }
        let moved = front !== key.typed.window
        if let owner = moved ? owner(of: front) : window(for: front), holdsKeys(of: owner) {
            if moved { key.move(to: place(front)) }
            if keepKey(event, key, in: owner) { return true }
        }
        if moved { give(event, to: front) }
        return moved
    }

    /// A command that acts on what has the focus or is selected waits as a key
    /// does, because the keys before it can change both. The app's own commands
    /// wait as events. Those for the app or the window act on neither, so they
    /// don't wait.
    func keepCommand(_ item: NSMenuItem, to target: Any?) -> Bool {
        let key = NSApp.keyWindow
        personActs(in: key.flatMap(owner(of:)))
        // A panel of AppKit's, such as Colors, belongs to no window of the app.
        guard !turnQueue.givingKey, let owner = key.flatMap({ window(for: $0) }) ?? activeWindow, holdsKeys(of: owner) else { return false }
        // AppKit runs the menu of a text in the press that opens it, when that has moved the focus.
        press?.land()
        guard Menus.actsOnFocus(item, in: press) else { return false }
        // The person chose it for what this window showed. Delete must not act on another one.
        return keep("menu command", newKey(for: key ?? owner.window), in: owner, staysHere: true) { [weak self] window in
            guard let self else { return }
            let owner = self.owner(of: window) ?? activeWindow
            var taker = target
            if taker == nil, Menus.isAvailable(item, in: window, main: owner?.window) {
                taker = Menus.target(of: item, in: window, main: owner?.window)
            }
            guard let taker, let action = item.action else { return ignore("menu command", .noTarget, in: owner) }
            NSApp.sendAction(action, to: taker, from: item)
        }
    }

    /// A pane that hides takes the focus away, so showing and hiding one waits as a
    /// key does, whether the person used the menu, a key or the toolbar.
    func keepPaneChange(in owner: WindowHost, _ body: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard !turnQueue.givingKey, holdsKeys(of: owner) else { return false }
        personActs(in: owner)
        press?.land()
        return keep("pane change", newKey(for: owner.window), in: owner, staysHere: true) { _ in body() }
    }

    /// A key that came to a panel of AppKit's, which belongs to no window and has no use
    /// for it. False when something covers the window, which then takes no keys.
    func takeKey(_ event: NSEvent, forWindow owner: WindowHost) -> Bool {
        guard canTurn(), owner.window.attachedSheet == nil, let event = event.sent(to: owner.window) else { return false }
        personActs(in: owner)
        if !keepKey(event, in: owner) { give(event, to: owner.window) }
        return true
    }

    /// The app's commands that `body` runs are for this window.
    private func commands(for window: NSWindow, _ body: () -> Void) {
        let previous = keyTaker
        keyTaker = owner(of: window).map { $0.sheetOwner ?? $0 }
        body()
        keyTaker = previous
    }

    private func give(_ event: NSEvent, to window: NSWindow) {
        commands(for: window) { giveNow(event, to: window) }
    }

    private func giveNow(_ event: NSEvent, to window: NSWindow) {
        guard let event = event.sent(to: window) else {
            if event.type == .keyDown { ignore("keydown", .surfaceUnavailable, in: nil) }
            return
        }
        #if HOST_TEST
        if event.type == .keyDown { keysGiven += 1 }
        #endif
        guard !windows.contains(where: { $0.alertKey(event) }), let event = key(event) else { return }
        guard event.modifierFlags.contains(.command) else { return window.sendEvent(event) }
        // `NSApplication` asks the window and then the menu bar like this, and would
        // drop the key if the app is no longer in front. `key` has asked the menu
        // bar for a window of the app.
        guard event.type == .keyDown, !window.performKeyEquivalent(with: event),
              self.window(for: window) != nil || NSApp.mainMenu?.performKeyEquivalent(with: event) != true else { return }
        window.sendEvent(event)
    }

    /// AppKit moves the focus in the press itself, before the keys in front of it
    /// have had their turn. They still go where the focus is without the press, and
    /// all that comes after it finds the focus where the person put it. So the press
    /// has a place in the order, in front of what it does. What is ready comes
    /// before AppKit moves the focus, so it runs first. The caller ends the press
    /// when AppKit has returned.
    func beginPress(_ event: NSEvent) -> Press? {
        guard let window = event.window, let owner = self.window(for: window) else { return nil }
        settleEarlierInput()
        guard holdsKeys(of: owner) else { return nil }
        let press = Press(event, in: window, of: owner, during: self.press)
        self.press = press
        owner.presses.append(press)
        turnQueue.place(QueuedEvent(InputStep { [weak owner] in
            press.land()
            guard let owner else { return }
            owner.presses.removeAll { $0 === press }
            guard let place = press.place else { return }
            // Nobody can press a window under a sheet. An input in front opened it.
            let covered = place.window.flatMap(owner.sheet(over:)) != nil
            let focus = covered ? owner.focusBeforePresses.first { $0.window === place.window } : place
            owner.focusBeforePresses.removeAll { $0.window === place.window }
            let restored = focus?.show() == true
            if !covered, restored { owner.keyFocus.choose() }
            place.endHeldEdit()
        }, in: ObjectIdentifier(owner)))
        return press
    }

    func endPress(_ press: Press) {
        press.land()
        self.press = press.outer
        for step in press.delayed { release(step) }
        post {}
    }

    /// The app wrote a text while presses wait. Their places in it stay between
    /// the same characters, as they do when the person edits it.
    func follow(_ change: TextChange, at node: Node) {
        guard let owner = window(of: node), let view = (node.view as? NSScrollView)?.documentView ?? node.view else { return }
        for press in owner.presses where press.place?.view === view { press.follow(change) }
        for index in owner.focusBeforePresses.indices where owner.focusBeforePresses[index].view === view {
            owner.focusBeforePresses[index].follow(change)
        }
    }

    private func gestureWindow(of view: NSView) -> WindowHost? { window(for: view.window) ?? activeWindow }

    /// The recording counts the time from the key or the click that asked.
    private func asInput(of view: NSView, _ body: @escaping @MainActor @Sendable () -> Void) -> @MainActor @Sendable () -> Void {
        let kept = keptInput ?? KeptInput(cause: deferInput(in: view.window))
        return { [weak self] in
            let previous = self?.keptInput
            self?.keptInput = kept
            body()
            self?.keptInput = previous
        }
    }
}

extension WindowHost {
    /// Input that waits belongs to a control that the page has built anew.
    func waitingFocusFollows(from old: NSView, to new: NSView, keepsPlace: Bool) {
        for press in presses { press.passOn(from: old, to: new, keepsPlace: keepsPlace) }
        for index in focusBeforePresses.indices { focusBeforePresses[index].passOn(from: old, to: new, keepsPlace: keepsPlace) }
    }
}

/// A key or a command that has not had its turn.
@MainActor
final class PendingKey {
    struct Place {
        weak var window: NSWindow?
        /// The app shows it. If not, it is a panel of AppKit's.
        let isOurs: Bool
        /// What a sheet or a popover stands on.
        weak var below: NSWindow?
    }

    /// Where the person typed it, and the window whose order it keeps.
    private(set) var typed: Place
    private(set) weak var home: WindowHost?
    /// Where the input before it has brought the person since.
    private(set) var place: Place
    /// How much the person had done when they typed it. See `WindowHost.lastInput`.
    let number: UInt64
    /// The last press before it that has not had its turn either.
    fileprivate private(set) var press: Press?

    init(_ place: Place, in home: WindowHost?, number: UInt64) {
        (typed, self.place, self.home, self.number) = (place, place, home, number)
    }

    /// It has a place in the order of this window from now on.
    fileprivate func wait(in owner: WindowHost) {
        if owner !== home { (typed, home) = (place, owner) }
        press = owner.presses.last
    }

    fileprivate func move(to place: Place) { self.place = place }
}

/// The key or the click that a step is about.
struct KeptInput {
    let cause: ObserveRunLoop.DeferredInput?
}

/// A press that has the input of its window in front of it.
@MainActor
final class Press {
    private(set) weak var window: NSWindow?
    private weak var owner: WindowHost?
    let outer: Press?
    private let event: NSEvent
    private let before: KeptFocus
    private var landed = false
    private weak var receiver: NSView?
    /// Where it put the focus. Nil when the person pressed something else, such as
    /// a button. What comes later then goes where the input in front leaves it.
    private(set) var place: KeptFocus?
    /// The gestures in this window whose rows came during the press.
    fileprivate private(set) var delayed: [InputStep] = []

    fileprivate init(_ event: NSEvent, in window: NSWindow, of owner: WindowHost, during outer: Press?) {
        (self.event, self.window, self.owner, self.outer) = (event, window, owner, outer)
        before = KeptFocus(in: window)
    }

    /// Whether it opens the menu of the text where it landed.
    var opensTextMenu: Bool {
        (event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))) && place?.selection != nil
    }

    /// AppKit has moved the focus, if this press does. Look before anything else can.
    func land() {
        guard !landed else { return }
        landed = true
        guard let window, let owner else { return }
        let after = KeptFocus(in: window)
        guard !after.matches(before) || reaches(after) else { return }
        place = after
        // The places of the other presses in the text need it too, so it stays.
        if after.selection != nil { (window.firstResponder as? NSTextView)?.textStorage?.delegate = owner.host?.editedPlaces }
        if !owner.focusBeforePresses.contains(where: { $0.window === window }) { owner.focusBeforePresses.append(before) }
    }

    /// The `mouseDown` of a list runs, for a press on it or on a row that passed
    /// it on. That is when AppKit gives a list the focus.
    func reached(_ view: NSView) { receiver = view }

    /// AppKit sets no focus when the view has it already, so nothing shows whether
    /// the press was for the view. A text gets the focus from a press on it, but
    /// not from the middle button. `WaitingInputTests.partsThatTakeTheFocus`
    /// compares this with what AppKit does for each part of these views.
    private func reaches(_ focus: KeptFocus) -> Bool {
        guard let window, let view = focus.view else { return false }
        if receiver === view { return true }
        guard focus.selection != nil, event.type != .otherMouseDown else { return false }
        // The field of a toolbar is not in the content.
        let frame = window.contentView?.superview ?? window.contentView
        let hit = frame?.hitTest(event.locationInWindow)
        return hit === view || (hit != nil && hit === window.firstResponder)
    }

    /// The text that has the focus where it landed, if it is the one with this storage.
    fileprivate func text(in storage: ObjectIdentifier) -> NSTextView? {
        landed ? place?.text(with: storage) : nil
    }

    fileprivate func delays(_ step: InputStep, in queue: TurnQueue) -> Bool {
        guard let owner, queue.waiting(in: ObjectIdentifier(owner)).contains(step) else { return false }
        delayed.append(step)
        return true
    }

    fileprivate func follow(_ change: TextChange) { place?.follow(change) }

    fileprivate func passOn(from old: NSView, to new: NSView, keepsPlace: Bool) { place?.passOn(from: old, to: new, keepsPlace: keepsPlace) }

    fileprivate func holdEdit() { place?.holdEdit() }
}

/// The view that has the keyboard, or that none has, and what is selected in its text.
@MainActor
struct KeptFocus {
    private(set) weak var view: NSView?
    private(set) weak var window: NSWindow?
    private(set) var selection: NSRange?
    private let isNowhere: Bool
    /// The person edits a label here, and it can be one of a list's.
    private let editsLabel: Bool
    private weak var list: ListBox?
    private var draft: EditableLabel.DraftSnapshot?

    init(in window: NSWindow) {
        view = window.focusResponder
        self.window = window
        isNowhere = view == nil
        let label = view as? EditableLabel
        editsLabel = label?.editing == true
        list = label?.list
        selection = Self.text(in: window)?.selectedRange()
    }

    func matches(_ other: KeptFocus) -> Bool { view === other.view && selection == other.selection }

    /// The text that has the focus now, if it is this one and it has this storage.
    func text(with storage: ObjectIdentifier) -> NSTextView? {
        guard let window, let view, view === window.focusResponder, let text = Self.text(in: window),
              text.textStorage.map(ObjectIdentifier.init) == storage else { return nil }
        return text
    }

    /// The page has built the control anew.
    mutating func passOn(from old: NSView, to new: NSView, keepsPlace: Bool) {
        guard view === old else { return }
        view = new
        if !keepsPlace { selection = nil }
    }

    mutating func follow(_ change: TextChange) {
        guard let selection else { return }
        let start = change.moves(selection.location)
        let end = selection.length > 0 ? change.moves(selection.upperBound, asEnd: true) : start
        self.selection = NSRange(location: start, length: max(start, end) - start)
    }

    @discardableResult func show() -> Bool {
        guard let window else { return false }
        if isNowhere {
            if window.focusResponder != nil { window.makeFirstResponder(nil) }
            return window.focusResponder == nil
        }
        guard let view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
        if editsLabel, let label = view as? EditableLabel, label.editor == nil {
            if let draft { label.afterMoving(draft) }
            if label.editor == nil { label.begin(in: list) }
        }
        if window.focusResponder !== view { window.makeFirstResponder(view) }
        guard window.focusResponder === view else { return false }
        guard var selection, let text = Self.text(in: window) else { return true }
        let length = text.string.utf16.count
        selection.location = min(selection.location, length)
        selection.length = min(selection.length, length - selection.location)
        text.setSelectedRange(selection)
        return true
    }

    /// The focus goes back for an older key. AppKit takes the editor of a label away
    /// then, but the person has not ended the edit, so the app hears nothing.
    fileprivate mutating func holdEdit() {
        guard editsLabel, let window, let label = view as? EditableLabel, label === window.focusResponder else { return }
        draft = label.beforeMoving() ?? draft
    }

    /// The edit ends after all when the focus did not come back.
    fileprivate func endHeldEdit() {
        if draft != nil { (view as? EditableLabel)?.endUnlessShown() }
    }

    private static func text(in window: NSWindow) -> NSTextView? { window.firstResponder as? NSTextView }
}

/// Hears each edit of a text where a press waits. The notification of an edit comes
/// after AppKit has processed it, and its range can then cover the whole line.
@MainActor
final class EditedPlaces: NSObject, NSTextStorageDelegate {
    private weak var host: Host?

    init(_ host: Host) { self.host = host }

    nonisolated func textStorage(_ storage: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions,
                                 range: NSRange, changeInLength delta: Int) {
        guard Thread.isMainThread, mask.contains(.editedCharacters) else { return }
        let id = ObjectIdentifier(storage)
        MainActor.assumeIsolated { host?.placesFollow(TextChange(range, changeInLength: delta), in: id) }
    }
}

/// What an edit replaced, in UTF-16 units, as the text storage reports it.
struct TextChange {
    private let start: Int
    private let oldEnd: Int
    private let newEnd: Int

    init(_ range: NSRange, changeInLength delta: Int) {
        (start, oldEnd, newEnd) = (range.location, range.upperBound - delta, range.upperBound)
    }

    /// What differs between two texts. Both halves of a surrogate pair stay together.
    init(from old: String, to new: String) {
        let old = old as NSString, new = new as NSString, shorter = min(old.length, new.length)
        var start = 0, end = 0
        while start < shorter, old.character(at: start) == new.character(at: start) { start += 1 }
        while end < shorter - start,
              old.character(at: old.length - 1 - end) == new.character(at: new.length - 1 - end) { end += 1 }
        if start > 0, old.character(at: start - 1) & 0xFC00 == 0xD800 { start -= 1 }
        if end > 0, old.character(at: old.length - end) & 0xFC00 == 0xDC00 { end -= 1 }
        (self.start, oldEnd, newEnd) = (start, old.length - end, new.length - end)
    }

    var replaced: NSRange { NSRange(location: start, length: oldEnd - start) }
    var written: NSRange { NSRange(location: start, length: newEnd - start) }

    /// A place before the change stays, one after it moves along, and one inside
    /// goes to its end.
    /// The end of a selection stays in front of what comes in at that place.
    func moves(_ place: Int, asEnd: Bool = false) -> Int {
        if place < start || (asEnd && place == start) { return place }
        return place >= oldEnd ? place + newEnd - oldEnd : newEnd
    }
}

extension NSEvent {
    var isPress: Bool { type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown }

    /// The same key for another window. Nil when that window is closed.
    @MainActor fileprivate func sent(to window: NSWindow) -> NSEvent? {
        if window === self.window { return self }
        return NSEvent.keyEvent(with: type, location: locationInWindow, modifierFlags: modifierFlags, timestamp: timestamp,
                                windowNumber: window.windowNumber, context: nil, characters: characters ?? "",
                                charactersIgnoringModifiers: charactersIgnoringModifiers ?? "", isARepeat: isARepeat,
                                keyCode: keyCode)
    }
}
