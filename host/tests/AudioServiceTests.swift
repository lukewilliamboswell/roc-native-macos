import Foundation
import AVFAudio
@testable import HostAudio
@testable import HostCore
@testable import HostDrawing
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum AudioServiceTests {
    private typealias Services = ServiceTableTests
    private static let period: [UInt8] = [100, 0, 0, 0]

    private static func missingAsset(track: UInt8) -> [UInt8] {
        // "." is invalid regardless of the current assets directory.
        Services.command(340, body: [1, track, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 46])
    }

    private static func flush() throws {
        var done = false
        MainActorFIFO.shared.post { done = true }
        try MainLoop.wait { done }
    }

    private static func observeClicks() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        Observe.start(.init(lossless: true, destination: path))
        let session = try require(Observe.current, "Missing capture.")
        defer {
            session.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        var samples = [Float](repeating: 0, count: 7_000)
        samples[2_400] = 1
        samples[2_401] = 1
        samples[4_800] = 1
        samples[4_900] = 1
        let firstHost = AVAudioTime.hostTime(forSeconds: 60)
        let secondHost = AVAudioTime.hostTime(forSeconds: 61)
        let enabledAtLaunch = Settings.current.avTiming
        try Services.recording { host in
            let audio = try require(host.serviceTable[343] as? AudioService, "Missing audio service.")
            let analysis = audio.analysis
            @MainActor func render(_ anchor: AudioAnchor, host: UInt64) throws {
                analysis.setAnchor(anchor)
                analysis.start()
                analysis.renderForTest(samples, at: anchor.startNode, offline: true, host: host)
                try MainLoop.wait { analysis.drained }
            }
            let anchor = AudioAnchor(playing: true, sampleRate: 48_000)
            try render(anchor, host: firstHost)
            AVTiming.shared.drainAudioClicks(to: session)
            analysis.stop()

            audio.manual = true
            AVTiming.shared.mark()
            try render(anchor, host: firstHost)
            try check(analysis.clickOnsets() == [2_400], "The manual timing report lost its onset.")
            AVTiming.shared.drainAudioClicks(to: session)
            analysis.stop()
            audio.manual = false

            AVTiming.shared.mark()
            // Emulate the measured latency without opening an audio device.
            analysis.captureClicks(latency: 0.125)
            try render(AudioAnchor(generation: 1, playing: true, startNode: 10_000, startSource: 100, sampleRate: 48_000), host: firstHost)
            try check(analysis.clickOnsets() == [2_500], "The existing onset report lost its source frame.")
            AVTiming.shared.mark()
            AVTiming.shared.drainAudioClicks(to: session)
            AVTiming.shared.drainAudioClicks(to: session)

            analysis.captureClicks(latency: 0.25)
            try render(AudioAnchor(generation: 2, playing: true, startNode: 0, startSource: 100, sampleRate: 48_000), host: secondHost)
            // Host teardown drains the second playback, even though the
            // source frame of its onset is the same as the first's.
        }
        session.stop()
        let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
        let rows = try db.prepare("SELECT heard_ns, latency_ns FROM audio_clicks ORDER BY id")
        var expected: [(Int64, Int64)] = enabledAtLaunch ? [(60_050_000_000, 0)] : []
        expected += [(60_175_000_000, 125_000_000), (61_300_000_000, 250_000_000)]
        for (time, latency) in expected {
            try check(try rows.step() && rows.integer(0) == time - Int64(session.origin) && rows.integer(1) == latency,
                      "The capture lost a click or changed its render offset or output latency.")
        }
        try check(try !rows.step(), "An inactive timing window, manual render, repeated drain, or sustained click wrote an extra row.")
    }

    private static func offlineCapture() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        Observe.start(.init(lossless: true, destination: path))
        let session = try require(Observe.current, "Missing recording.")
        defer {
            session.stop()
            try? FileManager.default.removeItem(atPath: path)
        }
        try Services.recording { host in
            let audio = try require(host.serviceTable[343] as? AudioService, "Missing audio service.")
            AVTiming.shared.mark()
            audio.manual = true
            AVTiming.shared.mark()
            let format = try require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2),
                                     "Missing test format.")
            try audio.prepareOfflineForTest(format)
            audio.updateAnalysis()
            // Close retains the engine for a later track. A timing mark
            // after close must not report a stopped graph as measured.
            host.apply([0] + Services.command(340, body: [13]), layout: false)
            audio.manual = false
            AVTiming.shared.mark()
        }
        session.stop()
        let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
        let status = try db.prepare("SELECT status FROM measurement_status WHERE family='audio_clicks'")
        try check(try status.step() && status.text(0) == "not_recorded", "Timing was requested but no real output ran.")
    }

    static let cases: [Case] = [
        Case("AudioServiceTests.liveStatusTaskDeliversAndStopsWhileSleeping") {
            try Services.recording { host in
                let audio = try require(host.serviceTable[342] as? AudioService, "Missing audio service.")
                audio.playForSubscriptionTest()
                let subscribe = Services.effect(1, kind: 342, body: period)
                host.apply([0] + subscribe, layout: false)
                let old = try require(host.requests[1]?.task, "Playback did not start a periodic status task.")
                // The first answer is immediate. A second answer requires
                // the live task to wake, publish and sleep again.
                try MainLoop.wait { Services.received.count >= 2 }
                let beforeCancel = Services.received.count
                host.apply([0] + Services.cancel(1), layout: false)
                try check(old.isCancelled && host.request(1) == nil, "CANCEL did not stop the sleeping status task.")
                var elapsed = false
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { elapsed = true }
                try MainLoop.wait { elapsed }
                try check(Services.received.count == beforeCancel, "A cancelled status task sent a late answer.")

                host.apply([0] + subscribe, layout: false)
                let replacement = try require(host.requests[1]?.task, "The reused ID had no periodic task.")
                try MainLoop.wait { Services.received.count >= beforeCancel + 2 }
                let beforeRetire = Services.received.count
                host.retire()
                try check(replacement.isCancelled && host.request(1) == nil, "Retirement did not stop the sleeping status task.")
                elapsed = false
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { elapsed = true }
                try MainLoop.wait { elapsed }
                try check(Services.received.count == beforeRetire, "A retired status task sent a late answer.")
            }
        },
        Case("AudioServiceTests.offlineCapture") {
            let arguments = ["--case", "AudioServiceTests.offlineCapture"]
            if CommandLine.arguments.dropFirst().elementsEqual(arguments) {
                try offlineCapture()
            } else {
                let child = try ChildRun.run(arguments)
                try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
            }
        },
        Case("AudioServiceTests.observeClicks") {
            let arguments = ["--case", "AudioServiceTests.observeClicks"]
            if CommandLine.arguments.dropFirst().elementsEqual(arguments) {
                try observeClicks()
            } else {
                let child = try ChildRun.run(arguments)
                try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
            }
        },
        Case("AudioServiceTests.statusWireAndCoalescing") {
            try Services.recording { host in
                var batch = [UInt8(0)] + Services.effect(5, kind: 342, body: period)
                batch += Services.command(340, body: [7, 0, 0, 0, 0])
                batch += Services.command(340, body: [7, 0, 0, 0, 63]) // 0.5
                batch += Services.command(340, body: [8, 2, 0, 0, 64, 193]) // -12 dB
                batch += Services.command(340, body: [10, 1])
                host.apply(batch, layout: false)
                try check(Services.received.isEmpty, "A status change re-entered the engine.")
                try flush()
                var status = [UInt8](repeating: 0, count: 98)
                status[36] = 63
                status[45] = 1
                status[60] = 64
                status[61] = 193
                let header: [UInt8] = [32, 0, 86, 1, 0, 0, 0, 0, 98, 0, 0, 0]
                try check(Services.received == [Services.Frame(id: 5, bytes: header + status)],
                          "Expected only the latest status, with a non-final tag and little-endian EQ values.")
                try check(host.request(5) != nil, "A status frame ended its subscription.")
            }
        },
        Case("AudioServiceTests.reentrantEventsShareTheBacklogBound") {
            var firstAnswer: [UInt8] = [0]
            firstAnswer += missingAsset(track: 65)
            firstAnswer += missingAsset(track: 66)
            try Services.recording(firstEventBatch: firstAnswer) { host in
                var batch: [UInt8] = [0]
                batch += Services.effect(5, kind: 341)
                for track in UInt8(1)...64 { batch += missingAsset(track: track) }
                host.apply(batch, layout: false)

                var firstDrainCount: Int?
                MainActorFIFO.shared.post { firstDrainCount = Services.received.count }
                try MainLoop.wait { firstDrainCount != nil }
                try check(firstDrainCount == 64, "The drain did not yield before delivering newly queued events.")
                try flush()

                let frames = Services.received
                let tracks = frames.compactMap { $0.bytes.dropFirst(13).first }
                try check(frames.count == 65 && tracks == Array(UInt8(1)...65),
                          "The 63 initial events still waiting should leave room for only one new event.")
            }
        },
        Case("AudioServiceTests.cancelAndReuse") {
            try Services.recording { host in
                var batch = [UInt8(0)] + Services.effect(8, kind: 342, body: period)
                batch += Services.cancel(8)
                batch += Services.effect(8, kind: 341)
                batch += missingAsset(track: 9)
                batch += missingAsset(track: 4)
                host.apply(batch, layout: false)
                try flush()
                let frames = Services.received
                try check(frames.count == 2, "A cancelled status leaked or an event was lost.")
                for (frame, track) in zip(frames, [UInt8(9), UInt8(4)]) {
                    try check(frame.id == 8 && frame.bytes.count > 26 &&
                              frame.bytes.prefix(8).elementsEqual([32, 0, 85, 1, 0, 0, 0, 0]) &&
                              frame.bytes[12..<22].elementsEqual([1, track, 0, 0, 0, 0, 0, 0, 0, 0]),
                              "The unsupported asset events arrived out of order or with the wrong tag.")
                }
                host.apply([0] + missingAsset(track: 2) + Services.cancel(8), layout: false)
                try flush()
                try check(Services.received == frames && host.request(8) == nil, "Cancellation delivered a queued event.")
            }
        },
        // The file is read before the turn that loads it returns to the
        // queue, as a small file on a fast disk is.
        Case("AudioServiceTests.aLoadIsAnsweredAfterItsStatus") {
            try Services.recording { host in
                let files = try require(host.fileService, "Missing file service.")
                host.apply([0] + Services.effect(1, kind: 341) + Services.effect(2, kind: 342, body: period), layout: false)
                try flush()
                let before = Services.received.count
                let entry = try require(FileEntry.open("tests/apps/audio/tests/fixtures/invalid.wav").file, "Missing audio fixture.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file token.")
                defer { host.pageHandles.releaseUnsent(box) }
                var body: [UInt8] = [0]
                for value in [7, 0, entry.size] { Wire.putU64(&body, value) }
                let load = Services.command(340, handles: [RocBoxU64.value(of: box)], body: body)
                var read = false
                host.post {
                    host.apply([0] + load, layout: false)
                    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
                    while files.reads.load.running != 0, ContinuousClock.now < deadline { usleep(1_000) }
                    read = files.reads.load.running == 0
                }
                try MainLoop.wait { host.pending.posted == 0 && host.pending.requests == 0 && read }
                try flush()
                let answers = Services.received.dropFirst(before)
                // A status holds its state after the header, track and generation.
                let states = answers.filter { $0.id == 2 }.map { $0.bytes[12 + 16] }
                try check(answers.map(\.id) == [2, 1, 2] && states == [1, 0],
                          "The page did not hear of the load before its result: \(answers.map(\.id)), states \(states).")
            }
        },
        Case("AudioServiceTests.teardownDropsQueuedData") {
            try Services.recording { host in
                host.apply([0] + Services.effect(1, kind: 342, body: period), layout: false)
                host.stop()
                try flush()
                try check(Services.received.isEmpty, "A status arrived after teardown.")
            }
        },
        Case("AudioServiceTests.analysisWire") {
            try Services.recording { host in
                let audio = try require(host.serviceTable[343] as? AudioService, "Missing analysis subscription.")
                let snap = AudioSnapshot(generation: 0, seq: 1, centreFrame: 48, sampleRate: 48000,
                                         rmsDb: -2, peakDb: -1, bandsDb: Array(repeating: 1, count: 24),
                                         envelopeMin: Array(repeating: -0.5, count: 32),
                                         envelopeMax: Array(repeating: 0.5, count: 32), waveform: [])
                var expected = [UInt8](repeating: 0, count: 14)
                expected += [240, 63, 0, 0, 0, 192, 0, 0, 128, 191] // 1 ms, -2 dB, -1 dB
                for _ in 0..<24 { expected += [0, 0, 128, 63] }
                for _ in 0..<32 { expected += [0, 0, 0, 191] }
                for _ in 0..<32 { expected += [0, 0, 0, 63] }
                try check(audio.snapshotBytes(snap) == expected, "The analysis frame changed its wire format.")
            }
        },
        Case("AudioServiceTests.missingFile", fatalMessage: "audio: command 0 has the wrong number of file handles") {
            Services.makeHost().apply([0] + Services.command(340, body: [0]), layout: false)
        },
        Case("AudioServiceTests.invalidBypass", fatalMessage: "audio: Bypass needs a Bool") {
            Services.makeHost().apply([0] + Services.command(340, body: [10, 2]), layout: false)
        },
        Case("AudioServiceTests.trailingSubscriptionBytes", fatalMessage: "audio: subscription 341 has extra operands") {
            Services.makeHost().apply([0] + Services.effect(4, kind: 341, body: [0]), layout: false)
        },
        Case("AudioServiceTests.unknownOpcode", fatalMessage: "audio: unknown command 14") {
            Services.makeHost().apply([0] + Services.command(340, body: [14]), layout: false)
        },
    ]
}
