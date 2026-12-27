import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport

@MainActor
enum FrameRecordsTests {
    static let cases: [Case] = [
        Case("FrameRecordsTests.arrivalOrder") { try arrivalOrder() },
        Case("FrameRecordsTests.forcedCompletion") { try forcedCompletion() },
        Case("FrameRecordsTests.timestamps") { try timestamps() },
        Case("FrameRecordsTests.pendingSurfaces") { try pendingSurfaces() },
        Case("FrameRecordsTests.aFinishedCaptureIsOneFile") { try aFinishedCaptureIsOneFile() },
    ]

    private static func arrivalOrder() throws {
        var completion = FrameRecords.Completion()
        try check(!completion.apply(.frame), "A Metal frame must wait for its callbacks.")
        try check(!completion.apply(.gpuPosted), "Posting must leave the record pending.")
        try check(!completion.apply(.gpu, value: 11), "GPU time alone must leave the record pending.")
        try check(completion.apply(.presented, value: 21), "The second delivery must write the record.")
        try check(completion.gpu == 11 && completion.presented == 21, "The record lost a time.")
        try check(!completion.apply(.gpu, value: 99) && completion.gpu == 11, "A late delivery changed a written frame.")

        completion = .init()
        try check(!completion.apply(.frame), "The next frame must start pending.")
        try check(!completion.apply(.presented), "An invalid presentation must still wait for GPU completion.")
        try check(completion.apply(.gpu), "Two invalid times still complete the frame.")
        try check(completion.hasPresented && completion.hasGPU && completion.presented == nil && completion.gpu == nil,
                  "Invalid times must resolve their callbacks with NULL.")
    }

    private static func forcedCompletion() throws {
        var completion = FrameRecords.Completion()
        try check(!completion.apply(.frame), "The offscreen frame must start pending.")
        try check(!completion.apply(.noDrawable), "An offscreen frame must wait for its GPU time.")
        try check(completion.apply(.gpu, value: 11), "An offscreen frame must complete on GPU delivery.")
        try check(completion.presented == nil && completion.gpu == 11 && !completion.skipped,
                  "The offscreen frame must keep its GPU time and NULL presentation.")

        for terminal in [FrameRecords.Action.retire, .stop] {
            completion = .init()
            _ = completion.apply(.frame)
            _ = completion.apply(.presented, value: 21)
            try check(completion.apply(terminal), "Retire and stop must flush a frame.")
            try check(completion.presented == 21 && completion.gpu == nil, "Flushing must keep arrived times.")
            try check(!completion.apply(.gpu, value: 10) && completion.gpu == nil,
                      "A late GPU delivery changed a flushed frame.")
            try check(!completion.apply(terminal), "Flushing twice wrote a second row.")
        }

        completion = .init()
        try check(completion.apply(.skippedFrame) && completion.skipped, "A skipped frame must be written immediately.")
        try check(!completion.apply(.retire), "Retiring a skipped frame must not write it again.")
    }

    private static func timestamps() throws {
        try check(FrameRecords.relative(10.25, origin: 10_000_000_000) == 250_000_000,
                  "Frame timestamps must share the capture's origin.")
        try check(FrameRecords.relative(9.75, origin: 10_000_000_000) == -250_000_000,
                  "A refresh immediately before the capture origin must retain its time.")
        try check(FrameRecords.gpuDuration(start: 10, end: 10.125) == 125_000_000,
                  "GPU elapsed time must be measured in nanoseconds.")
        for invalid in [0, -1, .infinity, .nan, .greatestFiniteMagnitude] {
            try check(FrameRecords.presentation(invalid, origin: 10_000_000_000) == nil,
                      "An invalid presentation time must be NULL.")
        }
        for (start, end) in [(10.0, 10.0), (10, 9), (0, 10), (10, .infinity), (.nan, 10)] {
            try check(FrameRecords.gpuDuration(start: start, end: end) == nil,
                      "An unavailable GPU duration must be NULL.")
        }
    }

    /// The capture alone, without the log beside it, opens to read.
    private static func aFinishedCaptureIsOneFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try Observe(options: .init(lossless: true, destination: folder.appendingPathComponent("made.db").path),
                                  onFailure: { print($0) }, onLimit: {})
        session.stop()
        let copy = folder.appendingPathComponent("copy.db").path
        try FileManager.default.copyItem(atPath: session.output.path, toPath: copy)
        let db = try SqliteLibrary(path: copy, flags: SqliteLibrary.reader)
        let state = try db.prepare("SELECT value FROM metadata WHERE key = 'final_state'")
        try check(try state.step() && state.text(0) == "complete", "The copy is not a finished capture.")
        let mode = try db.prepare("PRAGMA journal_mode")
        try check(try mode.step() && mode.text(0) == "delete", "The finished capture still needs its log.")
    }

    private static func pendingSurfaces() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let session = try Observe(options: .init(lossless: true, destination: path),
                                  onFailure: { print($0) }, onLimit: {})
        defer {
            session.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        let tick = ObserveTick(session, window: 0)
        tick.paint = true
        let draw = FrameRecords.Draw(tick, timing: .init(label: "fixture", time: 0.125, link: nil))
        try check(draw.refresh == 125_000_000 && draw.target == draw.refresh && draw.drawnFor == draw.refresh,
                  "A manually stepped frame must keep its synthetic clock.")
        let liveTime = Double(session.origin) / 1_000_000_000 + 0.25
        let stepped = FrameRecords.Draw(tick, timing: .init(label: "fixture", time: liveTime, link: nil),
                                        manualUsesUptime: true)
        try check(abs(stepped.refresh - 250_000_000) < 1000 && stepped.target == stepped.refresh,
                  "Stepping after a display tick changed the timestamp epoch.")
        let retiredSurface = session.nextID()
        let liveSurface = session.nextID()
        let retired = try require(session.frames.metal(draw, surface: retiredSurface), "No retired frame token.")
        let live = try require(session.frames.metal(draw, surface: liveSurface), "No live frame token.")
        let skipped = try require(session.frames.metal(draw, surface: retiredSurface, skipped: true), "No skipped frame token.")
        tick.finish()

        session.frames.retire(retiredSurface)
        retired.step(.gpuPosted)
        retired.gpu(duration: FrameRecords.gpuDuration(start: 1, end: 2))
        session.stop()
        try check(session.frames.metal(draw, surface: liveSurface) == nil, "Capture stop accepted a new frame.")

        let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
        let transitions = try db.prepare("""
            SELECT instance, action FROM transitions
             WHERE model = 'frame_records' AND action <> '' ORDER BY seq
            """)
        for (frame, action) in [(retired, "frame"), (live, "frame"), (skipped, "skippedFrame"),
                                (retired, "retire"), (retired, "gpuPosted"), (retired, "gpu"), (live, "stop")] {
            try check(try transitions.step() && transitions.text(0) == frame.instance && transitions.text(1) == action,
                      "The frame trace lost or reordered \(action) for \(frame.instance).")
        }
        try check(try !transitions.step(), "An unexpected frame transition was recorded.")
    }
}
