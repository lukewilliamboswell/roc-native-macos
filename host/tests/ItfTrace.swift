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
        // Quint's Rust evaluator lists each `mbt::` variable twice.
        guard self.variables.count == Set(variables).count else {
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
    case replayed(Int)
    case failed(String)
    case complete
}

@MainActor
enum ReplayModels {
    nonisolated static let workerOption = "--replay-models-worker"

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

    /// What one model replays: the generated traces, then the saved ones.
    @MainActor
    private struct Work {
        let name: String
        let directory: URL
        let model: Model
        let generated: [URL]
        let saved: [URL]

        init(_ directory: URL) throws {
            self.directory = directory
            name = directory.lastPathComponent
            guard let model = lookup(name), try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw ItfProblem("Unknown model trace directory \(directory.path)")
            }
            self.model = model
            generated = try traces(in: directory)
            guard !generated.isEmpty else { throw ItfProblem("No ITF traces in \(directory.path)") }
            let committed = URL(fileURLWithPath: "models/traces", isDirectory: true).appendingPathComponent(name, isDirectory: true)
            do {
                saved = try traces(in: committed)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                saved = []
            }
            if case .witnessOnly = model, !saved.isEmpty {
                throw ItfProblem("Witness-only model \(name) has saved traces in \(committed.path) and needs a Swift driver")
            }
        }
    }

    private static let firstTrace = "ROC_REPLAY_FIRST_TRACE"
    private static let tracesPerWorker = 10

    /// Some of one model's traces, replayed in a child process. The child
    /// checkpoints each step over stdout before touching the host, so its
    /// context survives a trap.
    @MainActor
    private final class Worker {
        private let child = Process()
        private let pipe = Pipe()
        private var bytes = Data()
        private var activeStep: String?
        private var failure: String?
        private var complete = false
        private var transitions = 0

        init(_ directory: URL, first: Int) throws {
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [workerOption, directory.path]
            child.environment = ProcessInfo.processInfo.environment.merging([firstTrace: String(first)]) { $1 }
            child.standardOutput = pipe
            try child.run()
        }

        var descriptor: Int32 { pipe.fileHandleForReading.fileDescriptor }

        func stop() {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        /// Read what has arrived, and return the transitions at the end of a pass.
        func read() throws -> Int? {
            // `FileHandle.read(upToCount:)` waits for the whole count, which
            // would leave the other workers unread.
            var chunk = [UInt8](repeating: 0, count: 65_536)
            var count = Darwin.read(descriptor, &chunk, chunk.count)
            while count < 0, errno == EINTR { count = Darwin.read(descriptor, &chunk, chunk.count) }
            guard count >= 0 else { throw ItfProblem("Could not read from a replay worker (errno \(errno)).") }
            guard count > 0 else { return try finish() }
            bytes.append(contentsOf: chunk[..<count])
            var start = bytes.startIndex
            while let newline = bytes[start...].firstIndex(of: 10) {
                switch try JSONDecoder().decode(ReplayEvent.self, from: bytes[start..<newline]) {
                case .step(let step): activeStep = step
                case .traceComplete: activeStep = nil
                case .replayed(let count): transitions = count
                case .failed(let message): failure = message
                case .complete: complete = true
                }
                start = newline + 1
            }
            bytes = Data(bytes[start...])
            return nil
        }

        private func finish() throws -> Int {
            child.waitUntilExit()
            if let failure { throw ItfProblem(failure) }
            guard complete, activeStep == nil, child.terminationReason == .exit, child.terminationStatus == 0 else {
                let status = child.terminationReason == .uncaughtSignal
                    ? "signal \(child.terminationStatus)" : "exit \(child.terminationStatus)"
                let detail = "Replay worker stopped before completing (\(status))."
                throw ItfProblem(activeStep.map { "\($0)\n  \(detail)" } ?? detail)
            }
            return transitions
        }
    }

    /// Replay a few traces a process, with one process a core, since most of
    /// the time goes on waiting for AppKit. Print the results in the models'
    /// order. The first failure stops the rest.
    static func supervise(_ directory: String) throws {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let models = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.map(Work.init)
        guard !models.isEmpty else { throw ItfProblem("No model trace directories in \(root.path)") }
        var waiting: ArraySlice<(model: Int, first: Int)> = []
        var remaining = [Int](repeating: 0, count: models.count)
        var transitions = remaining
        for (index, work) in models.enumerated() {
            guard case .replay = work.model else { continue }
            for first in stride(from: 0, to: work.generated.count + work.saved.count, by: tracesPerWorker) {
                waiting.append((index, first))
                remaining[index] += 1
            }
        }
        var running: [(model: Int, worker: Worker)] = []
        var printed = 0
        defer { for active in running { active.worker.stop() } }
        while printed < models.count {
            while running.count < ProcessInfo.processInfo.activeProcessorCount, let next = waiting.popFirst() {
                running.append((next.model, try Worker(models[next.model].directory, first: next.first)))
            }
            var polls = running.map { pollfd(fd: $0.worker.descriptor, events: Int16(POLLIN), revents: 0) }
            guard polls.isEmpty || poll(&polls, nfds_t(polls.count), -1) >= 0 || errno == EINTR else {
                throw ItfProblem("Could not wait for the replay workers (errno \(errno)).")
            }
            for index in polls.indices.reversed() where polls[index].revents != 0 {
                let (model, worker) = running[index]
                if let count = try worker.read() {
                    running.remove(at: index)
                    transitions[model] += count
                    remaining[model] -= 1
                }
            }
            while printed < models.count, remaining[printed] == 0 {
                let work = models[printed]
                switch work.model {
                case .replay:
                    print("PASS \(work.name) replayed \(work.generated.count + work.saved.count) traces (\(work.generated.count) generated, \(work.saved.count) saved), \(transitions[printed]) transitions")
                case .witnessOnly:
                    print("SKIP \(work.name) Swift replay for witness-only model")
                }
                printed += 1
            }
        }
    }

    static func worker(in directory: URL) {
        let encoder = JSONEncoder()
        func send(_ event: ReplayEvent) throws {
            var bytes = try encoder.encode(event)
            bytes.append(10)
            try FileHandle.standardOutput.write(contentsOf: bytes)
        }
        do {
            let work = try Work(directory)
            guard case .replay(let replay) = work.model,
                  let first = ProcessInfo.processInfo.environment[firstTrace].flatMap({ Int($0) }) else {
                throw ItfProblem("The replay worker for \(work.name) has no traces to replay.")
            }
            var transitions = 0
            for file in (work.generated + work.saved).dropFirst(first).prefix(tracesPerWorker) {
                transitions += try replay(file, send)
                try send(.traceComplete)
            }
            try send(.replayed(transitions))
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

    private static func traces(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".itf.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
