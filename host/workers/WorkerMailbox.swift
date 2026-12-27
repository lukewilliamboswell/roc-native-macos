import Synchronization

/// The orders for a worker instance. A lock belongs to the thread that took
/// it, and `WorkerThread` can change threads whenever it calls Roc. So its
/// frames hold no lock: each function here returns first.
final class WorkerMailbox: Sendable {
    private let messages = Mutex<[WorkerMessage]>([])

    @inline(never)
    func post(_ message: WorkerMessage) {
        messages.withLock { $0.append(message) }
    }

    @inline(never)
    func take() -> WorkerMessage? {
        messages.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    }
}
