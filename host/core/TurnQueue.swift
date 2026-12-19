// Synchronous callbacks can reenter the host while it is in a turn.
struct QueuedEvent: Equatable {
    let node: UInt32
    let handler: UInt32
    let payload: [UInt8]

    static let startupAcknowledgement = QueuedEvent(node: Wire.effectNode, handler: 0, payload: [254])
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

    /// Mount and files-kind turns run directly. The caller retries a deferred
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
        queued.insert(.startupAcknowledgement, at: 0)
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
