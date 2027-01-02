import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport

@MainActor
enum FrameRecordsModelTests {
    static let model = "frame_records"
    static let cases: [Case] = [
        Case("FrameRecordsModelTests.threadedCapture") { try threadedCapture() },
    ]

    @MainActor private final class Delivery {
        var delivered = false
    }

    private struct Flight {
        var completion = FrameRecords.Completion()
        var surface = 0
        var rows: [ItfValue] = []

        mutating func apply(_ action: FrameRecords.Action) {
            let time: Int64? = switch action {
            case .presented: 21
            case .gpu: 11
            default: nil
            }
            if completion.apply(action, value: time) { rows.append(row) }
        }

        private var row: ItfValue {
            .record(["presentedTime": .bool(completion.presented != nil),
                     "gpuTime": .bool(completion.gpu != nil), "skipped": .bool(completion.skipped)])
        }

        var value: ItfValue {
            .record(["surface": .int(surface), "started": .bool(completion.started),
                     "written": .bool(completion.written), "skipped": .bool(completion.skipped),
                     "hasPresented": .bool(completion.hasPresented), "hasGPU": .bool(completion.hasGPU),
                     "presentedTime": .bool(completion.presented != nil), "rows": .list(rows)])
        }
    }

    private static let projectionKeys = ["surface", "skipped", "hasPresented", "hasGPU", "presentedTime", "rows"]

