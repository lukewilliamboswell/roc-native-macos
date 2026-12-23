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
    /// they are then.
    func keepPlace(of view: NSView, _ body: @escaping @MainActor @Sendable () -> Void) -> InputStep? {
        guard canTurn(), let owner = gestureWindow(of: view) else { return nil }
        let step = InputStep(waits: true, for: byView[ObjectIdentifier(view)].flatMap(route), asInput(of: view, body))
        turnQueue.place(QueuedEvent(step, in: ObjectIdentifier(owner)))
        return step
    }

    func release(_ step: InputStep) {
        turnQueue.release(step)
        post {}
    }

    /// Do `body` in the order of the input. It reads what the gestures before it
    /// selected, so it stays behind one that waits in the same window.
    func inOrder(of view: NSView, _ body: @escaping @MainActor @Sendable () -> Void) {
        guard canTurn() else { return }
        finishEdit()
        guard waits(in: view), let owner = gestureWindow(of: view) else { return body() }
        turnQueue.place(QueuedEvent(InputStep(asInput(of: view, body)), in: ObjectIdentifier(owner)))
    }

    /// Whether a gesture in the view's window waits for its row.
    func waits(in view: NSView) -> Bool {
        turnQueue.holds(gestureWindow(of: view).map(ObjectIdentifier.init))
    }

    /// No row comes when no request loads it and none is about to. The list
    /// asks for its rows in posted work, and what is ready can begin a request,
    /// so look when all of that is done.
    func endLostWaits() {
        guard pending.posted == 0, canTurn(), !turnQueue.applying, !turnQueue.performing, !turnQueue.collecting else { return }
        let gestures = turnQueue.waiting()
        guard !gestures.isEmpty, !turnQueue.hasReady else { return }
        for step in gestures where step.list.flatMap({ loads[$0] })?.contains(where: requests.contains) != true { release(step) }
    }

    /// Note at the end of a turn which open requests load the rows of a list.
    /// They are those that began in the turn where it asked. When one of them
    /// was answered, or gave way to another, those that began in that turn follow
    /// it. No other request counts, so a gesture waits only for its own rows. A
    /// timer can lead to a load, but one that only starts a timer again does not.
    func followLoads(after latest: UInt64, askedBy list: UInt32?, answered: CountedQueue?) {
        guard list != nil || !loads.isEmpty else { return }
        var answers: Set<ServiceRequest> = [], timers: Set<ServiceRequest> = []
        if var answered {
            for event in answered.all() {
                guard let delivery = event.service else { continue }
                answers.insert(delivery.request)
                if delivery.timer { timers.insert(delivery.request) }
            }
        }
        let begun = requests.open(since: latest)
        for (other, followed) in loads where other != list {
            let open = followed.filter(requests.contains)
            guard open.count < followed.count || !followed.isDisjoint(with: answers) else { continue }
            let onlyTimers = followed.subtracting(open).union(followed.intersection(answers)).isSubset(of: timers)
            follow(open.union(onlyTimers ? requests.open(since: latest, besides: TimerService.once) : begun), for: other)
        }
        guard let list, nodes[list] != nil else { return }
        follow((loads[list] ?? []).filter(requests.contains).union(begun), for: list)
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
    }

    // MARK: Keys behind a gesture

    /// A key that comes while a gesture in its window waits for a row is kept as
    /// it is. Only when its turn comes do the focus, the shortcuts and the text
    /// decide what it means, so `give` then does what AppKit does with a key.
    /// The other keys of the window stay behind it.
    func keepKey(pressed: Bool, in owner: WindowHost, give: @escaping @MainActor @Sendable () -> Void) -> Bool {
        guard canTurn(), owner.keptKeys > 0 || turnQueue.holds(ObjectIdentifier(owner)) else { return false }
        let input = KeptInput(cause: deferInput(in: owner.window))
        owner.keptKeys += 1
        turnQueue.place(QueuedEvent(InputStep(givesKey: true) { [weak self, weak owner] in
            guard let self else { return }
            guard let owner, owner.host === self else {
                if pressed { ignore("keydown", .surfaceUnavailable, in: nil) }
                return
            }
            owner.keptKeys -= 1
            owner.focusBeforeKeys?.show(in: owner.window)
            owner.focusBeforeKeys = nil
            let previous = keptInput
            keptInput = input
            give()
            keptInput = previous
            if owner.keptKeys == 0 { owner.keysGoTo = nil }
        }, in: ObjectIdentifier(owner)))
        post {}
        return true
    }

    /// A command that takes the person away from the window is there whatever has
    /// focus, and must work when a load never ends. Before the window closes, the
    /// wait ends and what was typed arrives. Hiding it changes nothing there.
    func keepKey(_ event: NSEvent, in owner: WindowHost) -> Bool {
        if owner.keptKeys > 0 || turnQueue.holds(ObjectIdentifier(owner)) {
            switch Menus.leaving(event, from: owner.window) {
            case .closes: endWaits(in: owner)
            case .hides: return false
            case nil: break
            }
        }
        return keepKey(pressed: event.type == .keyDown, in: owner) { [weak self, weak owner] in
            guard let self, let owner else { return }
            give(event, of: owner)
        }
    }

    /// An earlier key can have opened a window, a sheet or a popover. What the
    /// person typed after it is for that.
    private func give(_ event: NSEvent, of owner: WindowHost) {
        guard let origin = owner.keysGoTo ?? event.window, let event = event.sent(to: origin), window(for: origin) != nil else {
            if event.type == .keyDown { ignore("keydown", .surfaceUnavailable, in: owner) }
            return
        }
        let front = NSApp.keyWindow
        if !windows.contains(where: { $0.alertKey(event) }), let event = key(event) {
            // `NSApplication` asks the window like this. It has only the menu
            // bar besides, which `key` has asked, and would drop the key if the
            // app is no longer in front.
            let command = event.modifierFlags.contains(.command)
            if !command || (event.type == .keyDown && !origin.performKeyEquivalent(with: event)) { origin.sendEvent(event) }
        }
        if let now = NSApp.keyWindow, now !== front { owner.keysGoTo = now }
    }

    /// The person clicked where the later keys go. The keys that they pressed
    /// before the click still go where the focus was.
    func keepFocus(from before: KeptFocus, in owner: WindowHost) {
        guard owner.keptKeys > 0, canTurn(), let after = KeptFocus(in: owner), !after.matches(before) else { return }
        if owner.focusBeforeKeys == nil { owner.focusBeforeKeys = before }
        turnQueue.place(QueuedEvent(InputStep { [weak owner] in
            guard let owner else { return }
            after.show(in: owner.window, typedAt: after.view === before.view ? before.selection?.location : nil)
        }, in: ObjectIdentifier(owner)))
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

/// The key or the click that a step is about.
struct KeptInput {
    let cause: ObserveRunLoop.DeferredInput?
}

/// The view that has the keyboard, and what is selected in its text.
@MainActor
struct KeptFocus {
    private(set) weak var view: NSView?
    let selection: NSRange?
    private let length: Int

    init?(in owner: WindowHost) {
        guard let view = owner.focusResponder else { return nil }
        self.view = view
        let text = Self.text(in: owner.window)
        selection = text?.selectedRange()
        length = text?.string.utf16.count ?? 0
    }

    func matches(_ other: KeptFocus) -> Bool { view === other.view && selection == other.selection }

    /// `typedAt` is where earlier keys typed meanwhile, which moved the rest.
    func show(in window: NSWindow, typedAt place: Int? = nil) {
        guard let view, view.window === window else { return }
        if (Self.text(in: window)?.delegate as? NSView ?? window.firstResponder as? NSView) !== view {
            window.makeFirstResponder(view)
        }
        guard var selection, let text = Self.text(in: window) else { return }
        let now = text.string.utf16.count
        if let place, selection.location > place { selection.location = max(place, selection.location + now - length) }
        selection.location = min(selection.location, now)
        selection.length = min(selection.length, now - selection.location)
        text.setSelectedRange(selection)
    }

    private static func text(in window: NSWindow) -> NSTextView? { window.firstResponder as? NSTextView }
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
