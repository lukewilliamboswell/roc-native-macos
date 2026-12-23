import Foundation
import AVFAudio
@testable import HostAudio
@testable import HostDrawing
@testable import HostTestSupport
import Synchronization

@MainActor
enum AudioAnalysisTests {
    private static func playing(_ generation: UInt64 = 1) -> AudioAnchor {
        AudioAnchor(generation: generation, playing: true, startNode: 0, startSource: 0, sampleRate: 48_000)
    }

    // The test hands the engine to one render thread. The main actor
    // waits for its completion before touching the graph again.
    private final class RenderPass: @unchecked Sendable {
        let engine: AVAudioEngine
        let out: AVAudioPCMBuffer

        init(_ engine: AVAudioEngine, _ out: AVAudioPCMBuffer) {
            self.engine = engine
            self.out = out
        }

        func render() -> Bool {
            (try? engine.renderOffline(512, to: out)) == .success
        }
    }

    /// Holds a run's thread until `release`, or for 30 s.
    private final class Hold: Sendable {
        let entered = DispatchSemaphore(value: 0)
        private let gate = DispatchSemaphore(value: 0)
        private let left = Atomic<Bool>(false)

        var isHeld: Bool { !left.load(ordering: .acquiring) }
        func release() { gate.signal() }
        func wait() {
            entered.signal()
            _ = gate.wait(timeout: .now() + 30)
            left.store(true, ordering: .releasing)
        }
    }

