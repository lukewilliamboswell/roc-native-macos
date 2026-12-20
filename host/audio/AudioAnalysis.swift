// Live measurements of a playback session's signal: a tap after the EQ and
// before the output volume, copied into preallocated storage, analysed with
// Accelerate on a native worker thread, published as a bounded history of
// timestamped snapshots (docs/architecture-media.adoc, "Audio").

import Foundation
import Accelerate
import AudioToolbox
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

/// Only the main actor starts or joins the single analysis thread. It owns
/// the tap registration. The thread alone uses the FFT and scratch buffers,
/// and shares the ring, snapshots and click marks through separate mutexes.
/// The render callback receives only a stable pointer to RenderState.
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

    struct TimedClick: Sendable {
        let host: UInt64
        let offset: Int64
        let rate: Double
        let latency: Double
    }

    private struct RenderState: ~Copyable {
        let ring = Mutex(Ring())
        let busy = Atomic<Int64>(0)
        let enabled = Atomic<Bool>(false)
        let callbacks = Atomic<Int>(0)
    }

    /// Only value fields and raw, preallocated storage are reachable from
    /// the tap. Neither the history nor a reference to the owner lives here.
    /// Each pointer is owned by this noncopyable ring. No reference to
    /// its storage leaves the locked section, including during teardown.
    private struct Ring: ~Copyable, @unchecked Sendable {
        var anchor = AudioAnchor()
        var head = 0, count = 0
        var stalled = false, running = false, exited = true, inFlight = false
        var attached = false, tapChannels = 1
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

        mutating func copy(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, at: Int64, host: UInt64) {
            chunkFrames = frames
            tappedTo = max(tappedTo, at + Int64(frames))
            tapped += 1
            stamps[stampNext] = RenderStamp(node: at, host: host, frames: Int32(frames))
            stampNext = (stampNext + 1) % AudioAnalysis.stampCount
            stampFill = min(stampFill + 1, AudioAnalysis.stampCount)
            guard running, anchor.playing, frames > 0 else { return }
            // The source frame of the buffer's first sample, and what of it was
            // rendered before the player started.
            let first = anchor.startSource + (at - anchor.startNode)
            let skip = Int(max(0, min(Int64(frames), anchor.startNode - at)))
            guard skip < frames else { return }
            // The list's buffers follow its count, at the buffers' alignment (8),
            // read directly: the CoreAudio overlay's buffer-list wrapper would
            // need symbols the catalog does not own.
            let lists = Int(list.pointee.mNumberBuffers)
            let buffers = (UnsafeMutableRawPointer(list) + MemoryLayout<AudioBuffer>.alignment).assumingMemoryBound(to: AudioBuffer.self)
            // Deinterleaved: one buffer a channel (AVAudioEngine's standard
            // format). An interleaved buffer is read at its stride.
            guard lists > 0 else { return }
            let interleaved = lists == 1 && buffers[0].mNumberChannels > 1
            let stride = interleaved ? Int(buffers[0].mNumberChannels) : 1
            let channels = min(interleaved ? stride : lists, tapChannels, AudioAnalysis.maxChannels)
            guard channels > 0 else { return }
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
                    guard let raw = buffers[interleaved ? 0 : c].mData else { to.update(repeating: 0, count: n); continue }
                    let from = raw.assumingMemoryBound(to: Float.self)
                    if interleaved {
                        for i in 0..<n { to[i] = from[(offset + i) * stride + c] }
                    } else {
                        to.update(from: from + offset, count: n)
                    }
                }
                offset += n
            }
        }
    }

    private let render: UnsafeMutablePointer<RenderState>
    private struct History: Sendable {
        var generation: UInt64 = 0
        var seq: UInt64 = 0
        var snapshots: [AudioSnapshot] = []
    }
    private let history = Mutex(History())
    private struct Clicks: Sendable {
        var mark: UInt64 = 0
        var frames: [Int64] = []
        var pending: [TimedClick] = []
    }
    private let clicks = Mutex(Clicks())

    // MARK: The worker's own

    @MainActor private var worker: Thread?
    @MainActor private var registration: (AudioUnit, AURenderCallback)?
    private let fifoInput: UnsafeMutablePointer<Float>
    private let fft: FFTSetup
    private let hann: UnsafeMutablePointer<Float>
    private let fifo: UnsafeMutablePointer<Float>
    private var fifoFrames = 0, fifoStart: Int64 = 0, fifoGeneration: UInt64 = .max, fifoChannels = 0, fifoRate: Double = 0
    private let scratch: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>, imag: UnsafeMutablePointer<Float>
    private let power: UnsafeMutablePointer<Float>
    private let fifoCapacity = AudioAnalysis.window + AudioAnalysis.slotFrames

    private static func allocate(_ count: Int) -> UnsafeMutablePointer<Float> {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
        p.initialize(repeating: 0, count: count)
        return p
    }

    @MainActor init() {
        render = .allocate(capacity: 1)
        render.initialize(to: RenderState())
        fifoInput = Self.allocate(Self.slotFrames * Self.maxChannels)
        guard let setup = vDSP_create_fftsetup(AudioAnalysis.log2n, FFTRadix(kFFTRadix2)) else { fatal("audio analysis: cannot create the FFT setup") }
        fft = setup
        hann = Self.allocate(AudioAnalysis.window)
        vDSP_hann_window(hann, vDSP_Length(AudioAnalysis.window), Int32(vDSP_HANN_DENORM))
        fifo = Self.allocate((AudioAnalysis.window + AudioAnalysis.slotFrames) * AudioAnalysis.maxChannels)
        scratch = Self.allocate(AudioAnalysis.window)
        real = Self.allocate(AudioAnalysis.window / 2)
        imag = Self.allocate(AudioAnalysis.window / 2)
        power = Self.allocate(AudioAnalysis.window / 2)
    }

    deinit {
        precondition(render.pointee.ring.withLock { !$0.attached && $0.exited })
        render.deinitialize(count: 1)
        render.deallocate()
        vDSP_destroy_fftsetup(fft)
        fifoInput.deinitialize(count: Self.slotFrames * Self.maxChannels)
        fifoInput.deallocate()
        fifo.deinitialize(count: fifoCapacity * Self.maxChannels)
        fifo.deallocate()
        hann.deinitialize(count: Self.window)
        hann.deallocate()
        scratch.deinitialize(count: Self.window)
        scratch.deallocate()
        real.deinitialize(count: Self.window / 2)
        real.deallocate()
        imag.deinitialize(count: Self.window / 2)
        imag.deallocate()
        power.deinitialize(count: Self.window / 2)
        power.deallocate()
    }

    // MARK: The main thread's side

    /// Start the worker (the first consumer arrived).
    @MainActor func start() {
        guard worker == nil else { return }
        render.pointee.ring.withLock { ring in
            ring.running = true
            ring.exited = false
        }
        let thread = Thread { self.work() }
        thread.name = "roc-native-macos.audio-analysis"
        thread.qualityOfService = .userInitiated
        worker = thread
        thread.start()
        render.pointee.enabled.store(true, ordering: .releasing)
    }

    /// A worker never waits on the main actor. Let it finish the last
    /// window before resetting or freeing its private buffers.
    @MainActor func stop() {
        guard worker != nil else { return }
        // The graph can keep playing with no consumers. Leave its original
        // notification and context in place, inert until the next start.
        render.pointee.enabled.store(false, ordering: .releasing)
        render.pointee.ring.withLock { ring in
            ring.running = false
            ring.head = 0
            ring.count = 0
        }
        while !render.pointee.ring.withLock({ $0.exited }) {
            Thread.sleep(forTimeInterval: 0.001)
        }
        worker = nil
        fifoGeneration = .max
        history.withLock { $0.snapshots.removeAll(keepingCapacity: true) }
    }

    var isRunning: Bool { render.pointee.ring.withLock { $0.running } }

    /// Change the generation for readers first. An old window the worker
    /// is still computing can no longer repopulate the cleared history.
    func setAnchor(_ a: AudioAnchor) {
        history.withLock { view in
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
    func setStalled(_ on: Bool) { render.pointee.ring.withLock { $0.stalled = on } }
    var isStalled: Bool { render.pointee.ring.withLock { $0.stalled } }
    func snapshots() -> [AudioSnapshot] { history.withLock { $0.snapshots } }
    func latest() -> AudioSnapshot? { history.withLock { $0.snapshots.last } }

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

    /// Resetting the mark also invalidates any in-progress detection.
    func markOnsets() {
        clicks.withLock {
            $0.mark &+= 1
            $0.frames.removeAll(keepingCapacity: true)
        }
    }

    func clickOnsets() -> [Int64] { clicks.withLock { $0.frames } }

    @MainActor func captureClicks(latency: Double?) {
        render.pointee.ring.withLock { $0.captureLatency = latency }
    }

    @MainActor func takeTimedClicks() -> [TimedClick] {
        clicks.withLock { state in
            let pending = state.pending
            state.pending = []
            return pending
        }
    }

    var drained: Bool { render.pointee.ring.withLock { $0.count == 0 && !$0.inFlight } }

    // MARK: The render thread's side: copy and return, never wait

    /// The measuring tap: a render notification on the EQ's audio unit
    /// (`AudioUnitAddRenderNotify`), so every render cycle's buffer arrives
    /// as soon as it is rendered, after the EQ and before the main mixer's
    /// volume. AVAudioEngine's `installTap` delivers 100 ms at a time
    /// whatever buffer size is asked for, so its newest data is up to a
    /// chunk old. False if the unit refused it.
    @MainActor func attach(to unit: AudioUnit, channels: Int) -> Bool {
        if let (current, _) = registration { return current == unit }
        render.pointee.ring.withLock { $0.tapChannels = channels }
        let callback = offline ? Self.offlineNotify : Self.notify
        guard AudioUnitAddRenderNotify(unit, callback, render) == 0 else { return false }
        registration = (unit, callback)
        render.pointee.ring.withLock { $0.attached = true }
        return true
    }

    /// The engine owns the render barrier. Even a selected callback
    /// that has yet to touch its context must finish before removal.
    @MainActor func stopGraph(_ stopEngine: () -> Void) {
        stop()
        stopEngine()
        guard let (unit, callback) = registration else { return }
        guard AudioUnitRemoveRenderNotify(unit, callback, render) == 0 else {
            fatal("audio: could not remove the measuring tap from the EQ's audio unit")
        }
        // The graph is stopped. Drain any last reader on the control side.
        while render.pointee.callbacks.load(ordering: .acquiring) != 0 {
            Thread.sleep(forTimeInterval: 0.001)
        }
        registration = nil
        render.pointee.ring.withLock { $0.attached = false }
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
        let state = refcon.assumingMemoryBound(to: RenderState.self)
        guard state.pointee.enabled.load(ordering: .acquiring) else { return 0 }
        state.pointee.callbacks.wrappingAdd(1, ordering: .acquiringAndReleasing)
        defer { state.pointee.callbacks.wrappingSubtract(1, ordering: .releasing) }
        let action = flags.pointee.rawValue
        let time = stamp.pointee.mFlags.rawValue
        guard action & AudioUnitRenderActionFlags.unitRenderAction_PostRender.rawValue != 0,
              action & AudioUnitRenderActionFlags.unitRenderAction_PostRenderError.rawValue == 0,
              bus == 0, let data, time & AudioTimeStampFlags.sampleTimeValid.rawValue != 0 else { return 0 }
        let at = Int64(stamp.pointee.mSampleTime)
        let host = time & AudioTimeStampFlags.hostTimeValid.rawValue != 0 ? stamp.pointee.mHostTime : 0
        if offline {
            state.pointee.ring.withLock { $0.copy(data, frames: Int(frames), at: at, host: host) }
        } else {
            let copied: Void? = state.pointee.ring.withLockIfAvailable {
                $0.copy(data, frames: Int(frames), at: at, host: host)
            }
            if copied == nil { state.pointee.busy.wrappingAdd(1, ordering: .relaxed) }
        }
        return 0
    }

    #if HOST_TEST
    var renderingForTest: Bool { render.pointee.callbacks.load(ordering: .acquiring) > 0 }
    var enabledForTest: Bool { render.pointee.enabled.load(ordering: .acquiring) }

    /// Exercise the actual callbacks with a synthetic buffer and no device.
    func renderForTest(_ samples: [Float], at: Int64, offline: Bool, host: UInt64 = 42) {
        var stamp = AudioTimeStamp()
        stamp.mFlags = [.sampleTimeValid, .hostTimeValid]
        stamp.mSampleTime = Double(at)
        stamp.mHostTime = host
        var flags: AudioUnitRenderActionFlags = .unitRenderAction_PostRender
        samples.withUnsafeBytes { bytes in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: UnsafeMutableRawPointer(mutating: bytes.baseAddress))
            var data = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
            let callback = offline ? Self.offlineNotify : Self.notify
            _ = callback(render, &flags, &stamp, 0, UInt32(samples.count), &data)
        }
    }

    func withRenderLockForTest(_ body: () -> Void) {
        render.pointee.ring.withLock { _ in body() }
    }
    #endif

    // MARK: The worker

    private enum Read: Sendable { case stopped, idle, chunk(Slot) }

    private func work() {
        while true {
            let next = render.pointee.ring.withLock { ring -> Read in
                if !ring.running { ring.exited = true; return .stopped }
                guard !ring.stalled, ring.count > 0 else { return .idle }
                let slot = ring.slots[ring.head]
                for c in 0..<slot.channels {
                    let source = ring.slotData + (ring.head * Self.maxChannels + c) * Self.slotFrames
                    (fifoInput + c * Self.slotFrames).update(from: source, count: slot.frames)
                }
                ring.head = (ring.head + 1) % Self.slotCount
                ring.count -= 1
                ring.consumed += 1
                ring.inFlight = true
                return .chunk(slot)
            }
            switch next {
            case .stopped:
                return
            case .idle:
                Thread.sleep(forTimeInterval: 0.001)
            case .chunk(let slot):
                measure(slot)
                render.pointee.ring.withLock { $0.inFlight = false }
            }
        }
    }

    /// Append a chunk to the rolling window and measure every full window,
    /// one hop apart. A chunk that does not continue the last one (a new
    /// generation, a resume after a pause, a dropped chunk) starts again.
    private func measure(_ s: Slot) {
        if s.generation != fifoGeneration || s.start != fifoStart + Int64(fifoFrames) || s.channels != fifoChannels || s.rate != fifoRate {
            fifoGeneration = s.generation
            fifoStart = s.start
            fifoFrames = 0
            fifoChannels = s.channels
            fifoRate = s.rate
        }
        for c in 0..<s.channels {
            (fifo + c * fifoCapacity + fifoFrames).update(from: fifoInput + c * AudioAnalysis.slotFrames, count: s.frames)
        }
        findClicks(s)
        fifoFrames += s.frames
        var at = 0
        while fifoFrames - at >= AudioAnalysis.window {
            snapshot(offset: at)
            at += AudioAnalysis.hop
        }
        if at > 0 {
            for c in 0..<fifoChannels {
                let base = fifo + c * fifoCapacity
                base.update(from: base + at, count: fifoFrames - at)
            }
            fifoFrames -= at
            fifoStart += Int64(at)
        }
    }

    /// The worker's quiet run, in frames, for `findClicks`.
    private var quiet = 0

    /// A click starts where the first channel goes over 0.3 after at least
    /// 50 ms under 0.02 (AVTiming.swift's fixture: 5 ms bursts, 500 ms apart).
    private func findClicks(_ s: Slot) {
        let mark = clicks.withLock { $0.mark }
        guard mark != 0 else { return }
        let x = fifoInput
        let needed = Int(s.rate * 0.05)
        var found: [Int64] = []
        for i in 0..<s.frames {
            let v = abs(x[i])
            if v > 0.3, quiet >= needed { found.append(s.start + Int64(i)) }
            quiet = v < 0.02 ? quiet + 1 : 0
        }
        guard !found.isEmpty else { return }
        clicks.withLock { state in
            if state.mark == mark {
                state.frames.append(contentsOf: found.prefix(4096 - state.frames.count))
            }
            if s.captureHost != 0 {
                for frame in found {
                    let offset = s.bufferOffset + (frame - s.start)
                    state.pending.append(TimedClick(host: s.captureHost, offset: offset, rate: s.rate, latency: s.captureLatency))
                }
            }
        }
    }

    private func spectrum(offset: Int, channels: Int) -> (Float, Float, [Float], [Float]) {
        let n = AudioAnalysis.window, half = n / 2
        var meanSquare: Float = 0, peak: Float = 0
        var bins = [Float](repeating: 0, count: half)
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<channels {
            let x = fifo + c * fifoCapacity + offset
            var ms: Float = 0, mx: Float = 0
            vDSP_measqv(x, 1, &ms, vDSP_Length(n))
            vDSP_maxmgv(x, 1, &mx, vDSP_Length(n))
            meanSquare += ms / Float(channels)
            peak = max(peak, mx)
            mono.withUnsafeMutableBufferPointer { m in vDSP_vadd(m.baseAddress!, 1, x, 1, m.baseAddress!, 1, vDSP_Length(n)) }
            // Hann window, then a real FFT of 2048 points.
            vDSP_vmul(x, 1, hann, 1, scratch, 1, vDSP_Length(n))
            var split = DSPSplitComplex(realp: real, imagp: imag)
            scratch.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
            vDSP_fft_zrip(fft, &split, 1, AudioAnalysis.log2n, FFTDirection(kFFTDirection_Forward))
            // Bin 0 packs DC (real) with Nyquist (imaginary): keep DC only.
            imag[0] = 0
            vDSP_zvmags(&split, 1, power, 1, vDSP_Length(half))
            // Channel powers are averaged, so opposite-phase stereo registers.
            bins.withUnsafeMutableBufferPointer { bins in
                Self.accumulate(power, into: bins.baseAddress!, channels: Float(channels))
            }
        }
        return (meanSquare, peak, mono, bins)
    }

    // With the class fields and array mutation in the same loop the
    // pinned optimizer sometimes adds an alias check and sometimes
    // does not. Give it the same pair of raw buffers on every build.
    @inline(never) private static func accumulate(_ power: UnsafePointer<Float>, into bins: UnsafeMutablePointer<Float>, channels: Float) {
        for k in 0..<(window / 2) { bins[k] += power[k] / channels }
    }

    private func bandLevels(_ bins: [Float]) -> [Float] {
        let n = AudioAnalysis.window, half = n / 2
        // vDSP_fft_zrip's output is twice the DFT's, and a Hann-windowed sine
        // of amplitude A has a one-sided energy of 3 A² N² / 32 in the DFT:
        // a full-scale sine's energy reads 1 (0 dB).
        let norm = Float(3 * n * n) / 8
        let rate = fifoRate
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
            let x = fifo + c * fifoCapacity + offset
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
        let n = AudioAnalysis.window, rate = fifoRate
        let channels = max(fifoChannels, 1)
        let (meanSquare, peak, mono, bins) = spectrum(offset: offset, channels: channels)
        let bands = bandLevels(bins)
        let (lows, highs, wave) = waveform(mono, channels: channels)
        let sides = channelWaveforms(offset: offset, channels: channels)
        let centre = fifoStart + Int64(offset + n / 2)
        history.withLock { view in
            guard view.generation == fifoGeneration else { return }
            view.seq += 1
            var snap = AudioSnapshot(generation: fifoGeneration, seq: view.seq, centreFrame: centre, sampleRate: rate, rmsDb: AudioAnalysis.db(meanSquare, power: true), peakDb: AudioAnalysis.db(peak, power: false), bandsDb: bands, envelopeMin: lows, envelopeMax: highs, waveform: wave)
            snap.left = sides.first ?? wave
            snap.right = sides.count > 1 ? sides[1] : snap.left
            if view.snapshots.count >= Self.historyBound { view.snapshots.removeFirst() }
            view.snapshots.append(snap)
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
