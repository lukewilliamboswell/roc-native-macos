import AppKit
import EngineStub
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
import RocABI
@testable import RocHost
import Synchronization

/// Replays the files that a person drags out, with a real source, page handles and
/// writes. The test is whoever took the drags, and AppKit has no part in it.
@MainActor
enum FileDragOutModelTests {
    static let model = "file_drag_out"

    static let cases: [Case] = [
        Case("FileDragOutModelTests.aQuitWaitsForTheFile") {
            try withRun { run in
                try run.ask()
                try check(run.open == ["Out.txt"], "A quit would not wait for the page.")
                try run.answer(1, made: true)
                try check(run.open == ["Out.txt"], "A quit would not wait for the write.")
                try run.written(taken: false)
                try check(run.open.isEmpty && run.content(1) == "dragged", "The file is not there, or a quit would wait for ever.")
            }
        },
        Case("FileDragOutModelTests.aTakenNameKeepsItsFile") {
            try withRun { run in
                try run.ask()
                try run.answer(1, made: true)
                try run.written(taken: true)
                try check(run.content(1) == "taken" && run.receivers[0].heard == false, "The drop replaced a file, or said that it is there.")
            }
        },
    ]

    /// Whoever took a drag. macOS lets any thread answer it.
    fileprivate final class Receiver: Sendable {
        private let answers = Mutex<[Bool]>([])
        let path: String
        init(_ path: String) { self.path = path }

        func hear(_ isSaved: Bool) { answers.withLock { $0.append(isSaved) } }
        var count: Int { answers.withLock { $0.count } }
        /// Whether the file is there, or nil while the receiver waits.
        var heard: Bool? { answers.withLock { $0.first } }
    }

    /// The writes stand still until the trace ends one.
    fileprivate final class Gate: Sendable {
        let queue = DispatchQueue(label: "roc-native-macos.tests.drag-out")
        private let letsOne = Atomic<Bool>(false)

        init() { queue.suspend() }

        func letOne() {
            letsOne.store(true, ordering: .releasing)
            queue.resume()
        }

        /// The write that was let through has ended, and still has the queue.
        func ended() { if letsOne.exchange(false, ordering: .acquiringAndReleasing) { queue.suspend() } }
    }

    @MainActor fileprivate final class Run {
        static let most = 5
        let host: Host
        private let files = InFlight(), gate = Gate(), folder: String
        private var drags: [NSFilePromiseProvider] = []
        private(set) var receivers: [Receiver] = []
        private var made: [Int] = []
        private var requests: UInt64 = 0
        private var hasPage = true
        private let file: UnsafeMutableRawPointer
        /// The handles that the page got, in the order in which it was asked.
        static var boxes: [UnsafeMutableRawPointer?] = []

        init(_ host: Host, in folder: String) throws {
            (self.host, self.folder) = (host, folder)
            let source = folder + "/source"
            try Data("dragged".utf8).write(to: URL(fileURLWithPath: source))
            file = try require(host.pageHandles.mint(try require(FileEntry.open(source).file, "Missing file."), as: .file), "Missing file handle.")
            let service = try require(host.serviceTable[202] as? FileService, "Missing file service.")
            service.inFlight = files
            service.dropping = FileJobs(on: gate.queue, places: 1)
            host.apply([0] + AlertTests.elem("ui-drag-source", 10, in: 0) + AlertTests.attr("drag-out", "Out.txt", at: 10))
            host.node(10).listeners["drag-out"] = (handler: 86, kind: 2, policies: 0)
            // A drag can begin long before somebody takes it.
            let view = try require(host.node(10).view as? DragSourceView, "Missing source.")
            drags = (0..<Self.most).map { _ in view.promise(in: files) }
        }

        func finish() throws {
            while made.contains(where: { receivers[$0 - 1].heard == nil }) { try written(taken: false) }
            // A page that reloads leaves its state behind, and no box of it is let go.
            if hasPage {
                for box in Self.boxes + [file] { if let box { rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment) } }
            }
            Self.boxes = []
            // A queue has to run when it goes.
            gate.queue.resume()
        }

        /// The files that a quit waits for.
        var open: [String] {
            files.active(in: 0..<files.next).map { if case .saved(let name) = $0.item { name } else { "another" } }
        }

        func content(_ id: Int) -> String? { try? String(contentsOfFile: receivers[id - 1].path, encoding: .utf8) }

        private func token(_ id: Int) throws -> UInt64 {
            RocBoxU64.value(of: try require(Self.boxes[id - 1], "The page let go of place \(id)."))
        }

        func ask() throws {
            let drag = drags[receivers.count], delegate = try require(drag.delegate, "The drag lost its delegate.")
            let receiver = Receiver(folder + "/\(receivers.count + 1)"), had = Self.boxes.count
            receivers.append(receiver)
            delegate.filePromiseProvider(drag, writePromiseTo: URL(fileURLWithPath: receiver.path)) { [gate] error in
                receiver.hear(error == nil)
                gate.ended()
            }
            try settle()
            if Self.boxes.count == had { Self.boxes.append(nil) }
        }

