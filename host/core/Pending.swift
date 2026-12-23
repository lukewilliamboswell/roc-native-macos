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

/// Work owned by one page. A suspended waiter is claimed once, on the main
/// actor, by completion, cancellation or retirement. A wait for requests also
/// waits until nothing closes (`HandleClosing`), which no page owns.
@MainActor
package final class Pending {

    package init() {}
    private struct Waiter {
        let kinds: WorkSet
        let continuation: CheckedContinuation<Void, Never>
    }

    package private(set) var posted = 0
    package private(set) var requests = 0
    private var waiters: [UInt64: Waiter] = [:]
    private var nextID: UInt64 = 0
    private var retired = false
    private var isWatchingClosing = false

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

    private func resumeSettled() {
        for (id, waiter) in waiters where isSettled(waiter.kinds) {
            cancelWaiter(id)
        }
        watchClosing()
    }

    /// A close that ends is no work of this page's, so look again then.
    private func watchClosing() {
        guard !isWatchingClosing, !waiters.isEmpty, !HandleClosing.isIdle else { return }
        isWatchingClosing = true
        HandleClosing.whenIdle { [weak self] in
            self?.isWatchingClosing = false
            self?.resumeSettled()
        }
    }

    private func isSettled(_ kinds: WorkSet) -> Bool {
        (!kinds.contains(.posted) || posted == 0) && (!kinds.contains(.requests) || requests == 0 && HandleClosing.isIdle)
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
                        watchClosing()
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
