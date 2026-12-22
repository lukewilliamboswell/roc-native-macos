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

    private struct Pass {
        let start: Int64
        var woke = false
        var dispatched = false
        var heldTurn = false
    }

    private struct Loop {
        let nested: Bool
        let resumesOuterPass: Bool
        let parent: Int64
        let parentSuspendedNs: Int64
        let entered: Int64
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
    private let writePass: (Int64, Int64, Int64, Bool) -> Void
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
    private var loops: [Loop] = []
    private var openTicks = 0
    private(set) var runLoopID: Int64 = 0
    private(set) var suspendedNs: Int64 = 0
    private var lastRunLoopID: Int64 = 0
    private var seen: [ObjectIdentifier: SeenEvent] = [:]
    private var inputs: [Int64: Input] = [:]
    private(set) var stopped = false

    init(origin: UInt64, writePass: @escaping (Int64, Int64, Int64, Bool) -> Void,
         writeInput: @escaping (Input, Bool) -> Void) {
        self.origin = origin
        self.writePass = writePass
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
                case .beforeTimers: self?.activity(.beforeTimers, at: at)
                case .beforeWaiting: self?.activity(.beforeWaiting, at: at)
                case .exit: self?.activity(.exit, at: at)
                default: break
                }
            }
        }
        self.observer = observer
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func activity(_ activity: Activity, at: Int64, mayWait: Bool = true) {
        guard !stopped else { return }
        switch activity {
        case .entry:
            // AppKit fetches events in top-level CF invocations and
            // dispatches them between those invocations. An entry during
            // a running host tick can still be nested at CF depth zero.
            let nested = !loops.isEmpty || openTicks > 0 || dispatch?.runLoopID == runLoopID
            loops.append(Loop(nested: nested, resumesOuterPass: nested && pass != nil, parent: runLoopID,
                              parentSuspendedNs: suspendedNs, entered: at))
            if nested {
                close(at)
                lastRunLoopID += 1
                runLoopID = lastRunLoopID
                suspendedNs = 0
            } else if pass?.dispatched == true {
                // AppKit can poll again several times after dispatch before
                // it prepares the window and reaches its true pre-sleep boundary.
                pass?.woke = true
            }
        case .afterWaiting:
            close(at)
            pass = Pass(start: at, woke: true)
        case .beforeTimers:
            // The first timers after a wake or at the start of another
            // top-level fetch can belong to the pass already open. A later
            // timers boundary in the same invocation can start a busy pass.
            if pass?.woke == true {
                pass?.woke = false
            } else {
                close(at)
                pass = Pass(start: at)
            }
        case .beforeWaiting:
            close(at, atWaitingBoundary: true)
        case .exit:
            guard let loop = loops.popLast(), loop.nested else { return }
            close(at)
            runLoopID = loop.parent
            suspendedNs = loop.parentSuspendedNs + (at - loop.entered)
            if loop.resumesOuterPass { pass = Pass(start: at) }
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
        if !stopped, pass == nil { pass = Pass(start: at) }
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
        if let pass {
            self.pass = nil
            if pass.heldTurn || at - pass.start > 100_000 { writePass(pass.start, at, runLoopID, mayWait) }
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