        func answer(_ id: Int, made isMade: Bool) throws {
            requests += 1
            var body: [UInt8] = [isMade ? 1 : 0], handles = [try token(id)]
            if isMade {
                Wire.putU64(&body, 0)
                Wire.putU64(&body, 7)
                handles.append(RocBoxU64.value(of: file))
                if receivers[id - 1].heard == nil, !made.contains(id) { made.append(id) }
            }
            host.apply([0] + ServiceTableTests.effect(requests, kind: 202, handles: handles, body: body), layout: false)
            try settle()
        }

        func written(taken: Bool) throws {
            let id = try require(made.first { receivers[$0 - 1].heard == nil }, "Nothing is being written."), receiver = receivers[id - 1]
            if taken { try Data("taken".utf8).write(to: URL(fileURLWithPath: receiver.path)) }
            gate.letOne()
            try MainLoop.wait { receiver.heard != nil }
            try settle()
        }

        /// Let everything that was posted so far run, with what it posts.
        private func settle() throws {
            for _ in 0..<4 {
                var ran = false
                MainActorFIFO.shared.post { MainActorHop.post { ran = true } }
                try MainLoop.wait { ran && (!hasPage || host.pending.posted == 0) }
            }
        }

        func perform(_ step: ItfTrace.State) throws {
            func id() throws -> Int { try require(step.picks["id"]?.int, "Missing id in \(step.action).") }
            func flag(_ name: String) throws -> Bool {
                guard case .bool(let value) = step.picks[name] else { throw ItfProblem("Missing \(name) in \(step.action).") }
                return value
            }
            switch step.action {
            case "init": break
            case "ask": try ask()
            case "answer": try answer(try id(), made: try flag("made"))
            case "forget":
                let id = try id(), box = try require(Self.boxes[id - 1], "The page let go of place \(id).")
                Self.boxes[id - 1] = nil
                rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                host.releaseHandles()
                try Closes.wait()
                try settle()
            case "written": try written(taken: try flag("taken"))
            case "removeSource": host.apply([0] + AlertTests.remove(10))
            case "leave":
                host.retire()
                hasPage = false
                try Closes.wait()
                try settle()
            default: throw ItfProblem("Unknown action \(step.action)")
            }
            try check(receivers.allSatisfy { $0.count <= 1 }, "Somebody heard twice about one file.")
            let waiting = receivers.count { $0.heard == nil }
            try check(open.count == waiting, "A quit would wait for \(open.count) files, and \(waiting) are not there.")
        }

        var state: ItfValue {
            func ids(_ isIn: (Int) -> Bool) -> [ItfValue] { receivers.indices.filter { isIn($0 + 1) }.map { .int($0 + 1) } }
            let late = Wire.serviceAnswer(tag: 30, [], handleCount: 0, last: true)
            return .record([
                "asked": .int(receivers.count),
                "kept": .set(Set(ids { id in
                    Self.boxes.indices.contains(id - 1) && Self.boxes[id - 1].map { host.pageHandles.batchResource(RocBoxU64.value(of: $0)) != nil } == true
                })),
                "held": .set(Set(ids { receivers[$0 - 1].heard == nil && !made.contains($0) })),
                "writing": .list(made.filter { receivers[$0 - 1].heard == nil }.map(ItfValue.int)),
                "saved": .set(Set(ids { receivers[$0 - 1].heard == true })),
                "failed": .set(Set(ids { receivers[$0 - 1].heard == false })),
                "late": .int(ServiceTableTests.received.count { $0.bytes == late }),
                "source": .bool(hasSource), "page": .bool(hasPage),
            ])
        }

        /// The page keeps its source until it takes it out. A page that has gone says no more.
        private lazy var lastSource = true
        private var hasSource: Bool {
            if hasPage { lastSource = host.nodes[10] != nil }
            return lastSource
        }
    }

    private static func withRun(_ body: (Run) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        Run.boxes = []
        try ServiceTableTests.recording(.files, configure: {
            $0.handlesCall = { _, _, record, handles in
                MainActor.assumeIsolated {
                    let boxes = handles.elements!.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
                    Run.boxes += (0..<handles.length).map { boxes[$0] }
                    rocDealloc(handles.elements! - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
                }
                record.releaseBytes()
            }
        }) { host in
            let run = try Run(host, in: folder)
            let result = Result { try body(run) }
            try run.finish()
            try result.get()
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        try withRun { run in
            for index in trace.states.indices {
                var expected = String(describing: trace.states[index])
                do {
                    let step = try trace.state(at: index)
                    guard case .record(let variables) = step.values, let state = variables["state"] else { throw ItfProblem("Expected a state") }
                    expected = state.description
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                                   expected: expected, observed: run.state, stopped: true).description))
                    try run.perform(step)
                    guard run.state == state else { throw ItfProblem("State differs after \(step.action) \(step.picks)") }
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index,
                                        problem: String(describing: error), expected: expected, observed: run.state)
                }
            }
        }
        return trace.states.count - 1
    }
}