    static let cases: [Case] = [
        Case("AudioAnalysisTests.registeredCallbackDuringStop") {
            let analysis = AudioAnalysis()
            defer { analysis.stop() }
            analysis.offline = true
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let eq = AVAudioUnitEQ(numberOfBands: 1)
            let format = try require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2), "Missing stereo format.")
            let out = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512), "Missing stereo buffer.")
            engine.attach(player)
            engine.attach(eq)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            engine.connect(player, to: eq, format: format)
            engine.connect(eq, to: engine.mainMixerNode, format: format)
            try engine.start()
            defer { analysis.stopGraph { engine.stop() } }
            let pass = RenderPass(engine, out)
            try check(analysis.attach(to: eq.audioUnit, channels: 2), "The EQ refused a render notification.")
            analysis.start()
            try check(pass.render() && analysis.counters().tapped == 1, "Missing first registered callback.")
            analysis.stop()
            try check(pass.render() && analysis.counters().tapped == 1, "An idle tap copied a buffer.")
            try check(analysis.attach(to: eq.audioUnit, channels: 2), "The analysis tap could not resume.")
            analysis.start()
            try check(pass.render() && analysis.counters().tapped == 2, "Resuming lost or duplicated the tap.")

            // Hold the offline notification inside the render callback
            // until stop disables it. A timeout also releases the lock if
            // the callback fails to arrive.
            let locked = DispatchSemaphore(value: 0)
            let released = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                analysis.withRenderLockForTest {
                    locked.signal()
                    let end = Date().addingTimeInterval(5)
                    while analysis.enabledForTest && Date() < end { Thread.sleep(forTimeInterval: 0.001) }
                }
                released.signal()
            }
            try check(locked.wait(timeout: .now() + 5) == .success, "The render lock stayed busy.")
            DispatchQueue.global().async {
                if pass.render() { finished.signal() }
            }
            let deadline = Date().addingTimeInterval(3)
            while !analysis.renderingForTest && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            let overlapped = analysis.renderingForTest
            var rendered = false
            analysis.stopGraph {
                rendered = finished.wait(timeout: .now() + 5) == .success
                engine.stop()
            }
            try check(released.wait(timeout: .now() + 5) == .success, "Stop did not disable the tap.")
            try check(rendered, "The registered callback failed to return.")
            try check(overlapped && !analysis.renderingForTest && !analysis.isRunning, "Stop missed the active render notification.")
        },
        // A callback can be held before its first instruction while its analysis
        // goes and another takes the gate.
        Case("AudioAnalysisTests.aLateCallbackStaysOut") {
            let samples = [Float](repeating: 0.5, count: 512)
            var old: AudioAnalysis? = AudioAnalysis()
            old?.setAnchor(playing())
            old?.start()
            let context = try require(old?.contextForTest, "Missing the context.")
            let gate = try require(old?.gateForTest, "Missing the gate.")
            let hold = Hold()
            defer { hold.release() }
            let left = DispatchSemaphore(value: 0)
            AudioAnalysis.holdEntryForTest { hold.wait() }
            Thread {
                AudioAnalysis.renderForTest(samples, at: 0, offline: false, context: context)
                left.signal()
            }.start()
            try check(hold.entered.wait(timeout: .now() + 5) == .success, "The callback did not start.")

            old?.stop()
            old = nil
            try MainLoop.wait { AudioAnalysis.isUnusedForTest(gate: gate) }
            try check(hold.isHeld, "The analysis waited for the callback.")

            let next = AudioAnalysis()
            defer { next.stop() }
            next.setAnchor(playing())
            next.start()
            try check(next.gateForTest == gate, "The next analysis did not use the gate again.")
            hold.release()
            try check(left.wait(timeout: .now() + 5) == .success, "The late callback did not return.")
            try check(next.counters().tapped == 0 && !next.renderingForTest, "A late callback reached the next analysis.")
            next.renderForTest(samples, at: 0, offline: true)
            try check(next.counters().tapped == 1, "The gate stayed closed to its new owner.")
        },
        Case("AudioAnalysisTests.aShortBufferIsSilence") {
            let analysis = AudioAnalysis()
            defer { analysis.stop() }
            analysis.setAnchor(playing())
            analysis.start()
            analysis.renderForTest([Float](repeating: 0.5, count: 64), at: 0, offline: true, frames: 2_048)
            analysis.wait(for: .drained)
            try check(analysis.latest()?.peakDb == -120, "The tap read past the end of a buffer.")
        },
        Case("AudioAnalysisTests.liveDropsOnContention") {
            let analysis = AudioAnalysis()
            analysis.start()
            defer { analysis.stop() }
            let locked = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                analysis.withRenderLockForTest {
                    locked.signal()
                    _ = release.wait(timeout: .now() + 5)
                }
                finished.signal()
            }
            defer { release.signal() }
            try check(locked.wait(timeout: .now() + 5) == .success, "The worker did not take the render lock.")
            let silence = [Float](repeating: 0, count: 64)
            DispatchQueue.concurrentPerform(iterations: 128) { i in
                analysis.renderForTest(silence, at: Int64(i * 64), offline: false)
            }
            release.signal()
            try check(finished.wait(timeout: .now() + 5) == .success, "The worker did not release the render lock.")
            let c = analysis.counters()
            try check(c.busy == 128 && c.tapped == 0, "A live tap must count each busy buffer once and return immediately.")
            analysis.renderForTest(silence, at: 8_192, offline: false)
            try check(analysis.counters().tapped == 1 && analysis.latestStamp()?.node == 8_192, "The live tap failed after contention.")
        },
        Case("AudioAnalysisTests.stalledRingAndGeneration") {
            let analysis = AudioAnalysis()
            analysis.setAnchor(playing())
            analysis.setStalled(true)
            analysis.start()
            defer { analysis.stop() }
            let chunk = [Float](repeating: 0, count: 64)
            for i in 0..<(AudioAnalysis.stampCount + 3) {
                analysis.renderForTest(chunk, at: Int64(i * 64), offline: true)
            }
            let c = analysis.counters()
            try check(c.waiting == AudioAnalysis.slotCount && c.tapped - c.skipped == Int64(c.waiting), "The render ring did not overwrite the oldest chunks.")
            let stamps = analysis.renderStamps()
            try check(stamps.count == AudioAnalysis.stampCount && stamps.first?.node == 192, "Render stamps lost their order on wrap.")
            try check(stamps.last?.host == 42 && stamps.last?.node == c.tappedTo - 64, "Missing final render stamp.")
            analysis.setAnchor(playing(2))
            try check(analysis.drained, "A new generation retained queued samples.")
        },
        Case("AudioAnalysisTests.measureAndRestart") {
            let analysis = AudioAnalysis()
            var samples = [Float](repeating: 0, count: 4_096)
            samples[2_500] = 1
            for generation: UInt64 in 1...3 {
                analysis.setAnchor(playing(generation))
                analysis.markOnsets()
                analysis.start()
                defer { analysis.stop() }
                analysis.renderForTest(samples, at: 0, offline: true)
                analysis.wait(for: .drained)
                try check(analysis.clickOnsets() == [2_500], "A click was lost across a restart.")
                try check(analysis.takeTimedClicks().isEmpty, "The report enabled capture onsets without a capture.")
                try check(analysis.latest()?.generation == generation && analysis.snapshots().count == 5, "Unexpected snapshot history.")
                analysis.setAnchor(playing(generation + 1))
                try check(analysis.latest() == nil, "A previous generation leaked into the history.")
            }
        },
        Case("AudioAnalysisTests.queuedClicksKeepTheirRenderClocks") {
            let analysis = AudioAnalysis()
            analysis.setAnchor(playing())
            analysis.markOnsets()
            analysis.captureClicks(latency: 0.125)
            analysis.setStalled(true)
            analysis.start()
            defer { analysis.stop() }

            var samples = [Float](repeating: 0, count: 3_200)
            samples[2_500] = 1
            analysis.renderForTest(samples, at: 0, offline: true, host: 100)
            var anchor = playing()
            anchor.playing = false
            analysis.setAnchor(anchor)
            analysis.captureClicks(latency: 0.25)
            anchor.playing = true
            anchor.startNode = 10_000
            anchor.startSource = 3_200
            analysis.setAnchor(anchor)
            analysis.renderForTest(samples, at: 10_000, offline: true, host: 200)
            analysis.renderForTest(samples, at: 13_200, offline: true, host: 0)
            analysis.setStalled(false)

            analysis.wait(for: .drained)
            try check(analysis.clickOnsets() == [2_500, 5_700, 8_900], "The report lost an onset around pause and resume.")
            let clicks = analysis.takeTimedClicks()
            try check(clicks.map(\.host) == [100, 200] && clicks.map(\.offset) == [2_500, 2_500] &&
                      clicks.map(\.rate) == [48_000, 48_000] && clicks.map(\.latency) == [0.125, 0.25],
                      "Queued onsets must use their own render clocks, and need a valid host timestamp.")
            try check(analysis.takeTimedClicks().isEmpty, "The same timed onset was returned twice.")
        },
        Case("AudioAnalysisTests.queuedClicksSurviveStampOverwrite") {
            let analysis = AudioAnalysis()
            var anchor = playing()
            anchor.startNode = 64
            analysis.setAnchor(anchor)
            analysis.markOnsets()
            analysis.captureClicks(latency: 0.125)
            analysis.setStalled(true)
            analysis.start()
            defer { analysis.stop() }

            var samples = [Float](repeating: 0, count: 3_200)
            samples[2_500] = 1
            analysis.renderForTest(samples, at: 0, offline: true, host: 100)
            analysis.renderForTest(samples, at: 3_200, offline: true, host: 101)
            anchor.playing = false
            analysis.setAnchor(anchor)

            let silence = [Float](repeating: 0, count: 64)
            for i in 0..<AudioAnalysis.stampCount {
                analysis.renderForTest(silence, at: 6_400 + Int64(i * 64), offline: true, host: 200)
            }
            analysis.renderForTest(silence, at: 3_200, offline: true, host: 999)
            let stamps = analysis.renderStamps()
            try check(analysis.counters().waiting == 2 && !stamps.contains { $0.host == 100 || $0.host == 101 } &&
                      stamps.last?.host == 999, "The paused renders must replace the previous stamps without queuing samples.")

            anchor.playing = true
            anchor.startNode = 150_000
            anchor.startSource = 6_336
            analysis.setAnchor(anchor)
            analysis.setStalled(false)

            analysis.wait(for: .drained)
            try check(analysis.clickOnsets() == [2_436, 5_636], "The report lost queued onsets after the stamp ring wrapped.")
            let clicks = analysis.takeTimedClicks()
            try check(clicks.map(\.host) == [100, 101] && clicks.map(\.offset) == [2_500, 2_500] &&
                      clicks.map(\.latency) == [0.125, 0.125],
                      "Queued clicks must retain their original host times and buffer offsets after stamp overwrite.")
        },
        Case("AudioAnalysisTests.wakesOnlyForAChunk") {
            let analysis = AudioAnalysis()
            analysis.setAnchor(playing())
            analysis.start()
            defer { analysis.stop() }
            let silence = [Float](repeating: 0, count: 64)
            func settle() { Thread.sleep(forTimeInterval: 0.03) }
            settle()
            try check(analysis.takeWakes() == 0, "The worker woke with nothing queued.")
            analysis.renderForTest(silence, at: 0, offline: true)
            analysis.wait(for: .drained)
            try check(analysis.takeWakes() == 1 && analysis.counters().consumed == 1, "One chunk must wake the worker once.")

            settle()
            var paused = playing()
            paused.playing = false
            analysis.setAnchor(paused)
            for i in 1...50 { analysis.renderForTest(silence, at: Int64(i * 64), offline: true) }
            settle()
            try check(analysis.takeWakes() == 0, "A paused player woke the worker.")

            analysis.setAnchor(playing())
            analysis.setStalled(true)
            for i in 51...60 { analysis.renderForTest(silence, at: Int64(i * 64), offline: true) }
            settle()
            try check(analysis.takeWakes() == 0, "A stalled worker woke.")
            analysis.setStalled(false)
            analysis.wait(for: .drained)
            try check(analysis.takeWakes() == 1 && analysis.counters().consumed == 11, "One wake must take every queued chunk.")
        },
        Case("AudioAnalysisTests.stopLeavesAHeldRunBehind") {
            let analysis = AudioAnalysis()
            defer { analysis.stop() }
            let hold = Hold()
            defer { hold.release() }
            let samples = [Float](repeating: 0.5, count: 2_048)
            analysis.holdForTest(at: .measured) { hold.wait() }
            analysis.setAnchor(playing())
            analysis.start()
            analysis.renderForTest(samples, at: 0, offline: true)
            try check(hold.entered.wait(timeout: .now() + 5) == .success, "The worker measured no window.")
            analysis.releaseHoldForTest()
            analysis.stop()
            try check(hold.isHeld, "Stop waited for the worker.")
            try check(!analysis.isRunning && analysis.drained, "Stop left the held window in the ring.")
            analysis.start()
            analysis.renderForTest(samples, at: 4_096, offline: true)
            analysis.wait(for: .drained)
            try check(hold.isHeld && analysis.runsForTest == 2, "The next run did not measure beside the held one.")
            hold.release()
            try MainLoop.wait { analysis.runsForTest == 1 }
            try check(analysis.snapshots().map(\.centreFrame) == [5_120], "A window of the ended run reached the next run's history.")
            analysis.stop()
        },
        Case("AudioAnalysisTests.stopKeepsTheClicksOfAHeldChunk") {
            let analysis = AudioAnalysis()
            defer { analysis.stop() }
            let hold = Hold()
            defer { hold.release() }
            var samples = [Float](repeating: 0, count: 3_000)
            samples[2_900] = 1
            analysis.setAnchor(playing())
            analysis.markOnsets()
            analysis.captureClicks(latency: 0)
            analysis.holdForTest(at: .taken) { hold.wait() }
            analysis.start()
            analysis.renderForTest(samples, at: 0, offline: true, host: 7)
            try check(hold.entered.wait(timeout: .now() + 5) == .success, "The worker took no chunk.")
            analysis.releaseHoldForTest()
            analysis.stop()
            let clicks = analysis.takeTimedClicks()
            try check(hold.isHeld, "Stop waited for the worker.")
            try check(clicks.map(\.offset) == [2_900], "The click in the chunk being measured missed the drain after stop.")

            // The quiet before the next run's click must survive the held run.
            analysis.start()
            analysis.renderForTest([Float](repeating: 0, count: 2_400), at: 3_000, offline: true, host: 8)
            analysis.wait(for: .drained)
            hold.release()
            try MainLoop.wait { analysis.runsForTest == 1 }
            analysis.renderForTest([1], at: 5_400, offline: true, host: 9)
            analysis.wait(for: .drained)
            analysis.stop()
            try check(analysis.clickOnsets() == [2_900, 5_400] && analysis.takeTimedClicks().map(\.host) == [9],
                      "The ended run changed the clicks of the next one.")
        },
        Case("AudioAnalysisTests.restartsLeaveOneRun") {
            let analysis = AudioAnalysis()
            defer { analysis.stop() }
            let samples = [Float](repeating: 0.5, count: 512)
            try MainLoop.wait { analysis.runsForTest == 0 }
            analysis.setAnchor(playing())
            for i in 0..<100 {
                analysis.start()
                analysis.renderForTest(samples, at: Int64(i * 512), offline: true)
                analysis.stop()
            }
            analysis.start()
            analysis.start()
            try MainLoop.wait { analysis.runsForTest == 1 }
            analysis.stop()
            try MainLoop.wait { analysis.runsForTest == 0 }
        },
    ]
}
