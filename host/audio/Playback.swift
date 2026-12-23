// The graph a source plays through, and the start of one off the main thread
// (docs/architecture-media.adoc, "Audio").

import AVFAudio
import CoreAudio
import HostCore
import HostObserve
import RocHost
import Synchronization

/// A running engine with a player and an EQ of its own, connected for sources
/// of one format. One thread uses it at a time: the queue that starts it, then
/// the main thread, and last the queue again, which stops it.
final class PlaybackGraph {
    let format: AVAudioFormat
    let manual: Bool
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let eq = AudioService.makeEq()
    let tap: AudioAnalysis.Tap
    /// The channels that the tap hears.
    let channels: Int
    /// What it plays to, or nil under the manual clock.
    var device: OutputDevice?

    /// Loads the audio system and starts the device, so it can take long.
    init(format: AVAudioFormat, manual: Bool, tap: AudioAnalysis.Tap) throws {
        self.format = format
        self.manual = manual
        self.tap = tap
        engine.attach(player)
        engine.attach(eq)
        if manual {
            guard let out = AVAudioFormat(standardFormatWithSampleRate: AudioService.manualRate, channels: 2) else { fatal("audio: no manual rendering format") }
            try engine.enableManualRenderingMode(.offline, format: out, maximumFrameCount: AudioService.manualChunk)
        } else {
            AudioOutput.choose(for: engine)
        }
        engine.connect(player, to: eq, format: format)
        engine.connect(eq, to: engine.mainMixerNode, format: format)
        channels = Int(eq.outputFormat(forBus: 0).channelCount)
        engine.prepare()
        try engine.start()
        tap.add(to: eq.audioUnit)
        device = deviceID.map(OutputDevice.init)
    }

    /// Waits until the output has stopped.
    fileprivate func stop() {
        engine.stop()
        tap.remove(from: eq.audioUnit)
    }

    /// The device that the engine plays to now. It follows the system's choice
    /// of output while it runs.
    var deviceID: AudioObjectID? {
        #if HOST_TEST
        if let id = Self.deviceForTest.withLock({ $0 }) { return id }
        #endif
        return manual ? nil : AudioOutput.device(of: engine)
    }

    #if HOST_TEST
    static let deviceForTest = Mutex<AudioObjectID?>(nil)
    #endif
}

/// An output device, as Core Audio described it when the graph came to it.
struct OutputDevice {
    let id: AudioObjectID
    let name: String
    let uid: String
    /// The device's latency plus its stream's, in seconds.
    let latency: Double

    init(_ id: AudioObjectID) {
        self.id = id
        name = AudioOutput.name(id)
        uid = AudioOutput.uid(id)
        let l = AudioOutput.latency(id)
        latency = l.rate > 0 ? Double(l.device + l.stream) / l.rate : 0
    }
}

/// One start of a graph, which the main thread takes once.
final class GraphStart: Sendable {
    /// Apple does not say what calls to one engine do when they overlap, so
    /// every start and stop, and what is asked of a device, runs one at a time.
    static let queue = DispatchQueue(label: "roc-native-macos.audio", qos: .userInitiated)

    /// Run a call that can wait for the output. The process does not end
    /// before it has ended, or two seconds have passed (`QuitWait`). It must not
    /// wait for the main thread.
    static func run(_ call: @escaping @Sendable () -> Void) {
        let id = InFlight.current.beginCall()
        queue.async {
            call()
            InFlight.current.endCall(id)
        }
    }

    enum Outcome {
        case started(PlaybackGraph)
        case failed(String)
    }
    private enum State {
        case none
        case ended(Outcome)
    }
    private let state = Mutex(State.none)
    private let cancelled = Atomic(false)

    /// Start a graph. `then` runs on the main thread, also after `cancel`.
    init(format: AVAudioFormat, manual: Bool, tap: AudioAnalysis.Tap, then: @escaping @MainActor @Sendable () -> Void) {
        Self.run { [self] in
            if !cancelled.load(ordering: .relaxed) {
                // Only `take` could wait for this lock, and it comes later.
                state.withLock { $0 = .ended(Self.make(format, manual, tap)) }
            }
            // Behind the status that the page has yet to hear.
            MainActorFIFO.shared.post(then)
        }
    }

    #if HOST_TEST
    /// Why the next start fails, as one does without an output device.
    static let failure = Mutex<String?>(nil)
    #endif

    private static func make(_ format: AVAudioFormat, _ manual: Bool, _ tap: AudioAnalysis.Tap) -> Outcome {
        #if HOST_TEST
        let failure = failure.withLock { failure in
            defer { failure = nil }
            return failure
        }
        if let failure { return .failed(failure) }
        #endif
        let recording = Observe.current, start = recording?.now()
        defer { if let start { recording?.record(.audioStart, from: start) } }
        do { return .started(try PlaybackGraph(format: format, manual: manual, tap: tap)) } catch {
            return .failed(AudioService.describe(error))
        }
    }

    /// Stop a graph that the main thread has done with, after all that the queue
    /// was given before. A start that comes later waits for the device to be free.
    @MainActor static func stop(_ graph: PlaybackGraph) {
        // The caller has let go of it, so the queue is its only user.
        nonisolated(unsafe) let graph = graph
        run { graph.stop() }
    }

    /// The started graph, once, or nil after `cancel`.
    @MainActor func take() -> Outcome? {
        guard !cancelled.load(ordering: .relaxed) else { return nil }
        return state.withLock { state in
            let was = state
            state = .none
            guard case .ended(let outcome) = was else { return nil }
            return outcome
        }
    }

    /// Nobody wants the graph any more. The queue stops it, once it is there.
    @MainActor func cancel() {
        cancelled.store(true, ordering: .relaxed)
        Self.run { [self] in
            state.withLock { state in
                if case .ended(.started(let graph)) = state { graph.stop() }
                state = .none
            }
        }
    }
}
