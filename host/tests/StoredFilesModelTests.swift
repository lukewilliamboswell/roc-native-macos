import Foundation
@testable import HostCoreTests
@testable import HostTestSupport
@testable import RocHost

/// Replays the order of the operations on one stored file. What the disk keeps
/// is the model's alone, as only a power failure can show it.
@MainActor
enum StoredFilesModelTests {
    static let model = "stored_files"

    private struct Run {
        var order = StoreOrder()
        var asked = 0
        var over: Set<UInt64> = []

        mutating func perform(_ step: ItfTrace.State) throws {
            func id() throws -> UInt64 { UInt64(try require(step.picks["id"]?.int, "Missing id in \(step.action).")) }
            switch step.action {
            case "init", "cancel", "move", "quit", "exit", "crash": break
            case "ask":
                asked += 1
                order.add(UInt64(asked), try kind(step.picks["kind"]))
            case "written": _ = order.written(try id())
            case "failWrite":
                let id = try id()
                try check(order.failed(id), "Operation \(id) had ended.")
                over.insert(id)
            case "begin": try check(order.next() != nil, "Nothing could take its place.")
            case "read", "failMove": try end(placed: false)
            case "flushFolder": try end(placed: true)
            default: throw ItfProblem("Unknown action \(step.action)")
            }
        }

        private mutating func end(placed: Bool) throws {
            over.insert(try require(order.placing, "No operation is taking its place."))
            over.formUnion(order.finish(placed: placed))
        }

        private func kind(_ value: ItfValue?) throws -> StoreOrder.Kind {
            switch value {
            case .variant("Store", _): return .store
            case .variant("Remove", _): return .remove
            case .variant("Read", _): return .read
            default: throw ItfProblem("Unknown kind of operation")
            }
        }

        var line: ItfValue {
            .record([
                "operations": .list(order.operations.map { operation in
                    let kind = switch operation.kind {
                    case .store: "Store"
                    case .remove: "Remove"
                    case .read: "Read"
                    }
                    return .record(["id": .int(Int(operation.id)), "kind": .variant(kind, .tuple([])), "ready": .bool(operation.ready)])
                }),
                "placing": .int(Int(order.placing ?? 0)),
                "over": .set(Set(over.map { .int(Int($0)) })),
            ])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Run()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let variables) = step.values, let line = variables["line"],
                      (step.action == "init") == (index == 0) else { throw ItfProblem("Expected a line, with init only at step 0") }
                expected = line.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.line, stopped: true).description))
                try run.perform(step)
                guard run.line == line else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.line)
            }
        }
        return trace.states.count - 1
    }

    static let cases: [Case] = [
        Case("StoredFilesModelTests.aNewerStoreEndsTheOlderOne") {
            var order = StoreOrder()
            order.add(1, .store)
            order.add(2, .store)
            order.add(3, .read)
            try check(order.next() == nil, "Something went before a copy was whole.")
            try check(order.written(2) && order.next() == 2 && order.finish(placed: true) == [1], "The newer store did not end the older one.")
            try check(!order.written(1) && order.next() == 3, "The read did not follow.")
        },
        Case("StoredFilesModelTests.aFailedStoreEndsNothing") {
            var order = StoreOrder()
            order.add(1, .store)
            order.add(2, .store)
            order.add(3, .remove)
            try check(order.failed(2) && order.next() == 3 && order.finish(placed: false) == [], "A failure ended another operation.")
            try check(order.written(1) && order.next() == 1 && order.finish(placed: true) == [] && order.operations.isEmpty,
                      "The older store did not finish.")
        },
    ]
}
