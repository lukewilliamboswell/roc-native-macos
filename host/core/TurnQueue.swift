/// The identity of one use of an id. A service captures this before posting
/// a reply, so a late callback cannot answer a later use of the same id.
struct ServiceRequest: Equatable, Sendable {
    let id: UInt32
    let sequence: UInt64
}

struct ServiceDelivery: Equatable {
    let request: ServiceRequest
    let last: Bool
    let handles: [UnsafeMutableRawPointer]
    let timer: Bool
}

struct WindowIdentity: Hashable, Sendable {
    let windowID: UInt64
    let generation: UInt64
}

struct WindowEvent: Equatable, Sendable {
    let identity: WindowIdentity
    let name: String
    let declaration: UInt64
}

// Synchronous callbacks can reenter the host while it is in a turn.
struct QueuedEvent: Equatable {
    let node: UInt32
    let handler: UInt32
    let payload: [UInt8]
    let service: ServiceDelivery?
    let popoverDismissalID: UInt64?
    var input: Int64?
    let sheetID: UInt64?
    let windowEvent: WindowEvent?

    init(node: UInt32, handler: UInt32, payload: [UInt8], service: ServiceDelivery? = nil, input: Int64? = nil,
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
final class TurnQueue {
    enum Disposition {
        case run, queued, deferred, dropped
    }

    private(set) var applying = false
    private(set) var queued: [QueuedEvent] = []
    private(set) var retired = false

    func send(_ event: QueuedEvent) -> Disposition {
        guard !retired else { return .dropped }
        guard applying else { return .run }
        queued.append(event)
        return .queued
    }

    func enqueue(_ event: QueuedEvent) {
        precondition(!retired, "cannot enqueue a turn on a retired page")
        queued.append(event)
    }

    func removeServiceEvents(for request: ServiceRequest?) -> [QueuedEvent] {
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
    func sendDirect() -> Disposition {
        if retired { return .dropped }
        return applying ? .deferred : .run
    }

    func beginApply() {
        precondition(!applying && !retired, "cannot begin a turn on this queue")
        applying = true
    }

    func endApply() {
        precondition(applying, "no turn to end")
        applying = false
    }

    func acknowledge() {
        guard !retired else { return }
        queued.replaceSubrange(0..<0, with: [.startupAcknowledgement])
    }

    func drain() -> QueuedEvent? {
        guard !applying, !retired, !queued.isEmpty else { return nil }
        return queued.removeFirst()
    }

    func retire() {
        retired = true
        queued.removeAll()
    }
}
