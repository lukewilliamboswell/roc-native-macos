import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost
import Synchronization

private final class ManualTimerClock: Clock {
    typealias Instant = ContinuousClock.Instant

    private struct State {
        var current = ContinuousClock().now
        var sleeper: (Instant, CheckedContinuation<Void, Error>)?
    }

    private let state = Mutex(State())
    var now: Instant { state.withLock { $0.current } }
    let minimumResolution: Duration = .nanoseconds(1)

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if $0.current >= deadline {
                        continuation.resume()
                    } else {
                        precondition($0.sleeper == nil)
                        $0.sleeper = (deadline, continuation)
                    }
                }
            }
        } onCancel: {
            let sleeper = state.withLock { state in
                defer { state.sleeper = nil }
                return state.sleeper
            }
            sleeper?.1.resume(throwing: CancellationError())
        }
    }

    var deadline: Instant? { state.withLock { $0.sleeper?.0 } }

    func advance(_ duration: Duration) {
        let ready = state.withLock { state -> CheckedContinuation<Void, Error>? in
            state.current = state.current.advanced(by: duration)
            guard let sleeper = state.sleeper, state.current >= sleeper.0 else { return nil }
            state.sleeper = nil
            return sleeper.1
        }
        ready?.resume()
    }
}

/// Every deadline has passed.
private struct DueClock: Clock {
    let now = ContinuousClock().now
    let minimumResolution: Duration = .nanoseconds(1)
    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {}
}

@MainActor
enum TimerServiceTests {
    static let cases: [Case] = [
        Case("TimerServiceTests.intervalClampsStalledDeadlineAndCancelsSleep") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            let clock = ManualTimerClock()
            var answers: [ServiceRequest] = []
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), post: { MainActorFIFO.shared.post($0) },
                                         deliver: { id, tag, _, _, end, timer in
                precondition(tag == 5 && end == .update && timer)
                answers.append(id)
            })
            let timers = TimerService(context, clock: clock)
            let origin = clock.now
            requests.begin(7, kind: 4, handler: timers, allowsUpdates: true)
            let ticket = try require(requests[7]?.request, "Missing interval request.")
            var period = Reader([10, 0, 0, 0])
            timers.start(id: 7, kind: 4, progressMS: 0, handles: [], &period)
            try MainLoop.wait { clock.deadline == origin.advanced(by: .milliseconds(10)) }
            try check(pending.requests == 0, "An interval counted as work for await-work.")
            clock.advance(.milliseconds(45))
            try MainLoop.wait { answers.count == 1 && clock.deadline == origin.advanced(by: .milliseconds(55)) }
            clock.advance(.milliseconds(9))
            try check(answers == [ticket], "A stalled interval emitted catch-up ticks.")
            clock.advance(.milliseconds(1))
            try MainLoop.wait { answers.count == 2 && clock.deadline != nil }
            requests.cancel(7, cancelHeld: { _ in false }, drop: { _ in })
            try check(clock.deadline == nil && requests[7] == nil, "Cancellation left the interval sleeping.")
            clock.advance(.seconds(10))
            requests.teardown()
            try check(answers == [ticket, ticket] && pending.requests == 0, "A cancelled timer answered or leaked pending work.")
        },
        Case("TimerServiceTests.countsTheTimersThatRun") {
            let requests = Requests(pending: Pending())
            defer { requests.teardown() }
            for id in 1...UInt64(4) {
                requests.begin(id, kind: id == 4 ? 4 : 3, handler: nil, allowsUpdates: false)
                requests.start(offMain: requests[id]!.request) {}
            }
            @MainActor func counts() -> [Int] { [requests.taskCount(for: [3]), requests.taskCount(for: [3, 4])] }
            try check(counts() == [3, 4], "Counted \(counts()) of 3 timers and 1 interval.")
            requests.stopTask(requests[1]!.request)
            requests.finish(requests[1]!.request)
            requests.finish(requests[2]!.request)
            requests.cancel(4, cancelHeld: { _ in true }, drop: { _ in })
            try check(counts() == [1, 1], "Counted \(counts()) when one timer was left.")
        },
        Case("TimerServiceTests.inputGetsInBeforeManyTimers") {
            let requests = Requests(pending: Pending())
            var order: [UInt64] = []
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), post: { MainActorFIFO.shared.post($0) },
                                         deliver: { request, _, _, _, _, _ in
                // Longer turns only mean fewer timers in a pass.
                usleep(1000)
                order.append(request.id)
            })
            let timers = TimerService(context, clock: DueClock())
            let ids = (1...40).map(UInt64.init)
            let input = MainActorOrderTests.InputPort(ran: { order.count })
            defer {
                input.close()
                requests.teardown()
            }
            for id in ids {
                requests.begin(id, kind: 3, handler: timers, allowsUpdates: false)
                var delay = Reader([1, 0, 0, 0])
                timers.start(id: id, kind: 3, progressMS: 0, handles: [], &delay)
            }
            input.send()
            try MainLoop.wait { order.count == ids.count && input.waited.count == 1 }
            try check(order.sorted() == ids, "A timer due with others was lost or ran twice.")
            try check(input.waited[0] <= 18, "Input waited for \(input.waited[0]) of \(ids.count) timers.")
        },
    ]
}
