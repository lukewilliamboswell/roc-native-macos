import CoreFoundation
import Foundation

indirect enum ItfValue: Hashable, Sendable, CustomStringConvertible {
    case number(String)
    case bool(Bool)
    case text(String)
    case list([ItfValue])
    case set(Set<ItfValue>)
    case map([ItfValue: ItfValue])
    case tuple([ItfValue])
    case record([String: ItfValue])
    case variant(String, ItfValue)

    static func int(_ value: Int) -> Self { .number(String(value)) }

    var int: Int? {
        if case .number(let value) = self { return Int(value) }
        return nil
    }

    var description: String {
        switch self {
        case .number(let value): return value
        case .bool(let value): return String(value)
        case .text(let value): return String(reflecting: value)
        case .list(let values): return "[\(values.map(\.description).joined(separator: ", "))]"
        case .set(let values): return "{\(values.map(\.description).sorted().joined(separator: ", "))}"
        case .map(let entries):
            return "Map(\(entries.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", ")))"
        case .tuple(let values): return "(\(values.map(\.description).joined(separator: ", ")))"
        case .record(let entries):
            return "{\(entries.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", "))}"
        case .variant(let tag, let value): return "\(tag)(\(value))"
        }
    }

    init(json: Any) throws {
        switch json {
        case let object as [String: Any]:
            switch object.keys.sorted() {
            case ["#bigint"]:
                guard let value = object["#bigint"] as? String, Self.isInteger(value) else {
                    throw ItfProblem("Invalid #bigint")
                }
                self = .number(value)
            case ["#set"]:
                let members = try Self.values(object["#set"], field: "#set")
                let set = Set(members)
                guard set.count == members.count else { throw ItfProblem("Duplicate #set value") }
                self = .set(set)
            case ["#map"]:
                guard let pairs = object["#map"] as? [[Any]] else { throw ItfProblem("Invalid #map") }
                var map: [ItfValue: ItfValue] = [:]
                for pair in pairs {
                    guard pair.count == 2 else { throw ItfProblem("Invalid #map pair") }
                    let key = try Self(json: pair[0])
                    guard map[key] == nil else { throw ItfProblem("Duplicate #map key") }
                    map[key] = try Self(json: pair[1])
                }
                self = .map(map)
            case ["#tup"]:
                self = .tuple(try Self.values(object["#tup"], field: "#tup"))
            case ["tag", "value"]:
                guard let tag = object["tag"] as? String, let value = object["value"] else {
                    throw ItfProblem("Invalid ITF variant")
                }
                self = .variant(tag, try Self(json: value))
            default:
                guard !object.keys.contains(where: { $0.hasPrefix("#") }) else {
                    throw ItfProblem("Unknown ITF wrapper")
                }
                self = .record(try object.mapValues(Self.init(json:)))
            }
        case let array as [Any]:
            self = .list(try array.map(Self.init(json:)))
        case let value as String:
            self = .text(value)
        case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID():
            self = .bool(value.boolValue)
        case let value as NSNumber where Self.isInteger(value.stringValue):
            self = .number(value.stringValue)
        default:
            throw ItfProblem("Unknown ITF value")
        }
    }

    private static func values(_ json: Any?, field: String) throws -> [ItfValue] {
        guard let array = json as? [Any] else { throw ItfProblem("Invalid \(field)") }
        return try array.map(Self.init(json:))
    }

    private static func isInteger(_ value: String) -> Bool {
        let digits = value.first == "-" ? value.utf8.dropFirst() : value.utf8[...]
        return !digits.isEmpty && digits.allSatisfy { (48...57).contains($0) }
    }
}

struct ItfProblem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct ItfTrace {
    struct State {
        let action: String
        let picks: [String: ItfValue]
        let values: ItfValue
    }

    private let variables: Set<String>
    let states: [Any]

    init(data: Data) throws {
        guard let trace = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let variables = trace["vars"] as? [String],
              let states = trace["states"] as? [Any], !states.isEmpty else {
            throw ItfProblem("Expected ITF variables and at least one state")
        }
        self.variables = Set(variables.map(Self.name))
        guard self.variables.count == variables.count else {
            throw ItfProblem("Duplicate ITF variables after removing module qualifiers")
        }
        self.states = states
    }

