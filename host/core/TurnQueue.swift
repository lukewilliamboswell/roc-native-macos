/// The identity of one use of an id. A service captures this before posting
/// a reply, so a late callback cannot answer a later use of the same id.
package struct ServiceRequest: Equatable, Sendable {
    package let id: UInt32
    package let sequence: UInt64
}

package struct ServiceDelivery: Equatable {
    package let request: ServiceRequest
    package let last: Bool
    package let handles: [UnsafeMutableRawPointer]
    package let timer: Bool

    package init(request: ServiceRequest, last: Bool, handles: [UnsafeMutableRawPointer], timer: Bool) {
        self.request = request
        self.last = last
        self.handles = handles
        self.timer = timer
    }
}

package struct WindowIdentity: Hashable, Sendable {
    package let windowID: UInt64
    package let generation: UInt64

    package init(windowID: UInt64, generation: UInt64) {
        self.windowID = windowID
        self.generation = generation
    }
}

package struct WindowEvent: Equatable, Sendable {
    package let identity: WindowIdentity
    package let name: String
    package let declaration: UInt64

    package init(identity: WindowIdentity, name: String, declaration: UInt64) {
        self.identity = identity
        self.name = name
        self.declaration = declaration
    }
}

/// What the host does about some input, in the order of the input but not as a
/// turn: AppKit has to return first, or an earlier event has to run.
package final class InputStep: Equatable, Sendable {
    package let body: @MainActor @Sendable () -> Void

    package init(_ body: @escaping @MainActor @Sendable () -> Void) { self.body = body }

    package static func == (one: InputStep, other: InputStep) -> Bool { one === other }
}

/// What the person did in a text control: an edit with the text that the
/// control then showed, or a new selection.
package struct TextInput: Equatable {
    package let node: AnyObject
    package let edited: String?

    package init(at node: AnyObject, edited: String?) {
        self.node = node
        self.edited = edited
    }

    package static func == (one: TextInput, other: TextInput) -> Bool {
        one.node === other.node && one.edited == other.edited
    }
}

// An event with everything the engine needs to run it, resolved when it arrived.
package struct QueuedEvent: Equatable {
    package let node: UInt32
    package let handler: UInt32
    package let payload: [UInt8]
    package let service: ServiceDelivery?
    package let popoverDismissalID: UInt64?
    package var input: Int64?
    package let sheetID: UInt64?
    package let windowEvent: WindowEvent?
    package let step: InputStep?
    package let textInput: TextInput?

    package init(_ step: InputStep) {
        node = Wire.effectNode
        handler = 0
        payload = []
        service = nil
        popoverDismissalID = nil
        sheetID = nil
        windowEvent = nil
        textInput = nil
        self.step = step
    }

    package init(node: UInt32, handler: UInt32, payload: [UInt8], service: ServiceDelivery? = nil, input: Int64? = nil,
         sheetID: UInt64? = nil, popoverDismissalID: UInt64? = nil, windowEvent: WindowEvent? = nil,
         textInput: TextInput? = nil) {
        self.node = node
        self.handler = handler
        self.payload = payload
        self.service = service
        self.popoverDismissalID = popoverDismissalID
        self.input = input
        self.sheetID = sheetID
        self.windowEvent = windowEvent
        self.textInput = textInput
        step = nil
    }

    @MainActor static let startupAcknowledgement = QueuedEvent(node: Wire.effectNode, handler: 0, payload: [254])
}

/// The one order in which turns run. An event that arrives during a turn, or
/// while an older event waits, is appended, so that nothing overtakes. The
/// host drains the queue after every turn. A step waits in the same order, and
/// what it sends runs at once, before the events behind it.
@MainActor
package final class TurnQueue {

    package init() {}
    package enum Disposition {
        case run, queued, deferred, dropped
    }

    package private(set) var applying = false
    package private(set) var performing = false
    package private(set) var queued: [QueuedEvent] = []
    package private(set) var retired = false

    package func send(_ event: QueuedEvent) -> Disposition {
        guard !retired else { return .dropped }
        guard mustWait else { return .run }
        queued.append(event)
        return .queued
    }

    /// Whether an event that arrives now runs after another.
    package var mustWait: Bool { applying || (!performing && !queued.isEmpty) }

    /// Whether something that the person did in this text control still waits
    /// for its turn.
    package func holdsText(at node: AnyObject) -> Bool {
        queued.contains { $0.textInput?.node === node }
    }

    /// Take the event's place in the order. The host drains the queue later.
    package func enqueue(_ event: QueuedEvent) {
        precondition(!retired, "cannot enqueue a turn on a retired page")
        queued.append(event)
    }

    package func removeServiceEvents(for request: ServiceRequest?) -> [QueuedEvent] {
        var removed: [QueuedEvent] = []
        queued.removeAll { event in
            guard let delivery = event.service, request == nil || request == delivery.request else { return false }
            removed.append(event)
            return true
        }
        return removed
    }

    /// The engine can give a removed node's id to another node. Take out the
    /// events that wait for the one that left.
    package func forget(node: UInt32) -> [QueuedEvent] {
        guard queued.contains(where: { $0.node == node }) else { return [] }
        let removed = queued.filter { $0.node == node }
        queued.removeAll { $0.node == node }
        return removed
    }

    /// Mount and handles-kind turns run directly. The caller retries a deferred
    /// files turn on the main queue, before minting any handles for it.
    package func sendDirect() -> Disposition {
        if retired { return .dropped }
        return mustWait ? .deferred : .run
    }

    package func beginApply() {
        precondition(!applying && !retired, "cannot begin a turn on this queue")
        applying = true
    }

    package func endApply() {
        precondition(applying, "no turn to end")
        applying = false
    }

    package func beginStep() {
        precondition(!applying && !performing && !retired, "cannot begin a step on this queue")
        performing = true
    }

    /// Also when a run loop inside the step reports new input. That comes after
    /// what waits, and so does the rest of the step.
    package func endStep() { performing = false }

    package func acknowledge() {
        guard !retired else { return }
        queued.replaceSubrange(0..<0, with: [.startupAcknowledgement])
    }

    package func drain() -> QueuedEvent? {
        guard !applying, !performing, !retired, !queued.isEmpty else { return nil }
        return queued.removeFirst()
    }

    package func retire() {
        retired = true
        queued.removeAll()
    }
}
