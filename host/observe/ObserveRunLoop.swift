import AppKit
import CoreFoundation
import HostCore

/// Main-thread bookkeeping, driven by Core Foundation in the app and by
/// supplied activities and timestamps in the model replay.
@MainActor
package final class ObserveRunLoop {
    enum Activity: String {
        case entry, afterWaiting, beforeTimers, beforeWaiting, exit, stop
    }

    struct Input {
        let id: Int64
        let window: Int64
        let message: Int64
        let osTimeMs: Int64?
        let received: Int64
        var turn: Int64?
        var turnEnd: Int64?
        var sync: Int64?
        var syncEnd: Int64?
        var painted: Int64?
        var queued = false
        var claimed = true
        var deferrals = 0
    }

    @MainActor fileprivate final class OverflowInput {
        let key: ObjectIdentifier
        let row: Input
        var written = false

        init(key: ObjectIdentifier, row: Input) {
            self.key = key
            self.row = row
        }
    }

    /// One list callback's reservation. Cancellation releases the
    /// reservation without writing any input.
    @MainActor package final class DeferredInput {
        fileprivate enum Reservation {
            case tracked(Int64, ObjectIdentifier)
            case overflow(OverflowInput)
        }

        private let loop: ObserveRunLoop
        private var reservation: Reservation?

        fileprivate init(loop: ObserveRunLoop, reservation: Reservation) {
            self.loop = loop
            self.reservation = reservation
        }

        package func claim(queued: Bool) -> Int64? {
            switch reservation {
            case let .tracked(id, _):
                return loop.claimDeferred(id, queued: queued)
            case let .overflow(input):
                reservation = nil
                loop.writeOverflow(input)
                return nil
            case nil:
                return nil
            }
        }

        deinit {
            guard case let .tracked(id, event) = reservation else { return }
            let loop = self.loop
            if Thread.isMainThread {
                MainActor.assumeIsolated { loop.releaseDeferred(id, event: event) }
            } else {
                MainActorHop.post { loop.releaseDeferred(id, event: event) }
            }
        }
    }

    /// Time in which the main thread did not look at input, from one look to
    /// the next. AppKit looks when it asks for an event, and between the
    /// passes of the run loop in which it waits for one.
    struct InputWait: Equatable {
        let start: Int64
        let end: Int64
        let cpu: Int64
    }

    /// A frame at 60 Hz. Input that waits less has nothing to judge.
    static let shortestWait: Int64 = 16_000_000

    struct Pass {
        let start: Int64
        /// Processor time, read when the pass opens and closes.
        var cpu: Int64
        var woke = false
        var dispatched = false
        var heldTurn = false
    }

    private struct Loop {
        let nested: Bool
        let resumesOuterPass: Bool
        let asked: Bool
        let looks: Bool
        let parent: Int64
        let parentSuspendedNs: Int64
        let parentSuspendedCPU: Int64
        let entered: Int64
        let enteredCPU: Int64
    }

    struct Dispatch {
        fileprivate let event: NSEvent
        fileprivate let runLoopID: Int64
    }

    private struct SeenEvent {
        weak var event: AnyObject?
        // A live callback owns overflow metadata. The recorder only keeps
        // the committed ID and weak references for duplicate detection.
        var input: Int64? = nil
        weak var overflow: OverflowInput? = nil
    }

    private static let pendingLimit = 64
    private let origin: UInt64
    private let writePass: (Pass, Int64, Int64, Bool) -> Void
    private let writeWait: (InputWait, Bool) -> Void
    private let readCPU: () -> Int64
    private let watch: MainThreadWatch
    private let writeInput: (Input, Bool) -> Void
    private var dispatch: Dispatch?

    package var dispatchedInput: NSEvent? {
        guard !stopped, let dispatch, dispatch.runLoopID == runLoopID else { return nil }
        return dispatch.event
    }

    package func dispatching(_ event: NSEvent, at: Int64, _ send: () -> Void) {
        let previous = beginDispatch(event, at: at)
        defer { finishDispatch(restoring: previous) }
        send()
    }

    func beginDispatch(_ event: NSEvent, at: Int64) -> Dispatch? {
        let previous = dispatch
        guard !stopped else { return previous }
        if previous?.runLoopID != runLoopID, pass?.dispatched == true { close(at) }
        openPass(at: at)
        pass?.dispatched = true
        dispatch = Dispatch(event: event, runLoopID: runLoopID)
        return previous
    }

    func finishDispatch(restoring previous: Dispatch?) {
        dispatch = previous
    }

    package func controlAction(_ event: NSEvent?, at: Int64, _ action: () -> Bool) -> Bool {
        let previous = dispatch
        defer { finishDispatch(restoring: previous) }
        if let event {
            _ = beginDispatch(event, at: at)
        } else {
            dispatch = nil
        }
        return action()
    }

    private var observer: CFRunLoopObserver?
    private var pass: Pass?
    private var waiting: (start: Int64, cpu: Int64)? {
        didSet {
            if let waiting { watch.waitOpened(at: waiting.start) } else { watch.waitClosed() }
        }
    }
    /// AppKit asks for an event, and has not run its loop for it yet.
    private var asking = false
    private var loops: [Loop] = []
    private var openTicks = 0
    private(set) var runLoopID: Int64 = 0
    private(set) var suspendedNs: Int64 = 0
    private(set) var suspendedCPU: Int64 = 0
    private var lastRunLoopID: Int64 = 0
    private var seen: [ObjectIdentifier: SeenEvent] = [:]
    private var inputs: [Int64: Input] = [:]
    private(set) var stopped = false

    init(origin: UInt64, watch: MainThreadWatch = MainThreadWatch(), readCPU: @escaping () -> Int64 = HostClock.threadCPU,
         writePass: @escaping (Pass, Int64, Int64, Bool) -> Void,
         writeWait: @escaping (InputWait, Bool) -> Void = { _, _ in },
         writeInput: @escaping (Input, Bool) -> Void) {
        self.readCPU = readCPU
        self.watch = watch
        self.origin = origin
        self.writePass = writePass
        self.writeWait = writeWait
        self.writeInput = writeInput
    }

    func install(now: @escaping @MainActor () -> Int64) {
        let activities: CFRunLoopActivity = [.entry, .afterWaiting, .beforeTimers, .beforeWaiting, .exit]
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated {
                let at = now()
                switch activity {
                case .entry: self?.activity(.entry, at: at)
                case .afterWaiting: self?.activity(.afterWaiting, at: at)
                case .beforeTimers:
                    self?.activity(.beforeTimers, at: at)
                    // AppKit draws the window in the pass that shows it. A
                    // busy loop starts the next pass without a wait.
                    Observe.current?.endLaunch(at: at)
                case .beforeWaiting:
                    self?.activity(.beforeWaiting, at: at)
                    Observe.current?.endLaunch(at: at)
                    // A loop inside another runs before the pool of the outer pass drains.
                    if self?.loops.last?.nested != true { RemovedNodes.settle() }
                case .exit:
                    self?.activity(.exit, at: at)
                    Observe.current?.endLaunch(at: at)
                default: break
                }
            }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    package func askingForEvent(now: () -> Int64, _ ask: () -> NSEvent?) -> NSEvent? {
        guard !stopped else { return ask() }
        look(at: now())
        let outer = asking
        asking = true
        defer {
            asking = outer
            look(at: now())
        }
        return ask()
    }

    /// AppKit handles events itself while it tracks a drag, a menu or a modal
    /// window, whoever started that loop.
    private var tracksEvents: Bool {
        guard let mode = RunLoop.main.currentMode?.rawValue else { return false }
        return mode == "NSEventTrackingRunLoopMode" || mode == "NSModalPanelRunLoopMode"
    }

    /// Input waited until now. A sleep in which an event can arrive ends the
    /// wait and starts no other.
    private func look(at: Int64, sleeps: Bool = false, mayWait: Bool = true) {
        guard !stopped else { return }
        let cpu = readCPU()
        if let waiting, at - waiting.start >= Self.shortestWait {
            writeWait(InputWait(start: waiting.start, end: at, cpu: cpu - waiting.cpu), mayWait)
        }
        waiting = sleeps ? nil : (at, cpu)
    }

    private var loopLooks: Bool { loops.last?.looks ?? true }

    func activity(_ activity: Activity, at: Int64, mayWait: Bool = true) {
        guard !stopped else { return }
        switch activity {
        case .entry, .exit: break
        case .afterWaiting, .beforeTimers: if loopLooks { look(at: at) }
        case .beforeWaiting: if loopLooks { look(at: at, sleeps: true) }
        case .stop: look(at: at, sleeps: true, mayWait: mayWait)
        }
        switch activity {
        case .entry:
            // AppKit fetches events in top-level CF invocations and
            // dispatches them between those invocations. An entry during
            // a running host tick can still be nested at CF depth zero.
            let nested = !loops.isEmpty || openTicks > 0 || dispatch?.runLoopID == runLoopID
            loops.append(Loop(nested: nested, resumesOuterPass: nested && pass != nil,
                              asked: asking, looks: asking || tracksEvents, parent: runLoopID,
                              parentSuspendedNs: suspendedNs, parentSuspendedCPU: suspendedCPU,
                              entered: at, enteredCPU: readCPU()))
            asking = false
            if loopLooks { look(at: at) }
            if nested {
                close(at)
                lastRunLoopID += 1
                runLoopID = lastRunLoopID
                watch.suspend()
                suspendedNs = 0
                suspendedCPU = 0
            } else if pass?.dispatched == true {
                // AppKit can poll again several times after dispatch before
                // it prepares the window and reaches its true pre-sleep boundary.
                pass?.woke = true
            }
        case .afterWaiting:
            close(at)
            pass = Pass(start: at, cpu: readCPU(), woke: true)
        case .beforeTimers:
            // The first timers after a wake or at the start of another
            // top-level fetch can belong to the pass already open. A later
            // timers boundary in the same invocation can start a busy pass.
            if pass?.woke == true {
                pass?.woke = false
            } else {
                close(at)
                pass = Pass(start: at, cpu: readCPU())
            }
        case .beforeWaiting:
            close(at, atWaitingBoundary: true)
        case .exit:
            guard let loop = loops.popLast() else { return }
            asking = loop.asked
            if loop.looks { look(at: at) }
            guard loop.nested else { return }
            close(at)
            watch.resume()
            runLoopID = loop.parent
            suspendedNs = loop.parentSuspendedNs + (at - loop.entered)
            suspendedCPU = loop.parentSuspendedCPU + (readCPU() - loop.enteredCPU)
            if loop.resumesOuterPass { pass = Pass(start: at, cpu: readCPU()) }
        case .stop:
            stopped = true
            if let observer {
                CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
                CFRunLoopObserverInvalidate(observer)
                self.observer = nil
            }
            close(at, mayWait: mayWait)
            seen.removeAll()
            loops.removeAll()
        }
    }

    @discardableResult
    func beginTick(at: Int64) -> Int64 {
        openTicks += 1
        openPass(at: at)
        return runLoopID
    }

    func finishTick() { openTicks -= 1 }

    func beginTurn(at: Int64, input: Int64? = nil) {
        openPass(at: at)
        pass?.heldTurn = true
        if let input { cancelQueuedInput(input) }
    }

    package func cancelQueuedInput(_ input: Int64) {
        inputs[input]?.queued = false
    }

    private func openPass(at: Int64) {
        if !stopped, waiting == nil { waiting = (at, readCPU()) }
        if !stopped, pass == nil { pass = Pass(start: at, cpu: readCPU()) }
    }

    /// Only the type, window id and clock values leave the main thread.
    private func inputType(_ type: NSEvent.EventType) -> Bool {
        switch type {
        case .keyDown, .keyUp, .flagsChanged,
             .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .mouseMoved, .mouseEntered, .mouseExited, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .scrollWheel: true
        default: false
        }
    }

    package func send(_ event: NSEvent, window: Int64, at: Int64, queued: Bool, id: () -> Int64) -> Int64? {
        guard inputType(event.type) else { return nil }
        return send(identity: event, message: Int64(event.type.rawValue), timestamp: event.timestamp,
                    window: window, at: at, queued: queued, id: id)
    }

    func send(identity: AnyObject, message: Int64, timestamp: Double,
              window: Int64, at: Int64, queued: Bool = false, id: () -> Int64) -> Int64? {
        guard !stopped else { return nil }
        let key = ObjectIdentifier(identity)
        if let prior = seen[key], prior.event != nil {
            if let overflow = prior.overflow {
                writeOverflow(overflow)
                return nil
            }
            if let matching = prior.input {
                return claimDeferred(matching, queued: queued)
            }
        }
        openPass(at: at)
        var input = makeInput(message: message, timestamp: timestamp, window: window, at: at, id: id())
        input.queued = queued
        seen[key] = SeenEvent(event: identity, input: input.id)
        if inputs.count >= Self.pendingLimit {
            writeInput(input, true)
            return nil
        }
        inputs[input.id] = input
        return input.id
    }

    package func deferInput(_ event: NSEvent, window: Int64, at: Int64, id: () -> Int64) -> DeferredInput? {
        guard !stopped, inputType(event.type) else { return nil }
        let key = ObjectIdentifier(event)
        if let prior = seen[key], prior.event != nil {
            if let overflow = prior.overflow {
                return DeferredInput(loop: self, reservation: .overflow(overflow))
            }
            if let matching = prior.input {
                guard inputs[matching] != nil else { return nil }
                inputs[matching]?.deferrals += 1
                return DeferredInput(loop: self, reservation: .tracked(matching, key))
            }
        }

        var input = makeInput(message: Int64(event.type.rawValue), timestamp: event.timestamp, window: window, at: at, id: id())
        if inputs.count >= Self.pendingLimit {
            let overflow = OverflowInput(key: key, row: input)
            seen[key] = SeenEvent(event: event, overflow: overflow)
            return DeferredInput(loop: self, reservation: .overflow(overflow))
        }
        openPass(at: at)
        input.claimed = false
        input.deferrals = 1
        inputs[input.id] = input
        seen[key] = SeenEvent(event: event, input: input.id)
        return DeferredInput(loop: self, reservation: .tracked(input.id, key))
    }

    private func writeOverflow(_ overflow: OverflowInput) {
        guard !stopped, !overflow.written else { return }
        overflow.written = true
        // A callback can outlive its event. A reused address may now
        // identify another event and its entry must stay intact.
        if seen[overflow.key]?.overflow === overflow {
            seen[overflow.key]?.input = overflow.row.id
            seen[overflow.key]?.overflow = nil
        }
        writeInput(overflow.row, true)
    }

    private func makeInput(message: Int64, timestamp: Double, window: Int64, at: Int64, id: Int64) -> Input {
        let eventNs = FrameRecords.nanoseconds(timestamp)
        let osTimeMs = eventNs.flatMap { ns in
            ns > 0 && UInt64(ns) <= origin + UInt64(at) ? ns / 1_000_000 : nil
        }
        return Input(id: id, window: window, message: message, osTimeMs: osTimeMs, received: at)
    }

    private func claimDeferred(_ id: Int64, queued: Bool) -> Int64? {
        guard inputs[id] != nil else { return nil }
        inputs[id]?.claimed = true
        if queued { inputs[id]?.queued = true }
        return id
    }

    private func releaseDeferred(_ id: Int64, event: ObjectIdentifier) {
        guard let input = inputs[id] else { return }
        if input.deferrals == 1 && !input.claimed {
            inputs[id] = nil
            if seen[event]?.input == id { seen[event] = nil }
        } else {
            inputs[id]?.deferrals -= 1
        }
    }

    package func engineEnded(input: Int64, turn: Int64, at: Int64) {
        guard inputs[input]?.turn == nil else { return }
        inputs[input]?.turn = turn
        inputs[input]?.turnEnd = at
    }

    func sync(input: Int64, window: Int64, id: Int64, at: Int64) {
        guard let row = inputs[input], row.window == window,
              row.turnEnd != nil, row.sync == nil else { return }
        inputs[input]?.sync = id
        inputs[input]?.syncEnd = at
    }

    private func close(_ at: Int64, atWaitingBoundary: Bool = false, mayWait: Bool = true) {
        if var pass {
            self.pass = nil
            if pass.heldTurn || at - pass.start > 100_000 {
                pass.cpu = readCPU() - pass.cpu
                writePass(pass, at, runLoopID, mayWait)
            }
        }
        // An event can enter the queue in one loop and start its turn in
        // another. Once delivery begins, its pass owns the timing milestones.
        for var input in inputs.values {
            if !stopped && (input.queued || (input.deferrals > 0 && input.turn == nil)) { continue }
            if input.claimed {
                if atWaitingBoundary, input.syncEnd != nil { input.painted = at }
                writeInput(input, mayWait)
            }
            inputs[input.id] = nil
        }
        if !seen.isEmpty {
            seen = seen.filter { $0.value.event != nil && ($0.value.input != nil || $0.value.overflow != nil) }
        }
    }
}
