// Live measurements of a playback session's signal: a tap after the EQ and
// before the output volume, copied into preallocated storage, analysed with
// Accelerate on a native worker thread, published as a bounded history of
// timestamped snapshots (docs/architecture-media.adoc, "Audio").

import Foundation
import Accelerate
import AudioToolbox
import HostCore
import HostDrawing
import HostObserve
import Synchronization

/// One measurement of one analysis window. Plain Swift data, safe to hand
/// to any thread.
struct AudioSnapshot: Sendable {
    /// The playback generation it belongs to (Audio.swift): a seek, a
    /// replacement or a stop starts a new one, and invalidates the old one's.
    let generation: UInt64
    /// Counts snapshots across generations, so a reader can tell new from seen.
    let seq: UInt64
    /// The source frame at the window's centre, and the source's rate.
    let centreFrame: Int64
    let sampleRate: Double
    /// Mean-square level over the window, averaged across channels, in dB
    /// relative to full scale (a full-scale square wave reads 0, a
    /// full-scale sine -3.01); the floor is -120.
    let rmsDb: Float
    /// The largest absolute sample over the window and channels, in dBFS.
    let peakDb: Float
    /// Energy per band (`AudioAnalysis.bandEdges`), in dB relative to a
    /// full-scale sine whose energy falls in one band; the floor is -120.
    let bandsDb: [Float]
    /// The window's mono signal (channels averaged) as `envelopePoints`
    /// min/max pairs, each over 64 samples, in sample units (-1...1).
    let envelopeMin: [Float]
    let envelopeMax: [Float]
    /// The window's mono signal at half its rate: `waveformPoints` values,
    /// each the mean of two samples, oldest first.
    let waveform: [Float]
    /// The first and second channels alone, as `waveform` is made (a mono
    /// source's are both its one channel).
    var left: [Float] = []
    var right: [Float] = []

    /// The window centre's place on the source timeline, in milliseconds.
    var atMs: Double { Double(centreFrame) * 1000 / sampleRate }
}

/// Where the tapped signal stands on the source timeline. The main thread
/// sets it at every change of generation and transport; the tap reads it.
struct AudioAnchor: Sendable {
    var generation: UInt64 = 0
    /// Whether the player is playing from a known start: a tapped buffer
    /// otherwise is silence or of unknown place, which is left out.
    var playing = false
    /// The node time (in the tapped node's frames) the player started at,
    /// and the source frame it started from. A frame rendered before it
    /// belongs to an earlier generation or run.
    var startNode: Int64 = 0
    var startSource: Int64 = 0
    var sampleRate: Double = 44100
}

/// The main actor's side of the measurements. It starts and ends the runs of
/// the worker and says which tap they hear. The queue that owns a graph adds
/// and removes its tap. This side never waits for a run, or for
/// the render callback, except under a spec's manual clock.
/// The manual says who owns what (docs/architecture-media.adoc, "Audio").
final class AudioAnalysis: @unchecked Sendable {
    static let window = 2048
    static let hop = 512
    static let log2n: vDSP_Length = 11
    static let bandCount = 24
    static let envelopePoints = 32
    static let waveformPoints = 1024
    /// Snapshots kept, about 1.4 s at 48 kHz: enough for an output with
    /// 300 ms of latency and a picture offset of 500 ms either way.
    static let historyBound = 128
    /// Rendered buffers waiting for the worker, and the frames each holds:
    /// a render cycle is 512 frames on most outputs (10.7 ms at 48 kHz), so
    /// the ring holds about a third of a second before it overwrites.
    static let slotCount = 32
    static let slotFrames = 8192
    /// Channels measured: the first two (a mono source is one).
    static let maxChannels = 2
    /// A manual render runs on the main thread. It can wait for space to
    /// copy a chunk, which makes the measurements independent of scheduling.
    @MainActor var offline = false
    /// Band edges in Hz: 24 bands, logarithmically spaced from 40 Hz to
    /// 16 kHz (each about a third of an octave wide, a ratio of 400^(1/24)).
    static let bandEdges: [Double] = (0...bandCount).map { 40 * pow(400, Double($0) / Double(bandCount)) }

    // MARK: The render thread and the worker

    struct RenderStamp: Sendable { var node: Int64 = 0; var host: UInt64 = 0; var frames: Int32 = 0 }
    static let stampCount = 2048
    private struct Slot: Sendable {
        var generation: UInt64 = 0
        var start: Int64 = 0
        var frames = 0
        var channels = 0
        var rate: Double = 0
        /// The render buffer's host time, or zero if unavailable or capture is off.
        var captureHost: UInt64 = 0
        /// Where this chunk starts in its render buffer, in node frames.
        var bufferOffset: Int64 = 0
        var captureLatency: Double = 0
    }

    /// The way in for the render callbacks of one analysis. Nothing promises
    /// that a stopped engine or a removed tap waits for a callback that has yet
    /// to enter. So a gate is never freed: a later analysis uses it again, and
    /// there are as many as there ever were analyses at once.
    private struct RenderGate: ~Copyable {
        /// A gate starts at a multiple of this. The rest of a callback's
        /// context is the number of its registration, from 1.
        static let alignment = 1024
        private static let unused = Mutex<[UInt]>([])

