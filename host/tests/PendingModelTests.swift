import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum PendingModelTests {
    static let model = "pending"
    private enum Mask: Int {
        case posted = 1, requests, both

        var work: WorkSet {
            switch self {
            case .posted: .posted
            case .requests: .requests
            case .both: .all
            }
        }
    }

    private static func pump(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
        try check(done(), "A pending-work waiter did not settle.")
    }

    private static let nothing = SharedWork(isIdle: { true }, whenIdle: { $0() })

    private final class HeldClose: ExclusiveResource {
        let mayEnd = DispatchSemaphore(value: 0)
        func close() { mayEnd.wait() }
    }

    /// Observe real suspended tasks. Pending claims waiters on the main actor
    /// before their tasks run. If several were claimed together, the trace
    /// can observe their returns in any order.
    @MainActor private final class Run {
        // The model knows only the work of its page.
        let pending = Pending(closes: nothing, queue: nothing)
        var masks: [Mask] = []
        var tasks: [Task<Void, Never>] = []
        var waiting: Set<Int> = []
        var completed: Set<Int> = []
        var cancelled: Set<Int> = []
        var returned: [Int] = []
        var retired = false

        func wait(_ mask: Mask) throws {
            let id = masks.count
            masks.append(mask)
            waiting.insert(id)
            tasks.append(Task { @MainActor in
                await self.pending.settled(mask.work)
                if Task.isCancelled || self.retired { self.cancelled.insert(id) }
                self.waiting.remove(id)
                self.completed.insert(id)
            })
            try pump { self.pending.waiterCount == self.waiting.count }
            try check(waiting.contains(id), "A waiter returned before the work ended.")
        }

        func cancel(_ id: Int) throws {
            guard tasks.indices.contains(id) else { throw ItfProblem("Invalid waiter id \(id)") }
            tasks[id].cancel()
            try pump { !self.waiting.contains(id) }
        }

        func finish() throws {
            try pump { self.waiting.count == self.pending.waiterCount }
        }

        func close() {
            retired = true
            pending.cancelAllWaiters()
        }

        func perform(_ step: ItfTrace.State) throws {
            func number(_ key: String) throws -> Int {
                try require(step.picks[key]?.int, "Missing \(key) in \(step.action).")
            }
            func work(_ key: String) throws -> Mask {
                let mask = try number(key)
                guard let kind = Mask(rawValue: mask) else { throw ItfProblem("Invalid work mask \(mask)") }
                return kind
            }
            switch step.action {
            case "init": break
            case "begin": pending.begin(try work("kind").work)
            case "end": pending.end(try work("kind").work)
            case "endThenBegin":
                let kind = try work("kind").work
                pending.end(kind)
                pending.begin(kind)
            case "wait":
                let id = try number("id")
                try check(id == masks.count, "Waiter id \(id) is out of sequence.")
                try wait(try work("kinds"))
            case "cancelWaiter": try cancel(try number("id"))
            case "cancelAllWaiters": close()
            case "resume":
                let id = try number("id")
                guard completed.remove(id) != nil else { throw ItfProblem("Waiter \(id) has no return to observe") }
                returned.append(id)
            default: throw ItfProblem("Unknown pending-work action \(step.action)")
            }
            try finish()
        }

        var state: ItfValue {
            .record(["state": .record([
                "posts": .int(pending.posted), "jobs": .int(pending.requests),
                "masks": .list(masks.map { .int($0.rawValue) }),
                "waiting": .set(Set(waiting.map(ItfValue.int))),
                "ready": .set(Set(completed.map(ItfValue.int))),
                "cancelled": .set(Set(cancelled.map(ItfValue.int))),
                "returned": .list(returned.map(ItfValue.int)), "retired": .bool(retired),
            ])])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Run()
        defer { run.close() }
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard (step.action == "init") == (index == 0) else { throw ItfProblem("Expected init only at step 0") }
                expected = step.values.description
                let stopped = ReplayFailure(model: model, trace: file.path, step: index,
                                            problem: "Swift stopped during \(step.action)",
                                            expected: expected, observed: run.state, stopped: true)
                try report(.step(stopped.description))
                try run.perform(step)
                guard run.state == step.values else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.state)
            }
        }
        try check(!trace.states.isEmpty, "The pending-work trace has no initial state.")
        run.close()
        try run.finish()
        try check(run.waiting.isEmpty, "A truncated trace left a waiter behind.")
        return trace.states.count - 1
    }

    static let cases: [Case] = [
        // The process has a message and a close of others, as when another case left
        // them. The queue is not idle while one of its jobs runs.
        Case("PendingModelTests.workOfOthersReachesNoRun") {
            let close = HeldClose()
            defer { close.mayEnd.signal() }
            HandleClosing.close(close)
            var result: Result<Void, any Error>?
            MainActorFIFO.shared.post {
                result = Result {
                    let run = Run()
                    defer { run.close() }
                    let request = Pending.Request(run.pending)
                    try run.wait(.both)
                    request.finish()
                    try run.finish()
                    try check(!MainActorFIFO.shared.isIdle && !HandleClosing.isIdle, "Nothing of the others was held.")
                    try check(run.completed == [0], "A run waited for what other work left in the process.")
                }
            }
            try pump { result != nil }
            try result!.get()
        },
        Case("PendingModelTests.cancelledRequestEndsTest") {
            let run = Run()
            defer { run.close() }
            let request = Pending.Request(run.pending)
            try run.wait(.both)
            request.finish() // cancellation
            request.finish() // a callback already on its way
            try run.finish()
            try check(run.pending.requests == 0 && run.completed == [0], "A cancelled request did not finish exactly once.")
        },
        Case("PendingModelTests.cancelledWaiterResumesOnceTest") {
            for winner in 0..<3 {
                let run = Run()
                defer { run.close() }
                run.pending.begin(.requests)
                try run.wait(.requests)
                // Race the driver's timeout cancellation with normal completion
                // or teardown in the same main-actor turn.
                run.tasks[0].cancel()
                if winner == 0 { try run.cancel(0) }
                if winner == 1 { run.close() }
                run.pending.end(.requests)
                run.close()
                try run.finish()
                try check(run.pending.waiterCount == 0 && run.cancelled == [0] && run.completed == [0],
                          "The waiter was lost during cancellation, completion or teardown.")
            }
        },
        Case("PendingModelTests.twoWaitersTest") {
            let run = Run()
            defer { run.close() }
            run.pending.begin(.requests)
            run.pending.begin(.posted)
            try run.wait(.posted)
            try run.wait(.both)
            run.pending.end(.posted)
            try run.finish()
            try check(run.completed == [0] && run.waiting == [1], "A posted-only waiter waited for a request.")
            run.pending.end(.requests)
            try run.finish()
            try check(run.completed == [0, 1], "The second waiter did not resume.")
        },
        Case("PendingModelTests.bodyPostsMoreTest") {
            let run = Run()
            defer { run.close() }
            run.pending.begin(.posted)
            try run.wait(.posted)
            run.pending.begin(.posted)
            run.pending.end(.posted)
            try check(run.pending.waiterCount == 1, "An outer callback ignored work it posted.")
            run.pending.end(.posted)
            // The waiter was claimed, but cannot run until the actor is free.
            run.pending.begin(.posted)
            try pump { run.pending.waiterCount == 1 || !run.completed.isEmpty }
            try check(run.completed.isEmpty, "The driver missed work posted before it ran.")
            run.pending.end(.posted)
            try run.finish()
            try check(run.completed == [0], "Nested posted work stranded the waiter.")
        },
        Case("PendingModelTests.seededWalk") {
            var seed: UInt64 = 0x5e771ed
            func draw(_ bound: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int(seed >> 32) % bound
            }
            for _ in 0..<24 {
                let run = Run()
                defer { run.close() }
                let count = 1 + draw(6)
                var posts = 1 + draw(4), jobs = 1 + draw(4)
                for _ in 0..<posts { run.pending.begin(.posted) }
                for _ in 0..<jobs { run.pending.begin(.requests) }
                for _ in 0..<count { try run.wait([.posted, .requests, .both][draw(3)]) }
                while posts + jobs > 0 {
                    if draw(3) == 0 { try run.cancel(draw(count)) }
                    if draw(posts + jobs) < posts {
                        posts -= 1
                        run.pending.end(.posted)
                    } else {
                        jobs -= 1
                        run.pending.end(.requests)
                    }
                    try run.finish()
                    let expected = Set(run.masks.indices.filter { id in
                        let mask = run.masks[id]
                        return !run.cancelled.contains(id) &&
                            ((posts > 0 && mask != .requests) || (jobs > 0 && mask != .posted))
                    })
                    try check(run.waiting == expected && run.pending.waiterCount == expected.count &&
                              run.pending.posted == posts && run.pending.requests == jobs,
                              "Pending work diverged from the seeded walk.")
                }
                try check(run.completed == Set(0..<count), "A waiter never resumed.")
            }
        },
    ]
}
