import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum HandleTableModelTests {
    static let model = "handle_table"
    nonisolated private static let simulationCapacity = 3

    static let cases: [Case] = [
        Case("HandleTableModelTests.batchLookupIncludesOnlyFilesBeforeDrain") {
            let table = HandleTable(capacity: 2)
            let file = Resource(1), other = Resource(2)
            let fileBox = try require(table.mint(file, as: .file), "Failed to mint the file.")
            let otherBox = try require(table.mint(other, as: .testOnly), "Failed to mint the other resource.")
            let fileToken = RocBoxU64.value(of: fileBox), otherToken = RocBoxU64.value(of: otherBox)
            try check(table.route(RocBoxU64.allocation(of: fileBox)), "Failed to retire the file.")
            try check(table.route(RocBoxU64.allocation(of: otherBox)), "Failed to retire the other resource.")
            try check(table.held(fileToken, as: .file) == nil, "Ordinary lookup accepted a retired file.")
            try check(table.batchFileResource(fileToken) === file, "The batch could not resolve the retired file.")
            try check(table.batchFileResource(otherToken) == nil, "The batch resolved a retired non-file resource.")
            try check(table.drainReleased() == [fileToken, otherToken], "The resources did not drain in order.")
            try check(table.batchFileResource(fileToken) == nil && file.calls == 1 && other.calls == 1,
                      "The drain did not release both resources and invalidate the file token.")
        },
        Case("HandleTableModelTests.fullTableTest", fullTableTest),
        Case("HandleTableModelTests.staleAfterReuseTest", staleAfterReuseTest),
        Case("HandleTableModelTests.wrongKindTest", wrongKindTest),
        Case("HandleTableModelTests.kindLimitTest", kindLimitTest),
        Case("HandleTableModelTests.discardTest", discardTest),
        Case("HandleTableModelTests.capacity64Walk", capacity64Walk),
        Case("HandleTableModelTests.corruptedTraceFailsAtStep3", corruptedTraceFailsAtStep3),
    ]

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw ItfProblem("\(model) \(file.path): Could not read ITF trace. \(error.localizedDescription)")
        }
        let traceName = file.path
        let trace: ItfTrace
        do {
            trace = try ItfTrace(data: data)
        } catch {
            throw ItfProblem("\(model) \(traceName): \(error)")
        }
        var driver: Driver?
        var observed: ItfValue?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let state = try trace.state(at: index)
                expected = state.values.description
                let action = try Action(state)
                guard (action == .initialize) == (index == 0) else {
                    throw ItfProblem("Expected init only at step 0")
                }
                let stopping = ReplayFailure(model: model, trace: traceName, step: index,
                                             problem: "Swift stopped during \(state.action)",
                                             expected: expected, observed: observed, stopped: true)
                try report(.step(stopping.description))
                if index == 0 { driver = Driver(capacity: simulationCapacity) }
                observed = try require(driver, "Replay has no handle table.").perform(action)
                guard observed == state.values else { throw ItfProblem("State differs after \(state.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: traceName, step: index, problem: String(describing: error),
                                    expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private struct Token: Equatable {
        let index: Int
        let generation: Int
        let kind: HandleKind

        init(_ index: Int, _ generation: Int, _ kind: HandleKind) {
            self.index = index
            self.generation = generation
            self.kind = kind
        }

        var raw: UInt64 {
            (UInt64(generation) << 24) | (UInt64(kind.rawValue) << 16) | UInt64(index + 1)
        }

        var itf: ItfValue { .tuple([.int(index), .int(generation), .int(Int(kind.rawValue))]) }
    }

    private enum Action: Equatable {
        case initialize
        case mint(HandleKind, Int)
        case route(Int)
        case held(Token, HandleKind)
        case update(Token, HandleKind, Int)
        case drainReleased
        case discard

        init(_ state: ItfTrace.State) throws {
            var picks = state.picks
            func pickInt(_ key: String) throws -> Int {
                try require(picks.removeValue(forKey: key)?.int, "Missing or invalid \(key) pick for \(state.action).")
            }
            func kind(_ number: Int?) throws -> HandleKind {
                guard let number, let raw = UInt8(exactly: number), let kind = HandleKind(rawValue: raw) else {
                    throw ItfProblem("Unknown handle kind \(String(describing: number))")
                }
                return kind
            }
            func pickToken() throws -> Token {
                guard case .tuple(let values) = picks.removeValue(forKey: "token"), values.count == 3,
                      let index = values[0].int, let generation = values[1].int else {
                    throw ItfProblem("Missing or invalid token pick for \(state.action)")
                }
                return Token(index, generation, try kind(values[2].int))
            }
            switch state.action {
            case "init": self = .initialize
            case "mint": self = .mint(try kind(pickInt("kind")), try pickInt("value"))
            case "route": self = .route(try pickInt("index"))
            case "held": self = .held(try pickToken(), try kind(pickInt("kind")))
            case "update": self = .update(try pickToken(), try kind(pickInt("kind")), try pickInt("value"))
            case "drainReleased": self = .drainReleased
            case "discard": self = .discard
            default: throw ItfProblem("Unknown action \(state.action)")
            }
            guard picks.isEmpty else { throw ItfProblem("Unexpected MBT picks for \(state.action): \(picks.keys.sorted())") }
        }
    }

    private final class Resource: HeldResource {
        let value: Int
        private(set) var calls = 0

        init(_ value: Int) { self.value = value }
        func released() { calls += 1 }
    }

    private final class Driver {
        struct Slot {
            var generation = 0
            var kind: HandleKind?
            var resource: Int?
        }

        let table: HandleTable
        let capacity: Int
        private(set) var slots: [Slot] = []
        private(set) var fresh = 0
        private(set) var freeSlots: [Int] = []
        private(set) var retired: [Token] = []
        private var resources: [Resource] = []
        private(set) var reply: ItfValue = .variant("Initialized", .tuple([]))

        init(capacity: Int = simulationCapacity) {
            table = HandleTable(capacity: capacity)
            self.capacity = capacity
        }

        private var state: ItfValue {
            .record([
                "slots": .list(slots.map { slot in
                    .record([
                        "generation": .int(slot.generation),
                        "kind": .int(slot.kind.map { Int($0.rawValue) } ?? 0),
                        "resource": .int(slot.resource.map { $0 + 1 } ?? 0),
                        "value": .int(slot.resource.map { resources[$0].value } ?? 0),
                    ])
                }),
                "fresh": .int(fresh),
                "freeSlots": .list(freeSlots.map(ItfValue.int)),
                "retired": .list(retired.map(\.itf)),
                "liveCount": .int(table.liveCount),
                "releases": .map(Dictionary(uniqueKeysWithValues: resources.enumerated().map {
                    (.int($0.offset + 1), .int($0.element.calls))
                })),
                "reply": reply,
            ])
        }

        func token(at index: Int) -> Token? {
            guard slots.indices.contains(index) else { return nil }
            let slot = slots[index]
            return slot.kind.map { Token(index, slot.generation, $0) }
        }

        @discardableResult
        func perform(_ action: Action) throws -> ItfValue {
            let expected: ItfValue
            switch action {
            case .initialize:
                expected = .variant("Initialized", .tuple([]))
            case .mint(let kind, let value):
                let occupied = slots.count { $0.kind == kind }
                let available = occupied < kind.cap(in: capacity) ? freeSlots.last ?? (fresh < capacity ? fresh : nil) : nil
                expected = .variant("Minted", .int(available ?? -1))
                let resource = Resource(value)
                let box = table.mint(resource, as: kind)
                let index: Int
                if let box {
                    let token = try decode(RocBoxU64.value(of: box))
                    let offset = RocBoxU64.allocation(of: box) - table.slots
                    index = token.index
                    try check(offset == index * RocBoxU64.stride && token.kind == kind &&
                              token.generation == (index < slots.count ? slots[index].generation : 0) + 1,
                              "Minted token has the wrong slot, kind, or generation.")
                    if index == slots.count { slots.append(Slot()) }
                    if freeSlots.last != index { fresh += 1 }
                    slots[index] = Slot(generation: token.generation, kind: kind, resource: resources.count)
                    freeSlots.removeAll { $0 == index }
                    resources.append(resource)
                } else {
                    index = -1
                }
                reply = .variant("Minted", .int(index))
            case .route(-1):
                var outside: UInt8 = 0
                let accepted = withUnsafeMutablePointer(to: &outside) { table.route(UnsafeMutableRawPointer($0)) }
                expected = .variant("Routed", .bool(false))
                reply = .variant("Routed", .bool(accepted))
            case .route(let index):
                try check((0..<capacity).contains(index), "Invalid route slot \(index).")
                let accepted = table.route(table.slots + index * RocBoxU64.stride)
                if accepted {
                    retired.append(try require(token(at: index), "Routed slot has no token."))
                }
                expected = .variant("Routed", .bool(true))
                reply = .variant("Routed", .bool(accepted))
            case .held(let token, let kind):
                try validate(token)
                let resource = expectedResource(token, as: kind)
                expected = .variant("Resolved", .int(resource.map { resources[$0].value } ?? 0))
                let held = table.held(token.raw, as: kind) as? Resource
                reply = .variant("Resolved", .int(held?.value ?? 0))
            case .update(let token, let kind, let value):
                try validate(token)
                expected = .variant("Updated", .bool(expectedResource(token, as: kind) != nil))
                let resource = Resource(value)
                let updated = table.update(token.raw, with: resource, as: kind)
                if updated {
                    slots[token.index].resource = resources.count
                    resources.append(resource)
                }
                reply = .variant("Updated", .bool(updated))
            case .drainReleased:
                expected = .variant("Drained", .list(retired.map(\.itf)))
                let drained = try table.drainReleased().map(decode)
                for token in drained { clear(token.index) }
                retired.removeAll()
                reply = .variant("Drained", .list(drained.map(\.itf)))
            case .discard:
                table.discard()
                for index in slots.indices { clear(index) }
                freeSlots.removeAll()
                fresh = 0
                retired.removeAll()
                expected = .variant("Discarded", .tuple([]))
                reply = expected
            }
            try check(expected == reply, "\(action) returned \(reply), expected \(expected).")
            try verifyOwnership()
            return state
        }

        private func expectedResource(_ token: Token, as kind: HandleKind) -> Int? {
            guard token == self.token(at: token.index), token.kind == kind, !retired.contains(token) else { return nil }
            return slots[token.index].resource
        }

        private func validate(_ token: Token) throws {
            // A slot the table has yet to use has had no generation.
            let latest = slots.indices.contains(token.index) ? slots[token.index].generation : 0
            try check((0..<capacity).contains(token.index) && (0...latest).contains(token.generation),
                      "Invalid slot or generation in token \(token).")
        }

        private func decode(_ raw: UInt64) throws -> Token {
            let index = Int(raw & 0xffff) - 1
            let generation = Int(raw >> 24)
            let kind = try require(HandleKind.of(raw), "Invalid kind in token \(raw).")
            let token = Token(index, generation, kind)
            try check((0..<capacity).contains(index) && generation > 0 && token.raw == raw, "Invalid handle token \(raw).")
            return token
        }

        private func clear(_ index: Int) {
            slots[index].kind = nil
            slots[index].resource = nil
            freeSlots.append(index)
        }

        private func verifyOwnership() throws {
            let occupied = Set(slots.compactMap(\.resource))
            try check(table.liveCount == occupied.count && occupied.count + freeSlots.count == fresh,
                      "Slot occupancy differs from the handle count.")
            for kind in [HandleKind.file, .testOnly] {
                let count = slots.count { $0.kind == kind }
                try check(table.liveCount(of: kind) == count &&
                          table.free(of: kind) == min(capacity - occupied.count, kind.cap(in: capacity) - count),
                          "Wrong live or free count for kind \(kind).")
            }
            for (id, resource) in resources.enumerated() {
                try check(resource.calls == (occupied.contains(id) ? 0 : 1),
                          "Resource \(id + 1) received \(resource.calls) release callbacks.")
            }
            for index in slots.indices {
                for kind in [HandleKind.file, .testOnly] {
                    let token = Token(index, slots[index].generation, kind)
                    let expected = expectedResource(token, as: kind).map { resources[$0] }
                    let held = table.held(token.raw, as: kind) as? Resource
                    try check(held === expected, "Lookup returned the wrong resource at slot \(index).")
                }
            }
        }
    }

    private static func fullTableTest() throws {
        let driver = Driver()
        for value in 1...3 { try driver.perform(.mint(.file, value)) }
        try driver.perform(.mint(.file, 1))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint succeeded at capacity.")
        try driver.perform(.route(0))
        try driver.perform(.mint(.file, 1))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint succeeded before draining.")
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.file, 1))
        try check(driver.reply == .variant("Minted", .int(0)), "Mint did not reclaim the slot after draining.")
    }

    private static func staleAfterReuseTest() throws {
        let driver = Driver()
        let first = Token(0, 1, .file)
        try driver.perform(.mint(.file, 1))
        try driver.perform(.route(0))
        try driver.perform(.held(first, .file))
        try driver.perform(.update(first, .file, 3))
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.file, 2))
        try driver.perform(.held(first, .file))
        try driver.perform(.update(first, .file, 3))
        try driver.perform(.held(Token(0, 2, .file), .file))
    }

    private static func wrongKindTest() throws {
        let driver = Driver()
        let token = Token(0, 1, .file)
        try driver.perform(.mint(.file, 1))
        try driver.perform(.held(token, .testOnly))
        try driver.perform(.update(token, .testOnly, 3))
        try driver.perform(.held(Token(0, 1, .testOnly), .testOnly))
        try driver.perform(.held(token, .file))
    }

    private static func kindLimitTest() throws {
        let driver = Driver()
        try driver.perform(.mint(.testOnly, 1))
        try driver.perform(.mint(.testOnly, 2))
        try driver.perform(.mint(.testOnly, 3))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint exceeded the kind's limit.")
        try driver.perform(.mint(.file, 3))
        try check(driver.reply == .variant("Minted", .int(2)), "A kind at its limit blocked a different kind.")
    }

    private static func discardTest() throws {
        let driver = Driver()
        try driver.perform(.mint(.file, 1))
        try driver.perform(.mint(.testOnly, 2))
        try driver.perform(.route(0))
        try driver.perform(.discard)
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.file, 3))
        try driver.perform(.held(Token(0, 1, .file), .file))
    }

    private static func capacity64Walk() throws {
        try check(workerHandleCapacity == 64, "The walk must exercise the actual capacity.")
        let driver = Driver(capacity: workerHandleCapacity)
        var seed: UInt64 = 1
        func draw(_ bound: Int) -> Int {
            seed = 6364136223846793005 &* seed &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }

        for _ in 0...workerHandleCapacity { try driver.perform(.mint(.file, 1 + draw(3))) }
        try check(driver.table.liveCount == workerHandleCapacity, "The walk did not reach full capacity.")
        try driver.perform(.discard)

        for _ in 0..<512 {
            let index = draw(workerHandleCapacity)
            let generation = index < driver.slots.count ? draw(driver.slots[index].generation + 1) : 0
            let token = Token(index, generation, draw(2) == 0 ? .file : .testOnly)
            let kind: HandleKind = draw(2) == 0 ? .file : .testOnly
            let live = driver.slots.indices.filter { index in
                driver.slots[index].resource != nil && !driver.retired.contains(where: { $0.index == index })
            }
            switch draw(10) {
            case 0...3: try driver.perform(.mint(kind, 1 + draw(3)))
            case 4: try driver.perform(.route(live.isEmpty ? -1 : live[draw(live.count)]))
            case 5: try driver.perform(.held(token, kind))
            case 6: try driver.perform(.update(token, kind, 1 + draw(3)))
            case 7 where !live.isEmpty:
                let current = try require(driver.token(at: live[draw(live.count)]), "Missing live token.")
                try driver.perform(.update(current, current.kind, 1 + draw(3)))
            case 8: try driver.perform(.drainReleased)
            default: try driver.perform(.discard)
            }
        }
    }

    private static func corruptedTraceFailsAtStep3() throws {
        let occupied = [["generation": 1, "value": 1, "kind": 1, "resource": 1]]
        func state(_ index: Int, _ action: String, _ picks: [String: Any], _ slots: [[String: Int]],
                   _ count: Int, _ tag: String, _ reply: Any) -> [String: Any] {
            return [
                "#meta": ["index": index], "handle_table::slots": slots, "liveCount": count,
                "retired": [], "freeSlots": [Int](), "fresh": count,
                "releases": ["#map": count == 0 ? [] : [[1, 0]]],
                "reply": ["tag": tag, "value": reply], "mbt::actionTaken": action,
                "mbt::nondetPicks": picks.mapValues { ["tag": "Some", "value": $0] },
            ]
        }
        let states = [
            state(0, "init", [:], [], 0, "Initialized", ["#tup": []]),
            state(1, "mint", ["value": 1, "kind": 1], occupied, 1, "Minted", 0),
            state(2, "held", ["token": ["#tup": [0, 1, 1]], "kind": 1], occupied, 1, "Resolved", 1),
            state(3, "route", ["index": 1], occupied, 1, "Routed", true),
        ]
        let trace = try JSONSerialization.data(withJSONObject: [
            "vars": states[0].keys.filter { $0 != "#meta" },
            "states": states,
        ])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("model-replay-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent(model, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("corrupted.itf.json")
        try trace.write(to: file)
        let result = try ChildRun.run(["--traces", root.path])
        try check(!result.timedOut && result.reason == .exit && result.status == 1,
                  "Corrupted replay should exit with status 1.\n\(result.errorText)")
        let stoppedStep = "\(root.lastPathComponent)/\(model)/\(file.lastPathComponent) step 3: Swift stopped during route"
        try check(result.errorText.contains("roc_dealloc of a handle that is not live") &&
                  result.errorText.contains("FAIL \(model) /") && result.errorText.contains(stoppedStep),
                  "Corrupted replay did not report the host's fatal and the stopped step.\n\(result.errorText)")
        try check(result.errorText.contains("model: {") && result.errorText.contains("reply: Routed(true)") &&
                  result.errorText.contains("last Swift: {") && result.errorText.contains("reply: Resolved(1)"),
                  "Corrupted replay did not show the model and last observed Swift state.\n\(result.errorText)")
    }
}
