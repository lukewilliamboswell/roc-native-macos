import Foundation

enum HandleTableModelTests {
    static let model = "handle_table"
    private static let simulationCapacity = 3

    static let cases: [Case] = [
        Case("HandleTableModelTests.fullTableTest", fullTableTest),
        Case("HandleTableModelTests.staleAfterReuseTest", staleAfterReuseTest),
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
                if index == 0 { driver = try Driver(capacity: simulationCapacity) }
                observed = try require(driver, "Replay has no handle table.").perform(action)
                guard observed == state.values else { throw ItfProblem("State differs after \(state.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: traceName, step: index, problem: String(describing: error),
                                    expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private enum Action: Equatable {
        case initialize
        case mint(Int)
        case route(Int)
        case held(Int, Int)
        case update(Int, Int, Int)
        case drainReleased

        init(_ state: ItfTrace.State) throws {
            var picks = state.picks
            func pick(_ key: String) throws -> Int {
                guard let value = picks.removeValue(forKey: key)?.int else {
                    throw ItfProblem("Missing or invalid \(key) pick for \(state.action)")
                }
                return value
            }
            switch state.action {
            case "init": self = .initialize
            case "mint": self = .mint(try pick("value"))
            case "route": self = .route(try pick("index"))
            case "held": self = .held(try pick("index"), try pick("generation"))
            case "update": self = .update(try pick("index"), try pick("generation"), try pick("value"))
            case "drainReleased": self = .drainReleased
            default: throw ItfProblem("Unknown action \(state.action)")
            }
            guard picks.isEmpty else { throw ItfProblem("Unexpected MBT picks for \(state.action): \(picks.keys.sorted())") }
        }
    }

    private final class Driver {
        let table = HandleTable()
        private let reserved: Int
        private(set) var generations: [Int]
        private var retired: [Int: Int] = [:]
        private(set) var reply: ItfValue = .variant("Initialized", .tuple([]))

        init(capacity: Int) throws {
            reserved = handleCapacity - capacity
            generations = Array(repeating: 0, count: capacity)
            // Occupy the low slots so full, retired, and lowest-free behavior
            // all run on the actual table at the model's smaller capacity.
            for _ in 0..<reserved {
                guard table.mint(.empty) != nil else { throw ItfProblem("Could not reserve a handle slot") }
            }
        }

        var count: Int { table.liveCount - reserved }
        var free: Int { table.free }

        var state: ItfValue {
            return .record([
                "slots": .list(generations.enumerated().map { index, generation in
                    .record(["generation": .int(generation), "value": .int(held(index, generation))])
                }),
                "retired": .map(Dictionary(uniqueKeysWithValues: retired.map { (.int($0.key), .int($0.value)) })),
                "liveCount": .int(count),
                "reply": reply,
            ])
        }

        @discardableResult
        func perform(_ action: Action) throws -> ItfValue {
            switch action {
            case .initialize:
                break
            case .mint(let value):
                if let box = table.mint(try entry(value)) {
                    let address = RocBoxU64.allocation(of: box)
                    let offset = address - table.slots
                    let (index, generation) = try decode(RocBoxU64.value(of: box))
                    guard offset == (reserved + index) * RocBoxU64.stride else {
                        throw ItfProblem("Minted token points at the wrong box")
                    }
                    generations[index] = generation
                    reply = .variant("Minted", .int(index))
                } else {
                    reply = .variant("Minted", .int(-1))
                }
            case .route(-1):
                var outside: UInt8 = 0
                let accepted = withUnsafeMutablePointer(to: &outside) { table.route(UnsafeMutableRawPointer($0)) }
                reply = .variant("Routed", .bool(accepted))
            case .route(let index):
                guard generations.indices.contains(index) else { throw ItfProblem("Invalid route slot \(index)") }
                let accepted = table.route(table.slots + (index + reserved) * RocBoxU64.stride)
                if accepted { retired[index] = generations[index] }
                reply = .variant("Routed", .bool(accepted))
            case .held(let index, let generation):
                try validate(index, generation)
                reply = .variant("Resolved", .int(held(index, generation)))
            case .update(let index, let generation, let value):
                try validate(index, generation)
                reply = .variant("Updated", .bool(table.update(token(index, generation), .file(try entry(value)))))
            case .drainReleased:
                let released = try table.drainReleased().map { value in
                    let (index, generation) = try decode(value)
                    if retired[index] == generation { retired.removeValue(forKey: index) }
                    return ItfValue.tuple([.int(index), .int(generation)])
                }
                reply = .variant("Drained", .list(released))
            }
            return state
        }

        func held(_ index: Int, _ generation: Int) -> Int {
            switch table.held(token(index, generation)) {
            case nil: return 0
            case .file(let entry): return Int(exactly: entry.size) ?? -1
            default: return -1
            }
        }

        private func entry(_ value: Int) throws -> FileEntry {
            guard (1...3).contains(value) else { throw ItfProblem("Unknown held value \(value)") }
            return FileEntry(path: "/model", size: UInt64(value), name: "model", mime: "text/plain")
        }

        private func token(_ index: Int, _ generation: Int) -> UInt64 {
            (UInt64(generation) << 24) | (1 << 16) | UInt64(reserved + index + 1)
        }

        private func decode(_ token: UInt64) throws -> (Int, Int) {
            let index = Int(token & 0xffff) - reserved - 1
            let generation = Int(token >> 24)
            guard generations.indices.contains(index), generation > 0, token == self.token(index, generation) else {
                throw ItfProblem("Invalid handle token \(token)")
            }
            return (index, generation)
        }

        private func validate(_ index: Int, _ generation: Int) throws {
            guard generations.indices.contains(index), (0...generations[index]).contains(generation) else {
                throw ItfProblem("Invalid index \(index) or generation \(generation)")
            }
        }
    }

    private static func fullTableTest() throws {
        let driver = try Driver(capacity: simulationCapacity)
        for (index, value) in [1, 2, 3].enumerated() {
            try driver.perform(.mint(value))
            try check(driver.reply == .variant("Minted", .int(index)), "Mint did not use slot \(index).")
        }
        try driver.perform(.mint(1))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint succeeded at capacity.")
        try driver.perform(.route(0))
        try check(driver.reply == .variant("Routed", .bool(true)), "Route did not accept a live handle.")
        try driver.perform(.mint(1))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint succeeded before draining.")
        try driver.perform(.drainReleased)
        try check(driver.reply == .variant("Drained", .list([.tuple([.int(0), .int(1)])])), "Drain omitted the retired handle.")
        try driver.perform(.mint(1))
        try check(driver.reply == .variant("Minted", .int(0)) && driver.count == 3,
                  "Mint did not reclaim the slot after draining.")
    }

    private static func staleAfterReuseTest() throws {
        let driver = try Driver(capacity: simulationCapacity)
        try driver.perform(.mint(1))
        try check(driver.reply == .variant("Minted", .int(0)), "Mint did not take slot zero.")
        try driver.perform(.route(0))
        try driver.perform(.held(0, 1))
        try check(driver.reply == .variant("Resolved", .int(1)), "The retired handle did not resolve.")
        try driver.perform(.drainReleased)
        try check(driver.reply == .variant("Drained", .list([.tuple([.int(0), .int(1)])])), "Drain omitted the retired handle.")
        try driver.perform(.mint(2))
        try check(driver.reply == .variant("Minted", .int(0)), "Mint did not reuse slot zero.")
        try driver.perform(.held(0, 1))
        try check(driver.reply == .variant("Resolved", .int(0)), "The stale handle resolved.")
        try driver.perform(.update(0, 1, 3))
        try check(driver.reply == .variant("Updated", .bool(false)), "Update accepted a stale handle.")
        try driver.perform(.held(0, 2))
        try check(driver.reply == .variant("Resolved", .int(2)), "The replacement handle did not resolve.")
    }

    private struct Walk {
        struct Slot {
            var generation = 0
            var value = 0
            var retired = false
        }

        let driver: Driver
        var slots = Array(repeating: Slot(), count: 64)
        private var seed: UInt64 = 1

        init() throws { driver = try Driver(capacity: 64) }

        mutating func draw(_ bound: Int) -> Int {
            seed = 6364136223846793005 &* seed &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }

        mutating func next() throws {
            let index = draw(slots.count)
            let generation = draw(slots[index].generation + 1)
            let value = 1 + draw(3)
            let live = slots.indices.filter { slots[$0].value > 0 && !slots[$0].retired }
            switch draw(8) {
            case 0...2: try step(.mint(value))
            case 3...4:
                try step(.route(live.isEmpty ? -1 : live[draw(live.count)]))
            case 5: try step(.held(index, generation))
            case 6: try step(.update(index, generation, value))
            default: try step(.drainReleased)
            }
        }

        mutating func step(_ action: Action) throws {
            let reply: ItfValue
            switch action {
            case .initialize:
                reply = .variant("Initialized", .tuple([]))
            case .mint(let value):
                let index = slots.firstIndex { $0.value == 0 }
                if let index {
                    slots[index].generation += 1
                    slots[index].value = value
                }
                reply = .variant("Minted", .int(index ?? -1))
            case .route(let index):
                if index >= 0 { slots[index].retired = true }
                reply = .variant("Routed", .bool(index >= 0))
            case .held(let index, let generation):
                let value = slots[index].generation == generation ? slots[index].value : 0
                reply = .variant("Resolved", .int(value))
            case .update(let index, let generation, let value):
                let found = slots[index].generation == generation && slots[index].value != 0
                if found { slots[index].value = value }
                reply = .variant("Updated", .bool(found))
            case .drainReleased:
                var drained: [ItfValue] = []
                for index in slots.indices where slots[index].retired {
                    drained.append(.tuple([.int(index), .int(slots[index].generation)]))
                    slots[index].value = 0
                    slots[index].retired = false
                }
                reply = .variant("Drained", .list(drained))
            }
            try driver.perform(action)
            try check(driver.reply == reply, "\(action) returned \(driver.reply), expected \(reply).")

            let occupied = slots.count { $0.value != 0 }
            try check(driver.count == occupied, "invLiveCountMatches after \(action).")
            try check((0...64).contains(driver.count) && driver.free == 64 - driver.count,
                      "invCapacityRespected after \(action).")
            for (index, slot) in slots.enumerated() {
                for stale in 0...slot.generation where stale < slot.generation || slot.value == 0 {
                    try check(driver.held(index, stale) == 0, "invStaleTokenNeverResolves at slot \(index) after \(action).")
                }
                if slot.retired {
                    try check(driver.held(index, slot.generation) == slot.value,
                              "invRetiredKeptUntilDrain at slot \(index) after \(action).")
                    try check(driver.generations[index] == slot.generation,
                              "invNoReuseBeforeDrain at slot \(index) after \(action).")
                }
                try check(driver.generations[index] == slot.generation &&
                          driver.held(index, slot.generation) == slot.value,
                          "Slot \(index) differs after \(action).")
            }
        }
    }

    private static func capacity64Walk() throws {
        try check(handleCapacity == 64, "The 64-slot walk must exercise the actual capacity.")
        var walk = try Walk()
        // Randomize held values while guaranteeing a visit to physical capacity.
        for _ in 0...64 {
            let value = 1 + walk.draw(3)
            try walk.step(.mint(value))
        }
        try check(walk.driver.count == 64, "The walk did not reach full capacity.")
        for _ in 0..<512 { try walk.next() }
    }

    private static func corruptedTraceFailsAtStep3() throws {
        let initialSlots = Array(repeating: ["generation": 0, "value": 0], count: simulationCapacity)
        var occupied = initialSlots
        occupied[0] = ["generation": 1, "value": 1]
        func state(_ index: Int, _ action: String, _ picks: [String: Int], _ value: [[String: Int]],
                   _ count: Int, _ tag: String, _ reply: Any) -> [String: Any] {
            return [
                "#meta": ["index": index], "handle_table::slots": value, "liveCount": count,
                "retired": ["#map": []], "reply": ["tag": tag, "value": reply],
                "mbt::actionTaken": action,
                "mbt::nondetPicks": picks.mapValues { ["tag": "Some", "value": $0] },
            ]
        }
        let states = [
            state(0, "init", [:], initialSlots, 0, "Initialized", ["#tup": []]),
            state(1, "mint", ["value": 1], occupied, 1, "Minted", 0),
            state(2, "held", ["index": 0, "generation": 1], occupied, 1, "Resolved", 1),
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
