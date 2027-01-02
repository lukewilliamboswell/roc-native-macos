import Foundation
import AVFAudio
import AudioToolbox
import CoreAudio
@testable import HostAudio
@testable import HostCore
@testable import HostDrawing
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost
import Synchronization

@MainActor
enum AudioServiceTests {
    private typealias Services = ServiceTableTests
    private static let period: [UInt8] = [100, 0, 0, 0]

    /// As a Mac without an output device fails a start.
    private struct NoOutput: LocalizedError { var errorDescription: String? { "no output" } }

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
                analysis.render(samples, at: anchor.startNode, offline: true, host: host)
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
            audio.use(try PlaybackGraph.live(format, true, audio.analysis.makeTap(offline: true)))
            audio.updateAnalysis()
            // A timing mark after close must not report a stopped graph as measured.
            host.apply([0] + Services.command(340, body: [13]), layout: false)
            audio.manual = false
            AVTiming.shared.mark()
        }
        session.stop()
        let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
        let status = try db.prepare("SELECT status FROM measurement_status WHERE family='audio_clicks'")
        try check(try status.step() && status.text(0) == "not_recorded", "Timing was requested but no real output ran.")
    }

    /// Load a file of one second and send `commands`, all in one batch, so
    /// that each comes while the source loads.
    private static func load(_ name: String = "clicks.wav", then commands: [[UInt8]], through make: @escaping PlaybackGraph.Make = PlaybackGraph.live,
                             _ body: @MainActor (Host, AudioService) throws -> Void) throws {
        try Services.recording { host in
            let audio = try require(host.serviceTable[343] as? AudioService, "Missing audio service.")
            audio.manual = true
            audio.makeGraph = make
            try open(name, then: commands, in: host)
            try body(host, audio)
        }
    }

    private static func open(_ name: String, then commands: [[UInt8]] = [], in host: Host) throws {
        try open(require(FileEntry.open("tests/apps/audio/tests/fixtures/" + name).file, "Missing audio fixture."), then: commands, in: host)
    }

    private static func open(_ entry: FileEntry, then commands: [[UInt8]] = [], in host: Host) throws {
        let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file token.")
        var load: [UInt8] = [0]
        for value in [7, 0, entry.size] { Wire.putU64(&load, value) }
        var batch = [UInt8(0)] + Services.command(340, handles: [RocBoxU64.value(of: box)], body: load)
        for command in commands { batch += Services.command(340, body: command) }
        host.apply(batch, layout: false)
        host.pageHandles.releaseUnsent(box)
    }

    private static func send(_ commands: [[UInt8]], to host: Host) {
        host.apply([0] + commands.flatMap { Services.command(340, body: $0) }, layout: false)
    }

    private static func seek(_ ms: UInt64) -> [UInt8] {
        var bytes: [UInt8] = [6]
        Wire.putU64(&bytes, ms)
        return bytes
    }

    private static func expect(_ audio: AudioService, _ state: AudioState, at position: UInt64, line: UInt = #line) throws {
        let at = audio.ms(audio.frame())
        try check(audio.state == state && at == position, "Expected \(state) at \(position) ms, not \(audio.state) at \(at) ms.", line: line)
    }

    /// Run `body` while the graph of a loaded file starts. It can't finish
    /// until `body` resumes the queue.
    private static func whileStarting(_ body: @MainActor (Host, AudioService) throws -> Void) throws {
        GraphStart.queue.suspend()
        var held = true
        defer { if held { GraphStart.queue.resume() } }
        try load(then: []) { host, audio in
            try MainLoop.wait { audio.starting != nil }
            held = false
            try body(host, audio)
        }
    }

    static let cases: [Case] = [
        Case("AudioServiceTests.commandsWaitInOrderForTheSource") {
            let play: [UInt8] = [2], resume: [UInt8] = [3], pause: [UInt8] = [4], stop: [UInt8] = [5]
            let seek: [UInt8] = [6, 200, 0, 0, 0, 0, 0, 0, 0]
            let expected: [([[UInt8]], AudioState, UInt64)] = [
                ([], .stopped, 0),
                ([seek], .stopped, 200),
                ([play, seek, pause], .paused, 200),
                ([play, pause, resume], .playing, 0),
                ([pause, resume], .stopped, 0),
                ([play, seek, stop], .stopped, 0),
                ([stop, play], .playing, 0),
            ]
            for (commands, state, position) in expected {
                try load(then: commands + [[7, 0, 0, 0, 63]]) { host, audio in // Volume 0.5
                    try check(audio.state == .loading, "A command ended the load.")
                    try MainLoop.wait { host.pending.requests == 0 }
                    try check(audio.state == state && audio.ms(audio.frame()) == position && audio.volume == 0.5,
                              "\(commands) left \(audio.state) at \(audio.ms(audio.frame())) ms, volume \(audio.volume).")
                }
            }
        },
        Case("AudioServiceTests.aStartThatNobodyWantsStops") {
            try whileStarting { host, audio in
                let start = try require(audio.starting, "Nothing starts.")
                // Play, Close
                host.apply([0] + Services.command(340, body: [2]) + Services.command(340, body: [13]), layout: false)
                let closed = audio.state == .idle && audio.starting == nil && host.pending.requests == 0
                GraphStart.queue.resume()
                try check(closed, "Close waited for the engine.")
                GraphStart.queue.sync {}
                try flush()
                try check(start.take() == nil && audio.state == .idle, "A closed source came back.")
            }
            // The page goes away while the engine starts, and just after.
            for started in [false, true] {
                try whileStarting { host, audio in
                    let start = try require(audio.starting, "Nothing starts.")
                    if started {
                        GraphStart.queue.resume()
                        GraphStart.queue.sync {}
                    }
                    host.stop()
                    if !started { GraphStart.queue.resume() }
                    GraphStart.queue.sync {}
                    try flush()
                    try check(audio.starting == nil && start.take() == nil && audio.state == .idle, "An engine reached a page that has gone.")
                }
            }
        },
        Case("AudioServiceTests.theLengthIsKnownBeforeTheEngineRuns") {
            try whileStarting { host, audio in
                let known = audio.state == .loading && audio.ms(audio.durationFrames) == 1000
                GraphStart.queue.resume()
                try check(known, "The page waited for the engine to hear how long the file is.")
            }
        },
        // An engine of another format still runs when the start fails.
        Case("AudioServiceTests.aFailedStartKeepsThePlaceAndPlayTriesAgain") {
            try load(then: []) { host, audio in
                try MainLoop.wait { host.pending.requests == 0 }
                audio.makeGraph = { _, _, _ in throw NoOutput() }
                try open("tones-48000.wav", then: [[2], seek(200), [4]], in: host)
                try MainLoop.wait { host.pending.requests == 0 }
                try expect(audio, .stopped, at: 200)
                audio.makeGraph = PlaybackGraph.live
                send([[2]], to: host)
                try check(audio.state == .loading, "Play used an engine of another format.")
                try expect(audio, .loading, at: 200)
                try MainLoop.wait { host.pending.requests == 0 }
                audio.render(ms: 100)
                try expect(audio, .playing, at: 300)
            }
        },
        Case("AudioServiceTests.anOutputThatGoesAwayPausesPlayback") {
            enum Finds { case notice, status, completion, play }
            for first in [Finds.notice, .status, .completion, .play] {
                try load(then: [[2]]) { host, audio in
                    try MainLoop.wait { host.pending.requests == 0 }
                    audio.render(ms: 200)
                    try expect(audio, .playing, at: 200)
                    audio.loseOutput(notice: first == .notice)
                    switch first {
                    case .notice: try MainLoop.wait { audio.state != .playing }
                    case .status: audio.publishStatus()
                    // The player lets go of its schedule, which is no end.
                    case .completion: audio.completed(audio.generation)
                    case .play: break
                    }
                    if first != .play { try expect(audio, .paused, at: 200) }
                    send([[2]], to: host)
                    try expect(audio, .loading, at: 200)
                    try MainLoop.wait { host.pending.requests == 0 }
                    try flush()
                    audio.render(ms: 100)
                    try expect(audio, .playing, at: 300)
                }
            }
        },
        // Core Audio replaces the EQ's parameter tree on a thread of its own just
        // after a start. The settings that arrive meanwhile are all kept.
        Case("AudioServiceTests.theEQTakesSettingsWhileCoreAudioRebuildsItsTree") {
            let engine = AVAudioEngine(), player = AVAudioPlayerNode(), eq = Equalizer()
            let format = try require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2), "Missing stereo format.")
            let replaced = Atomic<Bool>(false)
            let watch = eq.unit.auAudioUnit.observe(\.parameterTree) { @Sendable _, _ in replaced.store(true, ordering: .relaxed) }
            defer { watch.invalidate() }
            engine.attach(player)
            engine.attach(eq.unit)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            engine.connect(player, to: eq.unit, format: format)
            engine.connect(eq.unit, to: engine.mainMixerNode, format: format)
            try engine.start()
            defer { engine.stop() }
            // A system that keeps the tree gives no notice.
            let end = DispatchTime.now() + 0.1
            repeat {
                for band in AudioService.centres.indices { eq.set(kAUNBandEQParam_Gain, band: band, Float(band) - 4) }
            } while !replaced.load(ordering: .relaxed) && DispatchTime.now() < end
            for (band, centre) in AudioService.centres.enumerated() {
                for (parameter, expected) in [(kAUNBandEQParam_FilterType, Float(kAUNBandEQFilterType_Parametric)), (kAUNBandEQParam_Frequency, centre),
                                              (kAUNBandEQParam_Bandwidth, 1), (kAUNBandEQParam_Gain, Float(band) - 4), (kAUNBandEQParam_BypassBand, 0)] {
                    var value: Float = .nan
                    let status = AudioUnitGetParameter(eq.unit.audioUnit, parameter + UInt32(band), kAudioUnitScope_Global, 0, &value)
                    try check(status == 0 && value == expected, "Band \(band) has \(value) for parameter \(parameter), not \(expected).")
                }
            }
        },
        // The engine dies after the file opens and before the source is
        // ready, so the Play that waited begins another start.
        Case("AudioServiceTests.aSecondStartIsStillWork") {
            try load(then: []) { host, audio in
                try MainLoop.wait { host.pending.requests == 0 }
                send([[2]], to: host)
                audio.loseOutput(notice: true)
                send([seek(200)], to: host)
                try check(audio.state == .loading && host.pending.requests == 1 && audio.loads.posted == 1, "A start is not counted once.")
                try MainLoop.wait { audio.state != .loading }
                try check(host.pending.requests == 0 && audio.loads.posted == 0, "A start that has ended still counts.")
                try expect(audio, .playing, at: 200)
            }
        },
        // The queue is held, as by an output that is slow to stop.
        Case("AudioServiceTests.aSlowStopHoldsUpNothing") {
            for second in [nil, "tones-48000.wav"] {
                try load(then: [[2]]) { host, audio in
                    try MainLoop.wait { host.pending.requests == 0 }
                    audio.render(ms: 100)
                    let old = try require(audio.running, "Nothing plays.")
                    GraphStart.queue.suspend()
                    var held = true
                    defer { if held { GraphStart.queue.resume() } }
                    send([[13]], to: host) // Close
                    try check(audio.state == .idle && old.engine.isRunning, "Close waited for the output.")
                    try open("clicks.wav", then: [[2], seek(500)], in: host)
                    try MainLoop.wait { audio.starting != nil }
                    if let second {
                        try open(second, then: [[2], seek(200)], in: host)
                        try MainLoop.wait { audio.starting != nil && audio.sampleRate == 48_000 }
                    }
                    try check(audio.state == .loading, "The source did not wait for the output.")
                    held = false
                    GraphStart.queue.resume()
                    try MainLoop.wait { host.pending.requests == 0 }
                    try check(!old.engine.isRunning, "The new engine started before the old one had stopped.")
                    try expect(audio, .playing, at: second == nil ? 500 : 200)
                    audio.render(ms: 100)
                    try expect(audio, .playing, at: second == nil ? 600 : 300)
                }
            }
        },
        Case("AudioServiceTests.anotherOutputIsReadAwayFromTheMainThread") {
            for closes in [false, true] {
                let device = Mutex<AudioObjectID?>(nil)
                try load(then: [[2]], through: { format, manual, tap in
                    try PlaybackGraph(format: format, manual: manual, tap: tap) { _ in device.withLock { $0 } }
                }) { host, audio in
                    try MainLoop.wait { host.pending.requests == 0 }
                    GraphStart.queue.suspend()
                    // No device has this number, so its name is empty.
                    device.withLock { $0 = .max }
                    // Each status asks, and only the first goes to the queue.
                    _ = audio.statusBytes()
                    _ = audio.statusBytes()
                    let before = audio.running?.device?.id
                    if closes { send([[13]], to: host) }
                    GraphStart.queue.resume()
                    GraphStart.queue.sync {}
                    try flush()
                    try check(before == nil && audio.state == (closes ? .idle : .playing), "The main thread asked for the device.")
                    try check(audio.running?.device?.id == (closes ? nil : .max), "The new output was not taken, or reached a closed source.")
                }
            }
        },
        Case("AudioServiceTests.thePageGoesWithoutWaitingForTheOutput") {
            try load(then: [[2]]) { host, audio in
                try MainLoop.wait { host.pending.requests == 0 }
                let old = try require(audio.running, "Nothing plays.")
                GraphStart.queue.suspend()
                host.stop()
                let waited = !old.engine.isRunning
                GraphStart.queue.resume()
                try check(!waited, "The page waited for the output.")
                GraphStart.queue.sync {}
                try check(!old.engine.isRunning, "The engine goes on after its page.")
            }
        },
        // The end of the app closes the store of the process, and no later case could store a file.
        Case("AudioServiceTests.theAppEndsOnceTheOutputHasStopped", process: .own) {
            for playing in [true, false] { // or while the next engine starts
                try load(then: [[2]]) { host, audio in
                    try MainLoop.wait { host.pending.requests == 0 }
                    let old = audio.running
                    GraphStart.queue.suspend()
                    var held = true, ended = false
                    defer { if held { GraphStart.queue.resume() } }
                    if !playing {
                        send([[13]], to: host) // Close
                        try open("clicks.wav", then: [[2]], in: host)
                        try MainLoop.wait { audio.starting != nil }
                    }
                    try check(host.finishWork { ended = true }, "The app did not wait for the output.")
                    try flush()
                    try check(!ended && audio.running == nil && audio.starting == nil, "The app ended before the output had stopped, or starts it again.")
                    held = false
                    GraphStart.queue.resume()
                    try MainLoop.wait { ended }
                    try check(old?.engine.isRunning != true, "The app ended while the engine ran.")
                }
            }
        },
        Case("AudioServiceTests.liveStatusTaskDeliversAndStopsWhileSleeping") {
            try Services.recording { host in
                let audio = try require(host.serviceTable[342] as? AudioService, "Missing audio service.")
                // Playing without an output device. The subscription keeps
                // its own schedule and answers.
                audio.playbackBegan()
                host.apply([0] + Services.effect(1, kind: 342, body: period), layout: false)
                let old = try require(host.requests[1]?.task, "Playback did not start a periodic status task.")
                // The first answer is immediate. A second answer requires
                // the live task to wake, publish and sleep again.
                try MainLoop.wait { Services.received.count >= 2 }
                let beforeCancel = Services.received.count
                host.apply([0] + Services.cancel(1), layout: false)
                try check(old.isCancelled && host.request(1) == nil, "CANCEL did not stop the sleeping status task.")
                var elapsed = false
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { elapsed = true }
                try MainLoop.wait { elapsed }
                try check(Services.received.count == beforeCancel, "A cancelled status task sent a late answer.")

                host.apply([0] + Services.effect(2, kind: 342, body: period), layout: false)
                let replacement = try require(host.requests[2]?.task, "The next subscription had no periodic task.")
                try MainLoop.wait { Services.received.count >= beforeCancel + 2 }
                let beforeRetire = Services.received.count
                host.retire()
                try check(replacement.isCancelled && host.request(2) == nil, "Retirement did not stop the sleeping status task.")
                elapsed = false
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { elapsed = true }
                try MainLoop.wait { elapsed }
                try check(Services.received.count == beforeRetire, "A retired status task sent a late answer.")
            }
        },
        Case("AudioServiceTests.offlineCapture", process: .own) { try offlineCapture() },
        Case("AudioServiceTests.observeClicks", process: .own) { try observeClicks() },
        Case("AudioServiceTests.statusWireAndCoalescing") {
            try Services.recording { host in
                let work = RequestCounts()
                host.requests.specWork = work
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
                try check(work.read().mainWake == 1, "One status is not one wake: \(work.read().mainWake).")
            }
        },
        Case("AudioServiceTests.reentrantEventsShareTheBacklogBound") {
            var firstAnswer: [UInt8] = [0]
            // The first 64 events share a turn, and its commands come after it.
            for track in UInt8(65)...130 { firstAnswer += missingAsset(track: track) }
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
                try check(tracks == Array(UInt8(1)...128),
                          "Of 66 new events, 64 can wait. The page heard \(frames.count) events, the last \(tracks.last ?? 0).")
            }
        },
        Case("AudioServiceTests.cancelAndReplace") {
            try Services.recording { host in
                var batch = [UInt8(0)] + Services.effect(8, kind: 342, body: period)
                batch += Services.cancel(8)
                batch += Services.effect(9, kind: 341)
                batch += missingAsset(track: 9)
                batch += missingAsset(track: 4)
                host.apply(batch, layout: false)
                try flush()
                let frames = Services.received
                try check(frames.count == 2, "A cancelled status leaked or an event was lost.")
                for (frame, track) in zip(frames, [UInt8(9), UInt8(4)]) {
                    try check(frame.id == 9 && frame.bytes.count > 26 &&
                              frame.bytes.prefix(8).elementsEqual([32, 0, 85, 1, 0, 0, 0, 0]) &&
                              frame.bytes[12..<22].elementsEqual([1, track, 0, 0, 0, 0, 0, 0, 0, 0]),
                              "The unsupported asset events arrived out of order or with the wrong tag.")
                }
                host.apply([0] + missingAsset(track: 2) + Services.cancel(9), layout: false)
                try flush()
                try check(Services.received == frames && host.request(9) == nil, "Cancellation delivered a queued event.")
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
        // Nothing is wrong with the file itself, so it is not the same answer as for a damaged one.
        Case("AudioServiceTests.aFileThatChangedOrWentIsUnreadable") {
            for deleted in [false, true] {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-\(UUID().uuidString).wav")
                try FileManager.default.copyItem(at: URL(fileURLWithPath: "tests/apps/audio/tests/fixtures/clicks.wav"), to: url)
                defer { try? FileManager.default.removeItem(at: url) }
                try Services.recording { host in
                    host.apply([0] + Services.effect(1, kind: 341), layout: false)
                    let entry = try require(FileEntry.open(url.path).file, "Missing audio fixture.")
                    if deleted {
                        try FileManager.default.removeItem(at: url)
                    } else {
                        try Data("new text".utf8).write(to: url)
                    }
                    try open(entry, in: host)
                    try MainLoop.wait { host.pending.posted == 0 && host.pending.requests == 0 }
                    try flush()
                    // After the header come the event, the track and why it failed.
                    let answer = try require(Services.received.last, "The page heard nothing.").bytes
                    try check(answer.count > 21 && answer[12] == 1 && answer[21] == 3,
                              "A file that was \(deleted ? "deleted" : "changed") answered \(answer).")
                }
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
        Case("AudioServiceTests.invalidProcessing", fatalMessage: "audio: Process needs Equalized or Bypassed") {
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

private extension AudioService {
    /// What the system does when the output goes away.
    func loseOutput(notice: Bool) {
        guard let engine = running?.engine else { return }
        engine.stop()
        guard notice else { return }
        nonisolated(unsafe) let sender: AnyObject = engine
        DispatchQueue.global().async {
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: sender)
        }
    }
}