    func state(at index: Int) throws -> State {
        guard var raw = states[index] as? [String: Any] else { throw ItfProblem("Expected an ITF state") }
        guard let metadata = raw.removeValue(forKey: "#meta") as? [String: Any],
              let number = metadata["index"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              Int(number.stringValue) == index else {
            throw ItfProblem("Expected state index \(index)")
        }
        var fields: [String: ItfValue] = [:]
        for (key, value) in raw {
            let name = Self.name(key)
            guard fields[name] == nil else { throw ItfProblem("Duplicate ITF state field \(name)") }
            fields[name] = try ItfValue(json: value)
        }
        guard Set(fields.keys) == variables else { throw ItfProblem("State fields do not match ITF variables") }
        guard case .text(let action) = fields.removeValue(forKey: "mbt::actionTaken"),
              case .record(let options) = fields.removeValue(forKey: "mbt::nondetPicks") else {
            throw ItfProblem("Missing MBT action or picks")
        }
        var picks: [String: ItfValue] = [:]
        var names: Set<String> = []
        for (key, option) in options {
            let name = Self.name(key)
            guard names.insert(name).inserted else { throw ItfProblem("Duplicate MBT pick \(name)") }
            switch option {
            case .variant("Some", let value): picks[name] = value
            case .variant("None", .tuple([])): break
            default: throw ItfProblem("Expected Some or None for MBT pick \(key)")
            }
        }
        return State(action: Self.name(action), picks: picks, values: .record(fields))
    }

    private static func name(_ qualified: String) -> String {
        if qualified.hasPrefix("mbt::") { return qualified }
        return qualified.components(separatedBy: "::").last!
    }
}

struct ReplayFailure: Error, CustomStringConvertible {
    let model: String
    let trace: String
    let step: Int
    let problem: String
    let expected: String
    let observed: ItfValue?
    var stopped = false

    var description: String {
        let swift = stopped ? "last Swift" : "Swift"
        let state = observed.map(\.description) ?? "Unavailable before initialization"
        return "\(model) \(trace) step \(step): \(problem)\n  model: \(expected)\n  \(swift): \(state)"
    }
}

enum ReplayEvent: Codable {
    case step(String)
    case traceComplete
    case passed(String)
    case failed(String)
    case complete
}

@MainActor
enum ReplayModels {
    static let workerOption = "--replay-models-worker"

    private enum Model {
        case replay(@MainActor (URL, (ReplayEvent) throws -> Void) throws -> Int)
        case witnessOnly
    }

    private static let models: [String: Model] = [
        HandleTableModelTests.model: .replay(HandleTableModelTests.replay),
        KeyFocusModelTests.model: .replay(KeyFocusModelTests.replay),
        MediaQueriesModelTests.model: .replay(MediaQueriesModelTests.replay),
        PendingModelTests.model: .replay(PendingModelTests.replay),
        TurnQueueModelTests.model: .replay(TurnQueueModelTests.replay),
    ]
    #if !CORE_TEST
    private static let hostModels: [String: Model] = [
        KeyDispatchModelTests.model: .replay(KeyDispatchModelTests.replay),
        MenuMirrorModelTests.model: .replay(MenuMirrorModelTests.replay),
        ToolbarItemsModelTests.model: .replay(ToolbarItemsModelTests.replay),
        ObserveDetailLaneModelTests.model: .replay(ObserveDetailLaneModelTests.replay),
        ObserveWriterModelTests.model: .replay(ObserveWriterModelTests.replay),
        ObserveThreadsModelTests.model: .replay(ObserveThreadsModelTests.replay),
        HeldEffectsModelTests.model: .replay(HeldEffectsModelTests.replay),
        GrantsModelTests.model: .replay(GrantsModelTests.replay),
        ServiceRequestsModelTests.model: .replay(ServiceRequestsModelTests.replay),
        EffectRecordsModelTests.model: .replay(EffectRecordsModelTests.replay),
        FrameRecordsModelTests.model: .replay(FrameRecordsModelTests.replay),
        RunLoopPassesModelTests.model: .replay(RunLoopPassesModelTests.replay),
        RowWindowModelTests.model: .replay(RowWindowModelTests.replay),
        ListSelectionModelTests.model: .replay(ListSelectionModelTests.replay),
        ListColumnsModelTests.model: .replay(ListColumnsModelTests.replay),
        OutlineRowsModelTests.model: .replay(OutlineRowsModelTests.replay),
        WindowOwnershipModelTests.model: .replay(WindowOwnershipModelTests.replay),
        WindowFrameModelTests.model: .replay(WindowFrameModelTests.replay),
        SplitPanesModelTests.model: .replay(SplitPanesModelTests.replay),
        PopoverModelTests.model: .replay(PopoverModelTests.replay),
        DatePickerModelTests.model: .replay(DatePickerModelTests.replay),
        TextFieldModelTests.model: .replay(TextFieldModelTests.replay),
        TokenFieldModelTests.model: .replay(TokenFieldModelTests.replay),
        AnnouncementsModelTests.model: .replay(AnnouncementsModelTests.replay),
    ]
    #endif