        let callbacks = Atomic<Int>(0)
        /// The registration whose callbacks may enter, or zero.
        let open = Atomic<Int>(0)
        /// Only the main thread changes it.
        private(set) var registration = 0
        /// Read only by a callback that may enter.
        private(set) var state: UnsafeMutablePointer<RenderState>?

        /// A number for another tap. `open` says which one's callbacks may enter.
        mutating func register() { registration = registration % (Self.alignment - 1) + 1 }

        static func take(_ state: UnsafeMutablePointer<RenderState>) -> UnsafeMutablePointer<RenderGate> {
            let gate: UnsafeMutablePointer<RenderGate>
            if let address = unused.withLock({ $0.popLast() }), let used = UnsafeMutablePointer<RenderGate>(bitPattern: address) {
                gate = used
            } else {
                gate = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<RenderGate>.size, alignment: alignment)
                    .bindMemory(to: RenderGate.self, capacity: 1)
                gate.initialize(to: RenderGate())
            }
            gate.pointee.register()
            gate.pointee.state = state
            return gate
        }

        /// Run `body` once no render callback is inside, now if none is. The
        /// gate is closed, so no other can enter. A callback counts itself
        /// before it looks whether the gate is open, and this looks at the
        /// count after the gate was closed: one of the two sees the other.
        static func whenQuiet(_ address: UInt, _ body: @escaping @Sendable () -> Void) {
            guard let gate = UnsafeMutablePointer<RenderGate>(bitPattern: address) else { return }
            guard gate.pointee.callbacks.load(ordering: .sequentiallyConsistent) == 0 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { whenQuiet(address, body) }
                return
            }
            body()
        }

        /// Free the state behind the closed gate, and keep the gate for the next.
        static func retire(_ address: UInt) {
            whenQuiet(address) {
                guard let gate = UnsafeMutablePointer<RenderGate>(bitPattern: address) else { return }
                gate.pointee.state?.deinitialize(count: 1)
                gate.pointee.state?.deallocate()
                gate.pointee.state = nil
                unused.withLock { $0.append(address) }
            }
        }

        #if HOST_TEST
        static func isUnused(_ address: UInt) -> Bool { unused.withLock { $0.contains(address) } }
        #endif
    }

    private struct RenderState: ~Copyable {
        let ring = Mutex(Ring())
        let busy = Atomic<Int64>(0)
    }

    /// Only value fields and raw, preallocated storage are reachable from
    /// the tap. Neither the history nor a reference to the owner lives here.
    /// Each pointer is owned by this noncopyable ring. No reference to
    /// its storage leaves the locked section, including during teardown.
    private struct Ring: ~Copyable, @unchecked Sendable {
        var anchor = AudioAnchor()
        var head = 0, count = 0
        /// The run that may take chunks. Only the main thread changes it.
        var run: Run?
        /// Whether that run sleeps and has had no signal since.
        var waiting = false
        var stalled = false, inFlight = false
        /// Whether the main thread waits for the run's next chunk to be done.
        var awaited = false
        var tapChannels = 1
        var tapped: Int64 = 0, skipped: Int64 = 0, consumed: Int64 = 0, chunkFrames = 0
        var tappedTo: Int64 = .min
        var stampNext = 0, stampFill = 0
        var captureLatency: Double?
        let stamps: UnsafeMutablePointer<RenderStamp>
        let slots: UnsafeMutablePointer<Slot>
        let slotData: UnsafeMutablePointer<Float>

        init() {
            stamps = .allocate(capacity: stampCount)
            stamps.initialize(repeating: RenderStamp(), count: stampCount)
            slots = .allocate(capacity: slotCount)
            slots.initialize(repeating: Slot(), count: slotCount)
            slotData = AudioAnalysis.allocate(slotCount * slotFrames * maxChannels)
        }

        deinit {
            stamps.deinitialize(count: stampCount)
            stamps.deallocate()
            slots.deinitialize(count: slotCount)
            slots.deallocate()
            slotData.deinitialize(count: slotCount * slotFrames * maxChannels)
            slotData.deallocate()
        }

        /// The run to signal after the lock is released, if it sleeps and has
        /// something to do. One signal answers each sleep, so a chunk that
        /// finds it awake sends none.
        mutating func sleeper() -> Run? {
            guard waiting, !stalled, count > 0, let run else { return nil }
            waiting = false
            return run
        }

        /// Copy a buffer, and return the run to signal for it.
        mutating func copy(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, at: Int64, host: UInt64) -> Run? {
            chunkFrames = frames
            tappedTo = max(tappedTo, at + Int64(frames))
            tapped += 1
            stamps[stampNext] = RenderStamp(node: at, host: host, frames: Int32(frames))
            stampNext = (stampNext + 1) % AudioAnalysis.stampCount
            stampFill = min(stampFill + 1, AudioAnalysis.stampCount)
            guard run != nil, anchor.playing, frames > 0 else { return nil }
            // The source frame of the buffer's first sample, and what of it was
            // rendered before the player started.
            let first = anchor.startSource + (at - anchor.startNode)
            let skip = Int(max(0, min(Int64(frames), anchor.startNode - at)))
            guard skip < frames else { return nil }
            // The list's buffers follow its count, at the buffers' alignment (8),
            // read directly: the CoreAudio overlay's buffer-list wrapper would
            // need symbols the catalog does not own.
            let lists = Int(list.pointee.mNumberBuffers)
            let buffers = (UnsafeMutableRawPointer(list) + MemoryLayout<AudioBuffer>.alignment).assumingMemoryBound(to: AudioBuffer.self)
            // Deinterleaved: one buffer a channel (AVAudioEngine's standard
            // format). An interleaved buffer is read at its stride.
            guard lists > 0 else { return nil }
            let interleaved = lists == 1 && buffers[0].mNumberChannels > 1
            let stride = interleaved ? Int(buffers[0].mNumberChannels) : 1
            let channels = min(interleaved ? stride : lists, tapChannels, AudioAnalysis.maxChannels)
            guard channels > 0 else { return nil }
            let bytes = frames * stride * MemoryLayout<Float>.stride
            let captureHost = captureLatency == nil ? 0 : host
            let latency = captureLatency ?? 0
            var offset = skip
            while offset < frames {
                let n = min(frames - offset, AudioAnalysis.slotFrames)
                let index: Int
                if count == AudioAnalysis.slotCount {
                    // The worker is behind: the oldest chunk is overwritten.
                    index = head
                    head = (head + 1) % AudioAnalysis.slotCount
                    skipped += 1
                } else {
                    index = (head + count) % AudioAnalysis.slotCount
                    count += 1
                }
                // A paused graph can keep stamping long after this chunk was queued.
                // Keep the original timestamp and latency with its samples.
                let bufferOffset = Int64(offset)
                slots[index] = Slot(generation: anchor.generation, start: first + bufferOffset, frames: n,
                                    channels: channels, rate: anchor.sampleRate, captureHost: captureHost,
                                    bufferOffset: bufferOffset, captureLatency: latency)
                for c in 0..<channels {
                    let to = slotData + (index * AudioAnalysis.maxChannels + c) * AudioAnalysis.slotFrames
                    let buffer = buffers[interleaved ? 0 : c]
                    // A buffer without its samples is silence.
                    guard let raw = buffer.mData, Int(buffer.mDataByteSize) >= bytes else { to.update(repeating: 0, count: n); continue }
                    let from = raw.assumingMemoryBound(to: Float.self)
                    if interleaved {
                        for i in 0..<n { to[i] = from[(offset + i) * stride + c] }
                    } else {
                        to.update(from: from + offset, count: n)
                    }
                }
                offset += n
            }
            return sleeper()
        }
    }

    /// One start of the worker: its thread, and every buffer only that thread
    /// writes. A stop ends it without waiting, and the thread frees it.
    /// The next start makes another, so the two share no buffer.
    private final class Run: @unchecked Sendable {
        let id: UInt64
        let wake = DispatchSemaphore(value: 0)
        let input = AudioAnalysis.allocate(slotFrames * maxChannels)
        /// The chunk in `input`, until its clicks are found.
        var unsearched: Slot?
        let capacity = window + slotFrames
        let fifo = AudioAnalysis.allocate((window + slotFrames) * maxChannels)
        var frames = 0, start: Int64 = 0, generation: UInt64 = .max, channels = 0, rate: Double = 0
        let scratch = AudioAnalysis.allocate(window)
        let real = AudioAnalysis.allocate(window / 2), imag = AudioAnalysis.allocate(window / 2)
        let power = AudioAnalysis.allocate(window / 2)

        #if HOST_TEST
        var live: LiveRuns?
        #endif

        init(id: UInt64) { self.id = id }

        deinit {
            for buffer in [input, fifo, scratch, real, imag, power] { buffer.deallocate() }
            #if HOST_TEST
            live?.count.wrappingSubtract(1, ordering: .relaxed)
            #endif
        }
    }

    /// What the runs and the main thread share. The last of them to finish
    /// frees it. The FFT setup and the window are only read.
    private final class Shared: @unchecked Sendable {
        let render: UnsafeMutablePointer<RenderState>
        let gate: UnsafeMutablePointer<RenderGate>
        let history = Mutex(History())
        let clicks = Mutex(Clicks())
        let fft: FFTSetup
        let hann = AudioAnalysis.allocate(window)
        /// Answers `Ring.awaited`, once for each time it was set.
        let progress = DispatchSemaphore(value: 0)
        let wakes = Atomic<Int64>(0)
        #if HOST_TEST
        let hold = Mutex<(point: HoldPoint, body: @Sendable () -> Void)?>(nil)
        func reached(_ point: HoldPoint) {
            if let hold = hold.withLock({ $0 }), hold.point == point { hold.body() }
        }
        #endif

        init() {
            render = .allocate(capacity: 1)
            render.initialize(to: RenderState())
            gate = RenderGate.take(render)
            guard let setup = vDSP_create_fftsetup(AudioAnalysis.log2n, FFTRadix(kFFTRadix2)) else { fatal("audio analysis: cannot create the FFT setup") }
            fft = setup
            vDSP_hann_window(hann, vDSP_Length(window), Int32(vDSP_HANN_DENORM))
        }

        deinit {
            vDSP_destroy_fftsetup(fft)
            hann.deallocate()
            RenderGate.retire(UInt(bitPattern: gate))
        }

        /// Find the clicks in the run's chunk, if nobody has yet. The run does
        /// it, or the main thread when it ends the run, which holds the lock
        /// for one pass over the chunk and never for a measurement. So no
        /// click arrives after the run's end.
        /// A click starts where the first channel goes over 0.3 after at least
        /// 50 ms under 0.02 (AVTiming.swift's fixture: 5 ms bursts, 500 ms apart).
        func findClicks(in run: Run) {
            clicks.withLock { state in
                guard let s = run.unsearched else { return }
                run.unsearched = nil
                guard state.marked else { return }
                let needed = Int(s.rate * 0.05)
                for i in 0..<s.frames {
                    let v = abs(run.input[i])
                    if v > 0.3, state.quiet >= needed {
                        if state.frames.count < 4096 { state.frames.append(s.start + Int64(i)) }
                        if s.captureHost != 0 {
                            state.pending.append(TimedClick(host: s.captureHost, offset: s.bufferOffset + Int64(i),
                                                            rate: s.rate, latency: s.captureLatency))
                        }
                    }
                    state.quiet = v < 0.02 ? state.quiet + 1 : 0
                }
            }
        }
    }

    private let shared: Shared
    private var render: UnsafeMutablePointer<RenderState> { shared.render }
    private var gate: UnsafeMutablePointer<RenderGate> { shared.gate }
    /// What the current registration's callbacks receive.
    @MainActor private var context: UnsafeMutableRawPointer { UnsafeMutableRawPointer(gate) + registration }
    private struct History: Sendable {
        /// The run whose windows are wanted, or zero.
        var run: UInt64 = 0
        var generation: UInt64 = 0
        var seq: UInt64 = 0
        var snapshots: [AudioSnapshot] = []
    }
    private struct Clicks: Sendable {
        var marked = false
        var frames: [Int64] = []
        var pending: [TimedClick] = []
        /// How many frames have been quiet so far, for `findClicks`. It goes
        /// on from one run to the next.
        var quiet = 0
    }

    // MARK: The runs

    @MainActor private var run: Run?
    #if HOST_TEST
    private let liveRunsForTest = LiveRuns()
    #endif
    @MainActor private var runs: UInt64 = 0
    /// The tap whose callbacks a run lets in.
    @MainActor private var registration: Int

    private static func allocate(_ count: Int) -> UnsafeMutablePointer<Float> {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
        p.initialize(repeating: 0, count: count)
        return p
    }

    @MainActor init() {
        shared = Shared()
        registration = shared.gate.pointee.registration
    }

    deinit {
        precondition(render.pointee.ring.withLock { $0.run == nil })
    }

    // MARK: The main thread's side

    /// Start a run (the first consumer arrived).
    @MainActor func start() {
        guard run == nil else { return }
        runs += 1
        let run = Run(id: runs)
        #if HOST_TEST
        run.live = liveRunsForTest
        liveRunsForTest.count.wrappingAdd(1, ordering: .relaxed)
        #endif
        self.run = run
        shared.history.withLock { $0.run = run.id }
        render.pointee.ring.withLock { ring in
            ring.run = run
            ring.waiting = false
        }
        let shared = shared, session = Observe.current
        let thread = Thread {
            session?.registerThread("audio-analysis")
            AudioWorker(shared, run).work()
            session?.threadExit()
        }
        thread.name = "roc-native-macos.audio-analysis"
        thread.qualityOfService = .userInitiated
        thread.start()
        gate.pointee.open.store(registration, ordering: .sequentiallyConsistent)
    }

    /// End the run without waiting for it. A window it still measures is
    /// not wanted any more, so the history refuses it.
    @MainActor func stop() {
        guard let run else { return }
        // The graph can keep playing with no consumers. Leave its original
        // notification and context in place, inert until the next start.
        gate.pointee.open.store(0, ordering: .sequentiallyConsistent)
        render.pointee.ring.withLock { ring in
            ring.run = nil
            ring.waiting = false
            ring.inFlight = false
            ring.head = 0
            ring.count = 0
        }
        run.wake.signal()
        self.run = nil
        shared.findClicks(in: run)
        // A callback may still hold the run to signal it. Keep it until that
        // has left, so that the render thread never frees one.
        RenderGate.whenQuiet(UInt(bitPattern: gate)) { [shared] in withExtendedLifetime((shared, run)) {} }
        shared.history.withLock { view in
            view.run = 0
            view.snapshots.removeAll(keepingCapacity: true)
        }
    }

    var isRunning: Bool { render.pointee.ring.withLock { $0.run != nil } }
    /// How often the runs woke since the last call.
    @MainActor func takeWakes() -> Int64 { shared.wakes.exchange(0, ordering: .relaxed) }

    /// Change the generation for readers first. An old window the worker
    /// is still computing can no longer repopulate the cleared history.
    func setAnchor(_ a: AudioAnchor) {
        shared.history.withLock { view in
            if view.generation != a.generation {
                view.generation = a.generation
                view.snapshots.removeAll(keepingCapacity: true)
            }
        }
        render.pointee.ring.withLock { ring in
            if ring.anchor.generation != a.generation { ring.head = 0; ring.count = 0 }
            ring.anchor = a
        }
    }

    /// The scripted stall exercises overwriting the oldest queued chunk.
    func setStalled(_ on: Bool) {
        let sleeper = render.pointee.ring.withLock { ring in
            ring.stalled = on
            return ring.sleeper()
        }
        sleeper?.wake.signal()
    }

    enum Goal { case drained, room }

    /// Under the manual clock: wait until the run has measured every chunk,
    /// or has room for another, unless a spec stalled it. The callback runs on
    /// the main thread there, so the clock itself has to wait. A run that
    /// finishes no chunk for 60 s has stopped, which is fatal, never a silent
    /// skip.
    @MainActor func wait(for goal: Goal) {
        while true {
            let done = render.pointee.ring.withLock { ring -> Bool in
                let reached = switch goal {
                case .drained: ring.count == 0 && !ring.inFlight
                case .room: ring.count < Self.slotCount - 1
                }
                if reached || ring.stalled || ring.run == nil { return true }
                ring.awaited = true
                return false
            }
            if done { return }
            if case .timedOut = shared.progress.wait(timeout: .now() + 60) {
                fatal("audio: the analysis worker finished no chunk for 60 s under the manual clock")
            }
        }
    }

    func snapshots() -> [AudioSnapshot] { shared.history.withLock { $0.snapshots } }
    func latest() -> AudioSnapshot? { shared.history.withLock { $0.snapshots.last } }

    func counters() -> (tapped: Int64, skipped: Int64, busy: Int64, consumed: Int64, waiting: Int, chunkFrames: Int, tappedTo: Int64) {
        let misses = render.pointee.busy.load(ordering: .relaxed)
        return render.pointee.ring.withLock { ($0.tapped, $0.skipped, misses, $0.consumed, $0.count, $0.chunkFrames, $0.tappedTo) }
    }

    func latestStamp() -> RenderStamp? {
        render.pointee.ring.withLock { ring in
            ring.stampFill > 0 ? ring.stamps[(ring.stampNext - 1 + Self.stampCount) % Self.stampCount] : nil
        }
    }

    /// Copy under the render lock. Allocate the result beforehand.
    func renderStamps() -> [RenderStamp] {
        Array(unsafeUninitializedCapacity: Self.stampCount) { buffer, filled in
            filled = render.pointee.ring.withLock { ring in
                let start = ring.stampNext - ring.stampFill + Self.stampCount
                for i in 0..<ring.stampFill {
                    (buffer.baseAddress! + i).initialize(to: ring.stamps[(start + i) % Self.stampCount])
                }
                return ring.stampFill
            }
        }
    }

    func markOnsets() {
        shared.clicks.withLock {
            $0.marked = true
            $0.frames.removeAll(keepingCapacity: true)
        }
    }

    func clickOnsets() -> [Int64] { shared.clicks.withLock { $0.frames } }

    @MainActor func captureClicks(latency: Double?) {
        render.pointee.ring.withLock { $0.captureLatency = latency }
    }

    @MainActor func takeTimedClicks() -> [TimedClick] {
        shared.clicks.withLock { state in
            let pending = state.pending
            state.pending = []
            return pending
        }
    }

    var drained: Bool { render.pointee.ring.withLock { $0.count == 0 && !$0.inFlight } }

    // MARK: The render thread's side: copy and return, never wait

    /// A measuring tap: a render notification on the EQ's audio unit
    /// (`AudioUnitAddRenderNotify`), so every render cycle's buffer arrives
    /// as soon as it is rendered, after the EQ and before the main mixer's
    /// volume. AVAudioEngine's `installTap` delivers 100 ms at a time
    /// whatever buffer size is asked for, so its newest data is up to a
    /// chunk old.
    ///
    /// Adding and removing it can wait for the audio system, so the queue that
    /// owns the graph does both. A tap can outlive its analysis: the gate that
    /// it points to is never freed, and is open to one tap at a time.
    struct Tap: Sendable {
        fileprivate let registration: Int
        fileprivate let gate: UInt
        private let offline: Bool

        fileprivate init(_ registration: Int, _ gate: UInt, offline: Bool) {
            (self.registration, self.gate, self.offline) = (registration, gate, offline)
        }

        private var callback: AURenderCallback { offline ? AudioAnalysis.offlineNotify : AudioAnalysis.notify }
        private var context: UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: gate + UInt(registration)) }

        func add(to unit: AudioUnit) {
            guard AudioUnitAddRenderNotify(unit, callback, context) == 0 else {
                fatal("audio: the EQ's audio unit refused the measuring tap's render notification")
            }
        }

        func remove(from unit: AudioUnit) {
            guard AudioUnitRemoveRenderNotify(unit, callback, context) == 0 else {
                fatal("audio: could not remove the measuring tap from the EQ's audio unit")
            }
        }
    }

    /// A tap for a graph that is about to be made.
    @MainActor func makeTap(offline: Bool) -> Tap {
        gate.pointee.register()
        return Tap(gate.pointee.registration, UInt(bitPattern: gate), offline: offline)
    }

    /// Runs measure what `tap` hears from now on. A callback of another tap
    /// that is on its way finds the gate closed to it.
    @MainActor func use(_ tap: Tap, channels: Int) {
        stop()
        registration = tap.registration
        render.pointee.ring.withLock { $0.tapChannels = channels }
    }

    private static let notify: AURenderCallback = { refcon, flags, stamp, bus, frames, data in
        receive(refcon, flags, stamp, bus, frames, data, offline: false)
    }

    /// The manual clock renders synchronously on the main thread. Only
    /// that path can wait for the worker to release the ring.
    private static let offlineNotify: AURenderCallback = { refcon, flags, stamp, bus, frames, data in
        receive(refcon, flags, stamp, bus, frames, data, offline: true)
    }

    @inline(__always)
    private static func receive(
        _ refcon: UnsafeMutableRawPointer, _ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        _ stamp: UnsafePointer<AudioTimeStamp>, _ bus: UInt32, _ frames: UInt32,
        _ data: UnsafeMutablePointer<AudioBufferList>?, offline: Bool
    ) -> OSStatus {
        #if HOST_TEST
        beforeEntry.withLock { $0.take() }?()
        #endif
        let registration = Int(bitPattern: refcon) & (RenderGate.alignment - 1)
        let gate = (refcon - registration).assumingMemoryBound(to: RenderGate.self)
        gate.pointee.callbacks.wrappingAdd(1, ordering: .sequentiallyConsistent)
        defer { gate.pointee.callbacks.wrappingSubtract(1, ordering: .releasing) }
        guard gate.pointee.open.load(ordering: .sequentiallyConsistent) == registration, let state = gate.pointee.state else { return 0 }
        let action = flags.pointee.rawValue
        let time = stamp.pointee.mFlags.rawValue
        guard action & AudioUnitRenderActionFlags.unitRenderAction_PostRender.rawValue != 0,
              action & AudioUnitRenderActionFlags.unitRenderAction_PostRenderError.rawValue == 0,
              bus == 0, let data, time & AudioTimeStampFlags.sampleTimeValid.rawValue != 0 else { return 0 }
        let at = Int64(stamp.pointee.mSampleTime)
        let host = time & AudioTimeStampFlags.hostTimeValid.rawValue != 0 ? stamp.pointee.mHostTime : 0
        queue(state, data, frames: Int(frames), at: at, host: host, offline: offline)
        return 0
    }

    /// Copy the buffer, then wake the run with the lock released. The run is
    /// held only within this call, which `callbacks` covers.
    @inline(__always)
    private static func queue(
        _ state: UnsafeMutablePointer<RenderState>, _ data: UnsafeMutablePointer<AudioBufferList>,
        frames: Int, at: Int64, host: UInt64, offline: Bool
    ) {
        let copied: Run?? = offline
            ? .some(state.pointee.ring.withLock { $0.copy(data, frames: frames, at: at, host: host) })
            : state.pointee.ring.withLockIfAvailable { $0.copy(data, frames: frames, at: at, host: host) }
        guard let sleeper = copied else {
            state.pointee.busy.wrappingAdd(1, ordering: .relaxed)
            return
        }
        sleeper?.wake.signal()
    }

    #if HOST_TEST
    var renderingForTest: Bool { gate.pointee.callbacks.load(ordering: .acquiring) > 0 }
    var enabledForTest: Bool { gate.pointee.open.load(ordering: .acquiring) != 0 }
    @MainActor var contextForTest: UInt { UInt(bitPattern: context) }
    var gateForTest: UInt { UInt(bitPattern: gate) }
    static func isUnusedForTest(gate: UInt) -> Bool { RenderGate.isUnused(gate) }

    /// Runs once, in the next callback, before it touches its context.
    private static let beforeEntry = Mutex<(@Sendable () -> Void)?>(nil)
    static func holdEntryForTest(_ body: @escaping @Sendable () -> Void) { beforeEntry.withLock { $0 = body } }

    /// Exercise the actual callbacks with a synthetic buffer and no device.
    @MainActor func renderForTest(_ samples: [Float], at: Int64, offline: Bool, host: UInt64 = 42, frames: Int? = nil) {
        Self.renderForTest(samples, at: at, offline: offline, host: host, frames: frames, context: contextForTest)
    }

    /// Without the analysis, which can go while the callback runs.
    static func renderForTest(_ samples: [Float], at: Int64, offline: Bool, host: UInt64 = 42, frames: Int? = nil, context: UInt) {
        guard let refcon = UnsafeMutableRawPointer(bitPattern: context) else { return }
        var stamp = AudioTimeStamp()
        stamp.mFlags = [.sampleTimeValid, .hostTimeValid]
        stamp.mSampleTime = Double(at)
        stamp.mHostTime = host
        var flags: AudioUnitRenderActionFlags = .unitRenderAction_PostRender
        samples.withUnsafeBytes { bytes in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress))
            var data = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
            let callback = offline ? Self.offlineNotify : Self.notify
            _ = callback(refcon, &flags, &stamp, 0, UInt32(frames ?? samples.count), &data)
        }
    }

    /// The runs of this analysis that are not freed yet.
    final class LiveRuns: Sendable { let count = Atomic<Int>(0) }
    var runsForTest: Int { liveRunsForTest.count.load(ordering: .relaxed) }

    /// After a run took a chunk, or measured a window and before it publishes it.
    enum HoldPoint: Sendable { case taken, measured }
    /// Run `body` on the run's thread each time it reaches `point`.
    func holdForTest(at point: HoldPoint, _ body: @escaping @Sendable () -> Void) { shared.hold.withLock { $0 = (point, body) } }
    func releaseHoldForTest() { shared.hold.withLock { $0 = nil } }

    func withRenderLockForTest(_ body: () -> Void) {
        render.pointee.ring.withLock { _ in body() }
    }
    #endif

    // MARK: The worker's side

    /// What a run's thread does. Only that thread touches the run's buffers.
    private struct AudioWorker {
        let shared: Shared
        let run: Run

        init(_ shared: Shared, _ run: Run) {
            self.shared = shared
            self.run = run
        }

        private enum Read: Sendable { case ended, idle, chunk(Slot) }

        func work() {
            while true {
                switch next() {
                case .ended:
                    return
                case .idle:
                    run.wake.wait()
                    shared.wakes.wrappingAdd(1, ordering: .relaxed)
                case .chunk(let slot):
                    #if HOST_TEST
                    shared.reached(.taken)
                    #endif
                    shared.findClicks(in: run)
                    measure(slot)
                    finish()
                }
            }
        }

        private func next() -> Read {
            shared.render.pointee.ring.withLock { ring in
                guard ring.run === run else { return .ended }
                guard !ring.stalled, ring.count > 0 else {
                    ring.waiting = true
                    return .idle
                }
                let slot = ring.slots[ring.head]
                for c in 0..<slot.channels {
                    let source = ring.slotData + (ring.head * maxChannels + c) * slotFrames
                    (run.input + c * slotFrames).update(from: source, count: slot.frames)
                }
                ring.head = (ring.head + 1) % slotCount
                ring.count -= 1
                ring.consumed += 1
                ring.inFlight = true
                run.unsearched = slot
                return .chunk(slot)
            }
        }

        private func finish() {
            let awaited = shared.render.pointee.ring.withLock { ring -> Bool in
                guard ring.run === run else { return false }
                ring.inFlight = false
                defer { ring.awaited = false }
                return ring.awaited
            }
            if awaited { shared.progress.signal() }
        }

        /// Append a chunk to the rolling window and measure every full window,
        /// one hop apart. A chunk that does not continue the last one (a new
        /// generation, a resume after a pause, a dropped chunk) starts again.
        private func measure(_ s: Slot) {
            if s.generation != run.generation || s.start != run.start + Int64(run.frames) || s.channels != run.channels || s.rate != run.rate {
                run.generation = s.generation
                run.start = s.start
                run.frames = 0
                run.channels = s.channels
                run.rate = s.rate
            }
            for c in 0..<s.channels {
                (run.fifo + c * run.capacity + run.frames).update(from: run.input + c * AudioAnalysis.slotFrames, count: s.frames)
            }
            run.frames += s.frames
            var at = 0
            while run.frames - at >= AudioAnalysis.window {
                snapshot(offset: at)
                at += AudioAnalysis.hop
            }
            if at > 0 {
                for c in 0..<run.channels {
                    let base = run.fifo + c * run.capacity
                    base.update(from: base + at, count: run.frames - at)
                }
                run.frames -= at
                run.start += Int64(at)
            }
        }

        private func spectrum(offset: Int, channels: Int) -> (Float, Float, [Float], [Float]) {
            let n = AudioAnalysis.window, half = n / 2
            var meanSquare: Float = 0, peak: Float = 0
            var bins = [Float](repeating: 0, count: half)
            var mono = [Float](repeating: 0, count: n)
            for c in 0..<channels {
                let x = run.fifo + c * run.capacity + offset
                var ms: Float = 0, mx: Float = 0
                vDSP_measqv(x, 1, &ms, vDSP_Length(n))
                vDSP_maxmgv(x, 1, &mx, vDSP_Length(n))
                meanSquare += ms / Float(channels)
                peak = max(peak, mx)
                mono.withUnsafeMutableBufferPointer { m in vDSP_vadd(m.baseAddress!, 1, x, 1, m.baseAddress!, 1, vDSP_Length(n)) }
                // Hann window, then a real FFT of 2048 points.
                vDSP_vmul(x, 1, shared.hann, 1, run.scratch, 1, vDSP_Length(n))
                var split = DSPSplitComplex(realp: run.real, imagp: run.imag)
                run.scratch.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                vDSP_fft_zrip(shared.fft, &split, 1, AudioAnalysis.log2n, FFTDirection(kFFTDirection_Forward))
                // Bin 0 packs DC (real) with Nyquist (imaginary): keep DC only.
                run.imag[0] = 0
                vDSP_zvmags(&split, 1, run.power, 1, vDSP_Length(half))
                // Channel powers are added, so opposite-phase stereo registers.
                bins.withUnsafeMutableBufferPointer { b in vDSP_vadd(b.baseAddress!, 1, run.power, 1, b.baseAddress!, 1, vDSP_Length(half)) }
            }
            return (meanSquare, peak, mono, bins)
        }

        /// `bins` holds the sum of the channels' powers. The norm makes it a mean.
        private func bandLevels(_ bins: [Float], channels: Int) -> [Float] {
            let n = AudioAnalysis.window, half = n / 2
            // vDSP_fft_zrip's output is twice the DFT's, and a Hann-windowed sine
            // of amplitude A has a one-sided energy of 3 A² N² / 32 in the DFT:
            // a full-scale sine's energy reads 1 (0 dB).
            let norm = Float(3 * n * n) / 8 * Float(channels)
            let rate = run.rate
            let width = rate / Double(n)
            var bands = [Float](repeating: 0, count: AudioAnalysis.bandCount)
            for b in 0..<AudioAnalysis.bandCount {
                let lo = AudioAnalysis.bandEdges[b], hi = min(AudioAnalysis.bandEdges[b + 1], rate / 2)
                var sum: Double = 0
                if hi > lo {
                    // A bin spans ±half a bin around its frequency; a band takes
                    // the share of each bin its range overlaps, so a band
                    // narrower than a bin still reads the energy there.
                    let first = max(1, Int((lo / width - 0.5).rounded(.down))), last = min(half - 1, Int((hi / width + 0.5).rounded(.up)))
                    if first <= last {
                        for k in first...last {
                            let a = (Double(k) - 0.5) * width, z = (Double(k) + 0.5) * width
                            let overlap = max(0, min(z, hi) - max(a, lo)) / width
                            sum += Double(bins[k]) * overlap
                        }
                    }
                }
                bands[b] = AudioAnalysis.db(Float(sum) / norm, power: true)
            }
            return bands
        }

        private func waveform(_ mono: [Float], channels: Int) -> ([Float], [Float], [Float]) {
            let n = AudioAnalysis.window
            var lows = [Float](repeating: 0, count: AudioAnalysis.envelopePoints), highs = lows
            let per = n / AudioAnalysis.envelopePoints
            let scale = 1 / Float(channels)
            for p in 0..<AudioAnalysis.envelopePoints {
                var lo: Float = .greatestFiniteMagnitude, hi: Float = -.greatestFiniteMagnitude
                for i in (p * per)..<((p + 1) * per) { let v = mono[i] * scale; lo = min(lo, v); hi = max(hi, v) }
                lows[p] = lo; highs[p] = hi
            }
            let step = n / AudioAnalysis.waveformPoints
            var wave = [Float](repeating: 0, count: AudioAnalysis.waveformPoints)
            for p in 0..<AudioAnalysis.waveformPoints {
                var sum: Float = 0
                for i in (p * step)..<((p + 1) * step) { sum += mono[i] }
                wave[p] = sum * scale / Float(step)
            }
            return (lows, highs, wave)
        }

        private func channelWaveforms(offset: Int, channels: Int) -> [[Float]] {
            let step = AudioAnalysis.window / AudioAnalysis.waveformPoints
            // Each of the first two channels alone, at the same rate.
            var sides: [[Float]] = []
            for c in 0..<min(channels, 2) {
                let x = run.fifo + c * run.capacity + offset
                var side = [Float](repeating: 0, count: AudioAnalysis.waveformPoints)
                for p in 0..<AudioAnalysis.waveformPoints {
                    var sum: Float = 0
                    for i in (p * step)..<((p + 1) * step) { sum += x[i] }
                    side[p] = sum / Float(step)
                }
                sides.append(side)
            }
            return sides
        }

        private func snapshot(offset: Int) {
            let n = AudioAnalysis.window, rate = run.rate
            let channels = max(run.channels, 1)
            let (meanSquare, peak, mono, bins) = spectrum(offset: offset, channels: channels)
            let bands = bandLevels(bins, channels: channels)
            let (lows, highs, wave) = waveform(mono, channels: channels)
            let sides = channelWaveforms(offset: offset, channels: channels)
            #if HOST_TEST
            shared.reached(.measured)
            #endif
            let centre = run.start + Int64(offset + n / 2)
            shared.history.withLock { view in
                guard view.run == run.id, view.generation == run.generation else { return }
                view.seq += 1
                var snap = AudioSnapshot(generation: run.generation, seq: view.seq, centreFrame: centre, sampleRate: rate, rmsDb: AudioAnalysis.db(meanSquare, power: true), peakDb: AudioAnalysis.db(peak, power: false), bandsDb: bands, envelopeMin: lows, envelopeMax: highs, waveform: wave)
                snap.left = sides.first ?? wave
                snap.right = sides.count > 1 ? sides[1] : snap.left
                if view.snapshots.count >= AudioAnalysis.historyBound { view.snapshots.removeFirst() }
                view.snapshots.append(snap)
            }
        }
    }

    /// A power or an amplitude in dB, never below -120.
    static func db(_ v: Float, power: Bool) -> Float {
        guard v.isFinite, v > 0 else { return -120 }
        return max(-120, (power ? 10 : 20) * log10(v))
    }

    /// The band (0–23) holding `hz`, if any.
    static func band(of hz: Double) -> Int? { (0..<bandCount).first { bandEdges[$0] <= hz && hz < bandEdges[$0 + 1] } }
}
