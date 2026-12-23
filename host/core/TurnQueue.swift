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

    /// An answer of a service. It arrives on the effect node with its request.
    package var isAnswer: Bool { node == Wire.effectNode && handler != 0 }

    @MainActor static let startupAcknowledgement = QueuedEvent(node: Wire.effectNode, handler: 0, payload: [254])
}

/// The one order in which turns run. An event that arrives during a turn, or
/// while an older event waits, is appended, so that nothing overtakes. The
/// host drains the queue after every turn. A step waits in the same order, and
/// what it sends runs at once, before the events behind it. Answers of services
/// that follow one another share a turn: it begins with the first `collect`, and
/// `settle` ends it before any other event has its turn.
@MainActor
package final class TurnQueue {

    package init() {}
    package enum Disposition {
        case run, queued, deferred, dropped
    }

    package private(set) var applying = false
    package private(set) var performing = false
    /// A turn that answers share is open. The host settles it before it asks for
    /// a turn of another kind.
    package private(set) var collecting = false
    private var waiting = CountedQueue()
    /// How many answers of each request wait.
    private var waitingAnswers: [UInt32: Int] = [:]
    /// How many events of each node wait.
    private var waitingEvents: [UInt32: Int] = [:]
    package private(set) var retired = false

    package var isEmpty: Bool { waiting.isEmpty }
    package var next: QueuedEvent? { waiting.first }
    /// Everything that waits. Each entry counts as looked at.
    package var queued: [QueuedEvent] { waiting.all() }
    package func takeVisits() -> Int64 { waiting.takeVisits() }

    package func send(_ event: QueuedEvent) -> Disposition {
        guard !retired else { return .dropped }
        precondition(!collecting, "settle the collected answers before another event")
        guard mustWait else { return .run }
        enqueue(event)
        return .queued
    }

    /// Whether an event that arrives now runs after another.
    package var mustWait: Bool { applying || (!performing && !waiting.isEmpty) }

    /// Whether something that the person did in this text control still waits
    /// for its turn.
    package func holdsText(at node: AnyObject) -> Bool {
        queued.contains { $0.textInput?.node === node }
    }

    /// Take the event's place in the order. The host drains the queue later.
    package func enqueue(_ event: QueuedEvent) {
        precondition(!retired, "cannot enqueue a turn on a retired page")
        waiting.append(event)
        waitingEvents[event.node, default: 0] += 1
        if let id = event.service?.request.id { waitingAnswers[id, default: 0] += 1 }
    }

    package func removeServiceEvents(for request: ServiceRequest?) -> [QueuedEvent] {
        if let request, waitingAnswers[request.id] == nil { return [] }
        return remove { event in
            guard let delivery = event.service else { return false }
            return request == nil || request == delivery.request
        }
    }

    private func remove(where leaves: (QueuedEvent) -> Bool) -> [QueuedEvent] {
        let removed = waiting.removeAll(where: leaves)
        for event in removed { hasLeft(event) }
        return removed
    }

    private func hasLeft(_ event: QueuedEvent) {
        func one(fewer counts: inout [UInt32: Int], _ id: UInt32) {
            let left = counts[id]! - 1
            counts[id] = left == 0 ? nil : left
        }
        one(fewer: &waitingEvents, event.node)
        if let id = event.service?.request.id { one(fewer: &waitingAnswers, id) }
    }

    /// The engine can give a removed node's id to another node. Take out the
    /// events that wait for the one that left.
    package func forget(node: UInt32) -> [QueuedEvent] {
        guard waitingEvents[node] != nil else { return [] }
        return remove { $0.node == node }
    }

    /// Mount and handles-kind turns run directly. The caller retries a deferred
    /// files turn on the main queue, before minting any handles for it.
    package func sendDirect() -> Disposition {
        if retired { return .dropped }
        precondition(!collecting, "settle the collected answers before another turn")
        return mustWait ? .deferred : .run
    }

    /// The answer that was just drained joins the turn that answers share.
    package func collect() {
        precondition(!applying && !retired, "cannot collect an answer on this queue")
        collecting = true
    }

    /// End the turn that answers share. Its batch is applied next.
    package func settle() {
        precondition(collecting && !applying, "no collected answers to settle")
        collecting = false
    }

    package func beginApply() {
        precondition(!applying && !collecting && !retired, "cannot begin a turn on this queue")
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
        waiting.prepend(.startupAcknowledgement)
        waitingEvents[Wire.effectNode, default: 0] += 1
    }

    package func drain() -> QueuedEvent? {
        guard !applying, !performing, !retired, let next = waiting.first else { return nil }
        precondition(!collecting || next.isAnswer, "settle the collected answers before another event")
        hasLeft(next)
        return waiting.removeFirst()
    }

    package func retire() {
        retired = true
        waiting = CountedQueue()
        waitingAnswers.removeAll()
        waitingEvents.removeAll()
    }
}