    private static func lookup(_ name: String) -> Model? {
        #if !CORE_TEST
        if let model = hostModels[name] { return model }
        #endif
        return models[name]
    }

    // The worker checkpoints each step over stdout before touching the table.
    // The supervisor retains that context even if Swift exits or traps.
    static func supervise(_ directory: String) throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [workerOption, directory]
        let pipe = Pipe()
        child.standardOutput = pipe
        try child.run()
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        let decoder = JSONDecoder()
        var bytes = Data()
        var activeStep: String?
        var failure: String?
        var complete = false
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 16_384), !chunk.isEmpty {
            bytes.append(chunk)
            while let newline = bytes.firstIndex(of: 10) {
                let event = try decoder.decode(ReplayEvent.self, from: bytes[..<newline])
                bytes.removeSubrange(...newline)
                switch event {
                case .step(let step): activeStep = step
                case .traceComplete: activeStep = nil
                case .passed(let summary): print(summary)
                case .failed(let message): failure = message
                case .complete: complete = true
                }
            }
        }
        child.waitUntilExit()

        if let failure { throw ItfProblem(failure) }
        guard complete, activeStep == nil, child.terminationReason == .exit, child.terminationStatus == 0 else {
            let status = child.terminationReason == .uncaughtSignal
                ? "signal \(child.terminationStatus)" : "exit \(child.terminationStatus)"
            let detail = "Replay worker stopped before completing (\(status))."
            throw ItfProblem(activeStep.map { "\($0)\n  \(detail)" } ?? detail)
        }
    }

    static func worker(in root: URL) {
        let encoder = JSONEncoder()
        func send(_ event: ReplayEvent) throws {
            var bytes = try encoder.encode(event)
            bytes.append(10)
            try FileHandle.standardOutput.write(contentsOf: bytes)
        }
        do {
            try run(in: root, report: send)
            try send(.complete)
        } catch {
            do {
                try send(.failed(String(describing: error)))
            } catch {
                fputs("Could not send replay failure to the supervisor: \(error)\n", __stderrp)
            }
            exit(1)
        }
    }

    private static func run(in root: URL, report: (ReplayEvent) throws -> Void) throws {
        let manager = FileManager.default
        let directories = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !directories.isEmpty else { throw ItfProblem("No model trace directories in \(root.path)") }
        let saved = URL(fileURLWithPath: "models/traces", isDirectory: true)
        for directory in directories {
            let name = directory.lastPathComponent
            guard let model = lookup(name), try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw ItfProblem("Unknown model trace directory \(directory.path)")
            }
            let generated = try traces(in: directory)
            guard !generated.isEmpty else { throw ItfProblem("No ITF traces in \(directory.path)") }
            let savedDirectory = saved.appendingPathComponent(name, isDirectory: true)
            let committed: [URL]
            do {
                committed = try traces(in: savedDirectory)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                committed = []
            }
            switch model {
            case .replay(let replay):
                let all = generated + committed
                var transitions = 0
                for file in all {
                    transitions += try replay(file, report)
                    try report(.traceComplete)
                }
                try report(.passed("PASS \(name) replayed \(all.count) traces (\(generated.count) generated, \(committed.count) saved), \(transitions) transitions"))
            case .witnessOnly:
                guard committed.isEmpty else {
                    throw ItfProblem("Witness-only model \(name) has saved traces in \(savedDirectory.path) and needs a Swift driver")
                }
                try report(.passed("SKIP \(name) Swift replay for witness-only model"))
            }
        }
    }

    private static func traces(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".itf.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
