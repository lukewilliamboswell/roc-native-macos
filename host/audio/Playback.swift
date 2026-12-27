// The graph a source plays through, and the start of one off the main thread
// (docs/architecture-media.adoc, "Audio").

import AVFAudio
import AudioToolbox
import CoreAudio
import HostCore
import HostObserve
import RocHost
import Synchronization

/// The 10-band EQ of a graph. Its settings go straight to the audio unit. The
/// properties of `AVAudioUnitEQ` go through a parameter tree, which Core Audio
/// replaces on a thread of its own (docs/architecture-media.adoc, "Audio").
struct Equalizer {
    let unit: AVAudioUnitEQ

    /// Flat, with one-octave parametric bands at `AudioService.centres`.
    init() {
        unit = AVAudioUnitEQ(numberOfBands: AudioService.centres.count)
        for (i, centre) in AudioService.centres.enumerated() {
            set(kAUNBandEQParam_FilterType, band: i, AudioUnitParameterValue(kAUNBandEQFilterType_Parametric))
            set(kAUNBandEQParam_Frequency, band: i, centre)
            set(kAUNBandEQParam_Bandwidth, band: i, AudioService.bandwidth)
            set(kAUNBandEQParam_Gain, band: i, 0)
            set(kAUNBandEQParam_BypassBand, band: i, 0)
        }
        set(kAUNBandEQParam_GlobalGain, 0)
    }

    /// The parameters of band `band` follow those of the first in number.
    func set(_ parameter: AudioUnitParameterID, band: Int = 0, _ value: AudioUnitParameterValue) {
        let status = AudioUnitSetParameter(unit.audioUnit, parameter + AudioUnitParameterID(band), kAudioUnitScope_Global, 0, value, 0)
        guard status == 0 else { fatal("audio: the EQ refused a value for parameter \(parameter) of band \(band) (\(status))") }
    }
}

/// A running engine with a player and an EQ of its own, connected for sources
/// of one format. One thread uses it at a time: the queue that starts it, then
/// the main thread, and last the queue again, which stops it.
final class PlaybackGraph {
    let format: AVAudioFormat
    let manual: Bool
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let eq = Equalizer()
    let tap: AudioAnalysis.Tap
    /// The channels that the tap hears.
    let channels: Int
    /// What it plays to, or nil under the manual clock.
    var device: OutputDevice?
    private let output: @Sendable (AVAudioEngine) -> AudioObjectID?

    typealias Make = @Sendable (AVAudioFormat, _ manual: Bool, AudioAnalysis.Tap) throws -> PlaybackGraph
    /// A graph that plays to the output that the system chooses.
    static let live: Make = { format, manual, tap in
        try PlaybackGraph(format: format, manual: manual, tap: tap) { manual ? nil : AudioOutput.device(of: $0) }
    }

    /// Loads the audio system and starts the device, so it can take long.
    /// `output` says which device an engine plays to.
    init(format: AVAudioFormat, manual: Bool, tap: AudioAnalysis.Tap, output: @escaping @Sendable (AVAudioEngine) -> AudioObjectID?) throws {
        self.output = output
        self.format = format
        self.manual = manual
        self.tap = tap
        engine.attach(player)
        engine.attach(eq.unit)
        if manual {
            guard let out = AVAudioFormat(standardFormatWithSampleRate: AudioService.manualRate, channels: 2) else { fatal("audio: no manual rendering format") }
            try engine.enableManualRenderingMode(.offline, format: out, maximumFrameCount: AudioService.manualChunk)
        } else {
            AudioOutput.choose(for: engine)
        }
        engine.connect(player, to: eq.unit, format: format)
        engine.connect(eq.unit, to: engine.mainMixerNode, format: format)
        channels = Int(eq.unit.outputFormat(forBus: 0).channelCount)
        engine.prepare()
        try engine.start()
        tap.add(to: eq.unit.audioUnit)
        device = deviceID.map(OutputDevice.init)
    }

    /// Waits until the output has stopped.
    fileprivate func stop() {
        engine.stop()
        tap.remove(from: eq.unit.audioUnit)
    }

    /// The device that the engine plays to now. It follows the system's choice
    /// of output while it runs.
    var deviceID: AudioObjectID? { output(engine) }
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
    init(format: AVAudioFormat, manual: Bool, tap: AudioAnalysis.Tap, make: @escaping PlaybackGraph.Make, then: @escaping @MainActor @Sendable () -> Void) {
        Self.run { [self] in
            if !cancelled.load(ordering: .relaxed) {
                // Only `take` could wait for this lock, and it comes later.
                state.withLock { $0 = .ended(Self.outcome { try make(format, manual, tap) }) }
            }
            // Behind the status that the page has yet to hear.
            MainActorFIFO.shared.post(then)
        }
    }

    private static func outcome(_ make: () throws -> PlaybackGraph) -> Outcome {
        let recording = Observe.current, start = recording?.now()
        defer { if let start { recording?.record(.audioStart, from: start) } }
        do { return .started(try make()) } catch {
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
