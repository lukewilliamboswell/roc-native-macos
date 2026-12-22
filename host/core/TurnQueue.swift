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

// Synchronous callbacks can reenter the host while it is in a turn.
package struct QueuedEvent: Equatable {
    package let node: UInt32
    package let handler: UInt32
    package let payload: [UInt8]
    package let service: ServiceDelivery?
    package let popoverDismissalID: UInt64?
    package var input: Int64?
    package let sheetID: UInt64?
    package let windowEvent: WindowEvent?

    package init(node: UInt32, handler: UInt32, payload: [UInt8], service: ServiceDelivery? = nil, input: Int64? = nil,
         sheetID: UInt64? = nil, popoverDismissalID: UInt64? = nil, windowEvent: WindowEvent? = nil) {
        self.node = node
        self.handler = handler
        self.payload = payload
        self.service = service
        self.popoverDismissalID = popoverDismissalID
        self.input = input
        self.sheetID = sheetID
        self.windowEvent = windowEvent
    }

    @MainActor static let startupAcknowledgement = QueuedEvent(node: Wire.effectNode, handler: 0, payload: [254])
}

@MainActor
package final class TurnQueue {

    package init() {}
    package enum Disposition {
        case run, queued, deferred, dropped
    }

    package private(set) var applying = false
    package private(set) var queued: [QueuedEvent] = []
    package private(set) var retired = false

    package func send(_ event: QueuedEvent) -> Disposition {
        guard !retired else { return .dropped }
        guard applying else { return .run }
        queued.append(event)
        return .queued
    }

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

    /// Mount and handles-kind turns run directly. The caller retries a deferred
    /// files turn on the main queue, before minting any handles for it.
    package func sendDirect() -> Disposition {
        if retired { return .dropped }
        return applying ? .deferred : .run
    }

    package func beginApply() {
        precondition(!applying && !retired, "cannot begin a turn on this queue")
        applying = true
    }

    package func endApply() {
        precondition(applying, "no turn to end")
        applying = false
    }

    package func acknowledge() {
        guard !retired else { return }
        queued.replaceSubrange(0..<0, with: [.startupAcknowledgement])
    }

    package func drain() -> QueuedEvent? {
        guard !applying, !retired, !queued.isEmpty else { return nil }
        return queued.removeFirst()
    }

    package func retire() {
        retired = true
        queued.removeAll()
    }
}
