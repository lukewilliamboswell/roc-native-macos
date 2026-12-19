import Foundation
import AVFAudio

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

    static let cases: [Case] = [
        Case("AudioAnalysisTests.registeredCallbackDuringStop") {
            let analysis = AudioAnalysis()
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
                let end = Date().addingTimeInterval(5)
                while !analysis.drained && Date() < end { Thread.sleep(forTimeInterval: 0.001) }
                try check(analysis.drained, "The analysis worker stalled.")
                try check(analysis.clickOnsets() == [2_500], "A click was lost across a restart.")
                try check(analysis.latest()?.generation == generation && analysis.snapshots().count == 5, "Unexpected snapshot history.")
                analysis.setAnchor(playing(generation + 1))
                try check(analysis.latest() == nil, "A previous generation leaked into the history.")
            }
        },
    ]
}
