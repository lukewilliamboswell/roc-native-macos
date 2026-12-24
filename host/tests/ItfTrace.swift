import CoreFoundation
import Foundation
@testable import HostCoreTests
@testable import HostObserveTests
@testable import HostTestSupport

@MainActor
enum ReplayModels {
    nonisolated static let workerOption = "--replay-models-worker"

    private enum Model {
        case replay(@MainActor (URL, (ReplayEvent) throws -> Void) throws -> Int)
        case witnessOnly
    }

    private static let models: [String: Model] = [
        CmdProcessModelTests.model: .replay(CmdProcessModelTests.replay),
        HandleTableModelTests.model: .replay(HandleTableModelTests.replay),
        KeyFocusModelTests.model: .replay(KeyFocusModelTests.replay),
        MediaQueriesModelTests.model: .replay(MediaQueriesModelTests.replay),
        PendingModelTests.model: .replay(PendingModelTests.replay),
        TcpConnectionModelTests.model: .replay(TcpConnectionModelTests.replay),
        TcpPolicyModelTests.model: .replay(TcpPolicyModelTests.replay),
        TurnQueueModelTests.model: .replay(TurnQueueModelTests.replay),
        WorkerPoolModelTests.model: .replay(WorkerPoolModelTests.replay),
        "worker_turns": .witnessOnly,
    ]
    private static let hostModels: [String: Model] = [
        KeyDispatchModelTests.model: .replay(KeyDispatchModelTests.replay),
        FilePanelsModelTests.model: .replay(FilePanelsModelTests.replay),
        LocalMenuModelTests.model: .replay(LocalMenuModelTests.replay),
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
        ListColumnsModelTests.model: .replay(ListColumnsModelTests.replay),
        OutlineRowsModelTests.model: .replay(OutlineRowsModelTests.replay),
        WindowOwnershipModelTests.model: .replay(WindowOwnershipModelTests.replay),
        WindowFrameModelTests.model: .replay(WindowFrameModelTests.replay),
        SplitPanesModelTests.model: .replay(SplitPanesModelTests.replay),
        PopoverModelTests.model: .replay(PopoverModelTests.replay),
        DatePickerModelTests.model: .replay(DatePickerModelTests.replay),
        TextFieldModelTests.model: .replay(TextFieldModelTests.replay),
        TokenFieldModelTests.model: .replay(TokenFieldModelTests.replay),
        SqliteDbModelTests.model: .replay(SqliteDbModelTests.replay),
        StreamDeliveryModelTests.model: .replay(StreamDeliveryModelTests.replay),
        JobProgressModelTests.model: .replay(JobProgressModelTests.replay),
        AnnouncementsModelTests.model: .replay(AnnouncementsModelTests.replay),
        StoredFilesModelTests.model: .replay(StoredFilesModelTests.replay),
        QuitSavesModelTests.model: .replay(QuitSavesModelTests.replay),
        FileDragOutModelTests.model: .replay(FileDragOutModelTests.replay),
    ]

    private static func lookup(_ name: String) -> Model? {
        if let model = hostModels[name] { return model }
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
            let limit = CaseLimit()
            for file in (work.generated + work.saved).dropFirst(first).prefix(tracesPerWorker) {
                limit.start("\(work.name) \(file.lastPathComponent)")
                transitions += try autoreleasepool { try replay(file, send) }
                limit.stop()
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
