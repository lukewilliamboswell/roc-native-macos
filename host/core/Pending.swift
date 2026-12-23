import Foundation

package struct WorkSet: Sendable {
    private let rawValue: UInt8

    package static let posted = WorkSet(rawValue: 1 << 0)
    static let requests = WorkSet(rawValue: 1 << 1)
    package static let all = WorkSet(rawValue: posted.rawValue | requests.rawValue)

    fileprivate func contains(_ other: WorkSet) -> Bool {
        rawValue & other.rawValue == other.rawValue
    }
}

/// Work of the whole process, which no page owns. `whenIdle` calls once, when
/// there is none, and at once if that is now.
@MainActor
package struct SharedWork {
    let isIdle: () -> Bool
    let whenIdle: (@escaping @MainActor @Sendable () -> Void) -> Void

    /// Handles that close.
    package static let closes = SharedWork(isIdle: { HandleClosing.isIdle }, whenIdle: { HandleClosing.whenIdle($0) })
    /// Jobs in the main thread's queue, such as a message of a worker.
    package static let queue = SharedWork(isIdle: { MainActorFIFO.shared.isIdle }, whenIdle: { MainActorFIFO.shared.whenIdle($0) })
}

/// Work owned by one page. A suspended waiter is claimed once, on the main
/// actor, by completion, cancellation or retirement. A wait for requests also
/// waits until nothing closes and no job of the main thread's queue is left.
@MainActor
package final class Pending {
    private let closes: SharedWork, queue: SharedWork

    package init(closes: SharedWork = .closes, queue: SharedWork = .queue) {
        self.closes = closes
        self.queue = queue
    }

    private struct Waiter {
        let kinds: WorkSet
        let continuation: CheckedContinuation<Void, Never>
    }

    package private(set) var posted = 0
    package private(set) var requests = 0
    private var waiters: [UInt64: Waiter] = [:]
    private var nextID: UInt64 = 0
    private var retired = false
    private var isWatchingClosing = false, isWatchingQueue = false

    /// What is under way that no page owns, as one look finds it.
    private struct Others {
        let closes: Bool, queued: Bool
        var areIdle: Bool { !closes && !queued }
    }

    private var others: Others { Others(closes: !closes.isIdle(), queued: !queue.isIdle()) }

    var waiterCount: Int { waiters.count }

    package func begin(_ kinds: WorkSet) {
        if kinds.contains(.posted) { posted += 1 }
        if kinds.contains(.requests) { requests += 1 }
    }

    package func end(_ kinds: WorkSet) {
        if kinds.contains(.posted) {
            guard posted > 0 else { fatal("posted work ended without a matching start") }
            posted -= 1
        }
        if kinds.contains(.requests) {
            guard requests > 0 else { fatal("a request ended without a matching start") }
            requests -= 1
        }
        resumeSettled()
    }

    /// Resume each waiter that has nothing left to wait for, and see to it that
    /// something looks again for the others. A close ends on another thread, at
    /// any moment. So one look decides both: when a waiter stays because of a
    /// close, this asks to hear of its end, also if it has ended by then.
    private func resumeSettled() {
        let others = others
        for (id, waiter) in waiters where isSettled(waiter.kinds, others) {
            cancelWaiter(id)
        }
        guard !waiters.isEmpty else { return }
        if others.closes, !isWatchingClosing {
            isWatchingClosing = true
            closes.whenIdle { [weak self] in
                self?.isWatchingClosing = false
                self?.resumeSettled()
            }
        }
        if others.queued, !isWatchingQueue {
            isWatchingQueue = true
            queue.whenIdle { [weak self] in
                self?.isWatchingQueue = false
                self?.resumeSettled()
            }
        }
    }

    /// Whether no callback, close or message is under way. A worker's job that
    /// waits is none of these, so it does not count.
    package var isQuiet: Bool { posted == 0 && others.areIdle }

    /// What `settled(.all)` still waits for, for the message when it takes too long.
    package var left: String {
        let closing = HandleKind.allCases.filter { $0.closing > 0 }.map { "\($0.closing) \($0.name)" }
        var parts: [String] = []
        if requests > 0 { parts.append("worker jobs, file operations or audio loads: \(requests)") }
        if posted > 0 { parts.append("callbacks: \(posted)") }
        if !closing.isEmpty { parts.append("handles that close: \(closing.joined(separator: ", "))") }
        if posted == 0, !queue.isIdle() { parts.append("messages to the main thread") }
        return parts.isEmpty ? "nothing any more" : parts.joined(separator: "; ")
    }

    /// Whether `settled` has nothing to wait for. Ask this and not the counts,
    /// which miss what closes and what is on its way.
    package func isSettled(_ kinds: WorkSet) -> Bool { isSettled(kinds, others) }

    private func isSettled(_ kinds: WorkSet, _ others: Others) -> Bool {
        (!kinds.contains(.posted) || posted == 0) && (!kinds.contains(.requests) || requests == 0 && others.areIdle)
    }

    package func settled(_ kinds: WorkSet) async {
        // Other main-actor work can start between a resume and execution
        // of the waiting task. Check again before giving the driver its turn.
        while !retired, !Task.isCancelled, !isSettled(kinds) {
            let id = nextID
            nextID += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled || retired || isSettled(kinds) {
                        continuation.resume()
                    } else {
                        waiters[id] = Waiter(kinds: kinds, continuation: continuation)
                        resumeSettled()
                    }
                }
            } onCancel: {
                Task { @MainActor in self.cancelWaiter(id) }
            }
        }
    }

    private func cancelWaiter(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.continuation.resume()
    }

    package func cancelAllWaiters() {
        retired = true
        for id in waiters.keys { cancelWaiter(id) }
    }

    /// A callback-based operation can be abandoned before its answer
    /// arrives. The cancellation and the late answer share this claim.
    @MainActor
    package final class Request {
        private var pending: Pending?

        init(_ pending: Pending) {
            self.pending = pending
            pending.begin(.requests)
        }

        package func finish() {
            let owner = pending
            pending = nil
            owner?.end(.requests)
        }
    }
}
