// The graph a source plays through, and the start of one off the main thread
// (docs/architecture-media.adoc, "Audio").

import AVFAudio
import CoreAudio
import HostCore
import HostObserve
import Synchronization

/// A running engine with a player and an EQ of its own, connected for sources
/// of one format. One thread uses it at a time: the queue that starts it, and
/// then the main thread. It is not `Sendable`, so the compiler checks that.
final class PlaybackGraph {
    let format: AVAudioFormat
    let manual: Bool
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let eq = AudioService.makeEq()
    /// What it plays to, or nil under the manual clock.
    private(set) var device: OutputDevice?

    /// Loads the audio system and starts the device, so it can take long.
    init(format: AVAudioFormat, manual: Bool) throws {
        self.format = format
        self.manual = manual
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
        engine.prepare()
        try engine.start()
        _ = findDevice()
    }

    /// The engine follows the system's choice of output while it runs. Core
    /// Audio is asked about a device only once, because its answers can wait.
    /// Whether it is another device than before.
    func findDevice() -> Bool {
        guard !manual else { return false }
        let id = AudioOutput.device(of: engine)
        guard device?.id != id else { return false }
        device = OutputDevice(id)
        return true
    }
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
    /// starts, and the stops of graphs that nobody took, run one at a time.
    static let queue = DispatchQueue(label: "roc-native-macos.audio", qos: .userInitiated)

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
    init(format: AVAudioFormat, manual: Bool, then: @escaping @MainActor @Sendable () -> Void) {
        Self.queue.async { [self] in
            if !cancelled.load(ordering: .relaxed) {
                // Only `take` could wait for this lock, and it comes later.
                state.withLock { $0 = .ended(Self.make(format, manual)) }
            }
            // Behind the status that the page has yet to hear.
            MainActorFIFO.shared.post(then)
        }
    }

    #if HOST_TEST
    /// Why the next start fails, as one does without an output device.
    static let failure = Mutex<String?>(nil)
    #endif

    private static func make(_ format: AVAudioFormat, _ manual: Bool) -> Outcome {
        #if HOST_TEST
        let failure = failure.withLock { failure in
            defer { failure = nil }
            return failure
        }
        if let failure { return .failed(failure) }
        #endif
        let recording = Observe.current, start = recording?.now()
        defer { if let start { recording?.record(.audioStart, from: start) } }
        do { return .started(try PlaybackGraph(format: format, manual: manual)) } catch {
            return .failed(AudioService.describe(error))
        }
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
        Self.queue.async { [self] in
            state.withLock { state in
                if case .ended(.started(let graph)) = state { graph.engine.stop() }
                state = .none
            }
        }
    }
}