    // Post order and capture phase constrain the input. Compare the real
    // completion's facts and each write it requests after every action.
    private static func projection(_ state: ItfValue) throws -> ItfValue {
        guard case .record(let fields) = state, case .list(let flights) = fields["state"], flights.count == 3 else {
            throw ItfProblem("Expected three frame slots")
        }
        return .list(try flights.map { flight in
            guard case .record(let fields) = flight, let surface = fields["surface"]?.int,
                  case .list(let rows) = fields["rows"] else { throw ItfProblem("Expected frame fields") }
            var projected: [String: ItfValue] = ["started": .bool(surface != 0), "written": .bool(!rows.isEmpty)]
            for key in projectionKeys {
                guard let value = fields[key] else { throw ItfProblem("Missing frame field \(key)") }
                projected[key] = value
            }
            return .record(projected)
        })
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var flights = Array(repeating: Flight(), count: 3)
        var observed: ItfValue?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                let state = try projection(step.values)
                expected = state.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: observed, stopped: true).description))
                try perform(step, index: index, flights: &flights)
                observed = .list(flights.map(\.value))
                guard observed == state else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private static func perform(_ step: ItfTrace.State, index: Int, flights: inout [Flight]) throws {
        if index == 0 {
            guard step.action == "init", step.picks.isEmpty else { throw ItfProblem("Expected init at step 0") }
            return
        }
        guard let action = FrameRecords.Action(rawValue: step.action) else {
            throw ItfProblem("Expected a frame action")
        }
        let keys: Set<String>
        switch action {
        case .frame, .skippedFrame: keys = ["id", "surface"]
        case .retire: keys = ["surface"]
        case .stop: keys = []
        default: keys = ["id"]
        }
        guard Set(step.picks.keys) == keys else { throw ItfProblem("Unexpected MBT picks for \(step.action)") }
        let surface = step.picks["surface"]?.int ?? 0
        guard !keys.contains("surface") || (1...2).contains(surface) else { throw ItfProblem("Invalid surface") }
        switch action {
        case .retire, .stop:
            for slot in flights.indices where action == .stop || flights[slot].surface == surface {
                flights[slot].apply(action)
            }
        default:
            guard let id = step.picks["id"]?.int, (1...flights.count).contains(id) else {
                throw ItfProblem("Invalid frame slot")
            }
            if surface != 0 { flights[id - 1].surface = surface }
            flights[id - 1].apply(action)
        }
    }

    private static func threadedCapture() throws {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let supplied = ProcessInfo.processInfo.environment["ROC_FRAME_RECORDS_TEST_CAPTURE"]
        let recording = try Observe(options: .init(lossless: true, destination: supplied ?? temporary),
                                    onFailure: { print($0) }, onLimit: {})
        defer {
            recording.stop()
            if supplied == nil { try? FileManager.default.removeItem(atPath: temporary) }
        }

        let tick = ObserveTick(recording, window: recording.nextID())
        tick.paint = true
        let draw = FrameRecords.Draw(tick, timing: .init(label: "fixture", time: 0.125, link: nil))
        let liveSurface = recording.nextID()
        let retiringSurface = recording.nextID()
        let drawn = try require(recording.frames.metal(draw, surface: liveSurface), "No drawn frame token.")
        let offscreen = try require(recording.frames.metal(draw, surface: liveSurface), "No offscreen frame token.")
        let retiring = try require(recording.frames.metal(draw, surface: retiringSurface), "No retiring frame token.")
        let stopping = try require(recording.frames.metal(draw, surface: liveSurface), "No stopping frame token.")
        let skipped = try require(recording.frames.metal(draw, surface: liveSurface, skipped: true), "No skipped frame token.")
        recording.frames.noDrawable(offscreen)
        tick.finish()

        try cross(recording, "capture-gpu", post: {
            for frame in [drawn, offscreen, retiring] { frame.step(.gpuPosted) }
        }, deliver: {
            for frame in [drawn, offscreen, retiring] { frame.gpu(duration: FrameRecords.gpuDuration(start: 1, end: 1.125)) }
        })
        recording.frames.retire(retiringSurface)

        let presentation = Double(recording.origin) / 1_000_000_000 + 0.5
        try cross(recording, "capture-presented", post: {
            for frame in [drawn, retiring] { frame.step(.presentedPosted) }
        }, deliver: {
            for frame in [drawn, retiring] { frame.presented(at: presentation) }
        })
        recording.stop()

        let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
        let crossings = try db.prepare("""
            SELECT instance, action, name FROM transitions JOIN threads ON transitions.thread_id = threads.id
             WHERE model = 'frame_records' AND action <> '' ORDER BY seq
            """)
        for (frame, action, thread) in [
            (drawn, "frame", "ui"), (offscreen, "frame", "ui"), (retiring, "frame", "ui"),
            (stopping, "frame", "ui"), (skipped, "skippedFrame", "ui"), (offscreen, "noDrawable", "ui"),
            (drawn, "gpuPosted", "capture-gpu"), (offscreen, "gpuPosted", "capture-gpu"),
            (retiring, "gpuPosted", "capture-gpu"), (drawn, "gpu", "ui"), (offscreen, "gpu", "ui"),
            (retiring, "gpu", "ui"), (retiring, "retire", "ui"), (drawn, "presentedPosted", "capture-presented"),
            (retiring, "presentedPosted", "capture-presented"), (drawn, "presented", "ui"),
            (retiring, "presented", "ui"), (stopping, "stop", "ui"),
        ] {
            try check(try crossings.step() && crossings.text(0) == frame.instance &&
                      crossings.text(1) == action && crossings.text(2) == thread,
                      "Frame \(frame.id) lost \(action) on \(thread).")
        }
        try check(try !crossings.step(), "Recorded an unexpected frame transition.")

        let rows = try db.prepare("""
            SELECT id, presented_ns IS NOT NULL, gpu_ns, skipped
              FROM surface_frames WHERE renderer = 'metal' ORDER BY id
            """)
        for (frame, presented, gpu, wasSkipped): (ObservedMetalFrame, Int64, Int64?, Int64) in [
            (drawn, 1, 125_000_000, 0), (offscreen, 0, 125_000_000, 0),
            (retiring, 0, 125_000_000, 0), (stopping, 0, nil, 0), (skipped, 0, nil, 1),
        ] {
            try check(try rows.step() && rows.integer(0) == frame.id && rows.integer(1) == presented &&
                      rows.integer(2) == gpu && rows.integer(3) == wasSkipped,
                      "Frame \(frame.id) recorded a different result.")
        }
        try check(try !rows.step(), "Recorded an unexpected frame row.")
    }

    private static func cross(_ recording: Observe, _ threadName: String, post: @escaping @Sendable () -> Void,
                              deliver: @escaping @MainActor @Sendable () -> Void) throws {
        let posted = DispatchSemaphore(value: 0)
        let delivery = Delivery()
        Thread {
            recording.registerThread(threadName)
            post()
            MainActorFIFO.shared.post {
                deliver()
                delivery.delivered = true
            }
            recording.threadExit()
            posted.signal()
        }.start()
        try check(posted.wait(timeout: .now() + 5) == .success, "The \(threadName) producer did not finish.")
        try MainLoop.wait { delivery.delivered }
    }
}
