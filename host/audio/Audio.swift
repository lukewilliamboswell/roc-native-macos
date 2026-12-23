// The playback session behind `Audio` (platform/Audio.roc): one local file
// played through AVAudioEngine (player → EQ → main mixer → output), with a
// transport, a 10-band EQ and opt-in measurements (AudioAnalysis.swift),
// served as one command and three subscriptions. docs/architecture-media.adoc, "Audio".

import AVFAudio
import AppKit
import CoreAudio
import HostCore
import HostDrawing
import HostObserve
import RocHost

private enum AudioFailure: UInt8, Sendable {
    case unsupported, corrupt, output
}

/// The transport's state, as `Audio.State` names it.
enum AudioState: String {
    case idle = "Idle", loading = "Loading", stopped = "Stopped", playing = "Playing", paused = "Paused", ended = "Ended"
}

@_cdecl("roc_grant_register_audio")
nonisolated func rocGrantRegisterAudio() -> UInt8 {
    Grants.register(.audio, teardownOrder: 4, AudioService.init)
}

@MainActor
final class AudioService: ServiceHandler, TimingAudio {
    private let context: ServiceContext

    // MARK: Settings

    /// The EQ's band centres in Hz (an ISO octave graphic EQ).
    nonisolated static let centres: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    /// Each band's width, in octaves.
    nonisolated static let bandwidth: Float = 1
    /// Band gains are clamped to ±12 dB, the preamp to -24…+12 dB, and the
    /// volume to 0…1. A value that is not a number leaves the setting as it was.
    static let gainRange: ClosedRange<Float> = -12...12
    static let preampRange: ClosedRange<Float> = -24...12
    /// A band whose centre is above this share of the source's sample rate
    /// is bypassed (it keeps its gain, reported, for a later source).
    static let usableShare: Float = 0.45
    /// The manual clock's output format, for `audio:manual`.
    nonisolated static let manualRate: Double = 48000
    nonisolated static let manualChunk: AVAudioFrameCount = 1024

    // MARK: State (main thread only)

    /// `audio:manual`: render offline, advanced only by `audio:render`.
    var manual = false {
        didSet {
            analysis.offline = manual
            refreshClickCapture()
            rescheduleFeeds()
        }
    }
    private var graph: PlaybackGraph?
    private var outputWatch: NSObjectProtocol?
    /// The graph that is being started for the current load.
    private(set) var starting: GraphStart?
    private var file: AVAudioFile?
    /// Opens the file of the current load, until it is open.
    private var opening: FileJob?
    private var loadingRequest: Pending.Request?
    /// The same load or start, for a spec's `render`, which waits for nothing
    /// else of the page.
    let loads = Pending()
    /// What the app asked of the transport while a source loads. Each runs,
    /// in this order, once the source is ready.
    private var waiting: [Transport] = []
    /// The session's own copy of the file's entry: the backing stays
    /// reachable while it is scheduled, whatever Roc does with the handle.
    private var entry: FileEntry?
    private(set) var track: UInt64 = 0
    /// Every load, seek, stop and restart is a new generation; a completion
    /// or a measurement of an older one is dropped.
    private(set) var generation: UInt64 = 0
    private(set) var state: AudioState = .idle
    /// Where playback stands when it is not playing, in source frames.
    private var cursor: Int64 = 0
    /// The frame the current schedule starts at.
    private var segmentStart: Int64 = 0
    private var endedGeneration: UInt64 = .max
    private(set) var volume: Float = 1
    private(set) var gains = [Float](repeating: 0, count: AudioService.centres.count)
    private(set) var preamp: Float = 0
    private(set) var bypass = false

    // Subscriptions keep their own pending data. Cancellation drops it.
    private final class Feed {
        let id: UInt64
        let request: ServiceRequest
        let kind: UInt16
        let interval: UInt32
        var waiting: [[UInt8]] = []
        var lastSent: UInt64?
        var cancelled = false

        init(_ id: UInt64, _ request: ServiceRequest, _ kind: UInt16, _ interval: UInt32) {
            self.id = id
            self.request = request
            self.kind = kind
            self.interval = interval
        }
    }
    private var feeds: [Feed] = []
    private var scheduled = false
    let surfaceSources = SurfaceSourceGroup()
    /// The audio surface sources sampled recently: they keep the analysis on.
    var nativeLease: UInt64 = 0
    let analysis = AudioAnalysis()
    private var tapped = false
    private var capturesClicks = false
    /// The output of the last `audio:render`, channel 0, for `audio:tone`.
    private(set) var rendered: [Float] = []
    /// Ended events sent, for `audio:status`.
    private(set) var endings = 0

    init(_ context: ServiceContext) {
        self.context = context
        AVTiming.shared.audio = self
        for kind in AudioSurfaceSource.Kind.all { surfaceSources.register(AudioSurfaceSource(kind, audio: self)) }
        if AVTiming.shared.recording { markOnsets() }
    }

    /// A flat 10-band EQ of one-octave parametric bands at `centres`.
    nonisolated static func makeEq() -> AVAudioUnitEQ {
        let eq = AVAudioUnitEQ(numberOfBands: AudioService.centres.count)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = AudioService.centres[i]
            band.bandwidth = AudioService.bandwidth
            band.gain = 0
            band.bypass = false
        }
        eq.globalGain = 0
        return eq
    }

    // MARK: Commands

    let kinds: [UInt16] = [340, 341, 342, 343]
    func allowsUpdates(_ kind: UInt16) -> Bool { (341...343).contains(kind) }

    private static let commandNames = [
        "Load", "LoadAsset", "Play", "Resume", "Pause", "Stop", "Seek",
        "Volume", "Gain", "Preamp", "Bypass", "Flat", "VisualOffset", "Close",
    ]

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        defer { observation?.step(.complete) }
        guard kind == 340 else { fatal("audio: service \(Int(kind)) is not a command") }
        let op = r.u8()
        guard handles.count == (op == 0 ? 1 : 0) else { fatal("audio: command \(op) has the wrong number of file handles") }
        if Int(op) < Self.commandNames.count { context.trace("audio: \(Self.commandNames[Int(op)])") }
        switch op {
        case 0: // Load
            let t = r.u64(), start = r.u64(), length = r.u64()
            let entry = context.resolve(handles[0])
            if start != 0 || length != entry.size {
                refuse(track: t, "a byte range of a file; give the whole file")
            } else {
                load(track: t, entry: entry) { entry.currentPath() }
            }
        case 1: // LoadAsset
            let t = r.u64()
            switch Assets.lookup(r.str()) {
            case .found(let path): load(track: t, entry: nil) { path }
            case .missing(let why): refuse(track: t, why)
            }
        case 2: transport(.play)
        case 3: transport(.resume)
        case 4: transport(.pause)
        case 5: transport(.stop)
        case 6: transport(.seek(ms: r.u64()))
        case 7: // Volume
            let v = Float(bitPattern: r.u32())
            if !v.isNaN { volume = min(max(v, 0), 1) }
            graph?.engine.mainMixerNode.outputVolume = volume
            publishStatus()
        case 8: // Gain
            let b = Int(r.u8()), db = Float(bitPattern: r.u32())
            guard b < gains.count else { fatal("audio: Gain names band \(b); the EQ has bands 0 to \(gains.count - 1)") }
            if !db.isNaN { gains[b] = min(max(db, AudioService.gainRange.lowerBound), AudioService.gainRange.upperBound) }
            applyEq()
        case 9: // Preamp
            let db = Float(bitPattern: r.u32())
            if !db.isNaN { preamp = min(max(db, AudioService.preampRange.lowerBound), AudioService.preampRange.upperBound) }
            applyEq()
        case 10: // Bypass
            let flag = r.u8()
            guard flag <= 1 else { fatal("audio: Bypass needs a Bool") }
            bypass = flag == 1
            applyEq()
        case 11: // Flat
            gains = gains.map { _ in 0 }
            preamp = 0
            applyEq()
        case 12: // VisualOffset
            let ms = Double(Float(bitPattern: r.u32()))
            if !ms.isNaN { visualOffsetMs = min(max(ms, AudioService.visualOffsetRange.lowerBound), AudioService.visualOffsetRange.upperBound) }
            surfaceSources.changed()
            publishStatus()
        case 13: close()
        default: fatal("audio: unknown command \(op)")
        }
        guard r.done else { fatal("audio: command \(op) has extra operands") }
    }

    /// The EQ as set: a change takes effect at the next render and never
    /// touches the schedule, so the playhead stays where it is.
    private func applyEq() {
        setEq()
        publishStatus()
    }

    /// Give the graph's EQ the settings. A new graph gets them when it is ready.
    private func setEq() {
        guard let eq = graph?.eq else { return }
        let rate = Float(file?.processingFormat.sampleRate ?? 44100)
        for (i, band) in eq.bands.enumerated() {
            band.gain = gains[i]
            band.bypass = AudioService.centres[i] > AudioService.usableShare * rate
        }
        eq.globalGain = preamp
        eq.bypass = bypass
    }

    /// A load that cannot start: the source is let go of, as a new load
    /// does, and the app learns why it is unsupported.
    private func refuse(track t: UInt64, _ why: String) {
        letGo()
        track = t
        state = .idle
        publishStatus()
        failed(t, .unsupported, why)
    }

    /// Open the file at `path` as the new source: a file the app was given
    /// (`e`, held while it is the source), or an asset (no entry). `path`
    /// runs on the file queue. It is nil when the file has gone.
    private func load(track t: UInt64, entry e: FileEntry?, path: @escaping @Sendable () -> String?) {
        letGo()
        track = t
        state = .loading
        entry = e
        anchor()
        publishStatus()
        // Opening reads the header, off the main thread.
        guard let reads = context.fileService()?.reads else { fatal("audio needs the file service") }
        let gen = generation
        let claim = beginLoading()
        let job = FileJob()
        opening = job
        reads.add(job) { [weak self] job in
            // Whoever let go of the load has ended its claim.
            guard job.next() else { return }
            let call = InFlight.current.beginCall()
            defer { InFlight.current.endCall(call) }
            let result: (AVAudioFile?, (tag: AudioFailure, why: String))
            if let path = path() {
                guard let url = URL(string: "file://" + AudioService.percentEncoded(path)) else { fatal("audio: no file URL for \(path)") }
                do {
                    result = (try AVAudioFile(forReading: url), (.corrupt, "the file holds no audio"))
                } catch {
                    result = (nil, AudioService.openFailure(error))
                }
            } else {
                result = (nil, (.corrupt, "the file changed or was deleted after it was given to the app"))
            }
            // Behind the status that the page has yet to hear.
            MainActorFIFO.shared.post {
                guard let self, self.generation == gen, self.context.canTurn() else { return claim.finish() }
                self.opening = nil
                self.opened(result.0, result.1)
            }
        }
    }

    /// The file of the current load is open, so the page can show how long it
    /// is. It plays once a graph for its format runs.
    private func opened(_ opened: AVAudioFile?, _ failure: (tag: AudioFailure, why: String)) {
        guard let f = opened, f.length > 0 else { return loadFailed(failure.tag, failure.why) }
        file = f
        setEq()
        let format = f.processingFormat
        var bytes: [UInt8] = [0]
        Wire.putU64(&bytes, track)
        Wire.putU64(&bytes, ms(f.length))
        Wire.putU64(&bytes, UInt64(f.length))
        Wire.putU32(&bytes, UInt32(format.sampleRate))
        Wire.putU32(&bytes, format.channelCount)
        event(bytes)
        publishStatus()
        if canPlay(f) { return ready() }
        startGraph(for: f)
    }

    /// Start a graph for `f` away from the main thread: the first one loads
    /// the audio system, and each waits for the output device.
    private func startGraph(for f: AVAudioFile) {
        guard !leaving else { return }
        let gen = generation
        starting = GraphStart(format: f.processingFormat, manual: manual, tap: analysis.makeTap(offline: manual)) { [weak self] in
            guard let self, self.generation == gen, self.context.canTurn(), let result = self.starting?.take() else { return }
            self.starting = nil
            switch result {
            case .started(let graph):
                self.use(graph)
                self.ready()
            case .failed(let why): self.loadFailed(.output, why)
            }
        }
    }

    /// Play through `new` from now on. A source of another format gets an
    /// engine, a player and an EQ of its own: its node times start at zero
    /// again, and nothing the old graph scheduled or rendered can reach the
    /// new one.
    private func use(_ new: PlaybackGraph) {
        stopGraph()
        graph = new
        analysis.use(new.tap, channels: new.channels)
        let id = ObjectIdentifier(new)
        outputWatch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: new.engine, queue: nil) { @Sendable [weak self] _ in
            // On a queue of the engine's, which must not tear it down.
            MainActorFIFO.shared.post { [weak self] in
                guard let self, self.context.canTurn(), let graph = self.graph, ObjectIdentifier(graph) == id else { return }
                self.pauseIfStopped()
            }
        }
        new.engine.mainMixerNode.outputVolume = volume
        refreshClickCapture()
        updateAnalysis()
    }

    /// The system stops an engine whose output changes or goes away. Playback
    /// pauses where it was, and `Play` starts a new graph. Apple promises a
    /// notice only for a change of format, so each status and sample looks too.
    private func pauseIfStopped() {
        guard let graph, !graph.engine.isRunning else { return }
        if state == .playing {
            cursor = frame()
            newGeneration()
            state = .paused
        }
        stopGraph()
        anchor()
        publishStatus()
    }

    private func loadFailed(_ error: AudioFailure, _ why: String) {
        finishLoading()
        cursor = waitingCursor
        waiting.removeAll()
        // An open file stays the source, so a later Play can try again.
        if file == nil {
            entry = nil
            state = .idle
        } else {
            state = .stopped
        }
        publishStatus()
        failed(track, error, why)
    }

    private func beginLoading() -> Pending.Request {
        let claim = context.requests.claimWork()
        loadingRequest = claim
        loads.begin(.posted)
        return claim
    }

    private func finishLoading() {
        guard let claim = loadingRequest else { return }
        loadingRequest = nil
        end(claim)
    }

    private func end(_ claim: Pending.Request) {
        claim.finish()
        loads.end(.posted)
    }

    /// The source can play. The page hears of it before it hears what the
    /// commands that waited for it did.
    private func ready() {
        // A command can begin another start, which has a claim of its own.
        // This one ends after it, so that nobody sees a gap between them.
        let claim = loadingRequest
        loadingRequest = nil
        defer { if let claim { end(claim) } }
        setEq()
        state = .stopped
        publishStatus()
        let commands = waiting
        waiting.removeAll()
        for command in commands { transport(command) }
    }

    #if HOST_TEST
    /// Supply a playing state without opening an output device. The real
    /// subscription still uses its live scheduling and answer path.
    func playForSubscriptionTest() { state = .playing }

    /// What the system does when the output goes away.
    func loseOutputForTest(notice: Bool) {
        guard let engine = running?.engine else { return }
        engine.stop()
        guard notice else { return }
        nonisolated(unsafe) let sender = engine
        DispatchQueue.global().async {
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: sender)
        }
    }

    func prepareOfflineForTest(_ format: AVAudioFormat) throws {
        precondition(manual)
        use(try PlaybackGraph(format: format, manual: true, tap: analysis.makeTap(offline: true)))
    }
    #endif

    private enum Transport {
        case play, resume, pause, stop
        case seek(ms: UInt64)
    }

    /// A command waits for a source that is loading. It acts on what the
    /// commands before it left, so none can be merged with another.
    private func transport(_ command: Transport) {
        guard state != .loading else {
            waiting.append(command)
            return publishStatus()
        }
        switch command {
        case .play: play()
        case .resume: if state == .paused { play() }
        case .pause: pause()
        case .stop: stop()
        case .seek(let ms): seek(ms: ms)
        }
    }

    /// Where the commands that wait for the source will leave the playhead.
    private var waitingCursor: Int64 {
        waiting.reduce(cursor) { at, command in
            switch command {
            case .seek(let ms): target(ms)
            case .stop: 0
            case .play, .resume, .pause: at
            }
        }
    }

    /// The graph, if it still runs. The system stops an engine whose output
    /// device goes away.
    var running: PlaybackGraph? { graph.flatMap { $0.engine.isRunning ? $0 : nil } }
    var canRender: Bool { running != nil }

    /// Whether `f` can play through the graph as it is. A graph of another
    /// format stays when the start of its successor fails.
    private func canPlay(_ f: AVAudioFile) -> Bool {
        guard let running else { return false }
        return running.manual == manual && running.format == f.processingFormat
    }

    /// Play from `cursor` through a new graph, as the old one has stopped.
    private func restart(_ f: AVAudioFile) {
        newGeneration()
        _ = beginLoading()
        state = .loading
        waiting = [.play]
        anchor()
        publishStatus()
        startGraph(for: f)
    }

    private func play() {
        switch state {
        case .stopped, .ended, .paused:
            guard let f = file else { return }
            if state == .ended { cursor = 0 }
            guard canPlay(f) else { return restart(f) }
            if state != .paused {
                newGeneration()
                schedule(from: cursor)
            }
            if cursor >= f.length { finish(generation); return }
            startPlayer(from: cursor)
            state = .playing
            anchor()
            publishStatus()
            rescheduleFeeds()
        case .playing:
            // The engine has stopped, and the page has yet to hear of it.
            guard let f = file, !canPlay(f) else { return }
            cursor = frame()
            restart(f)
        case .idle, .loading: break
        }
    }

    private func pause() {
        guard state == .playing else { return }
        cursor = frame()
        graph?.player.pause()
        state = .paused
        anchor()
        publishStatus()
    }

    /// Stop: the schedule is released and the cursor goes back to the start.
    private func stop() {
        if state == .idle { return }
        newGeneration()
        graph?.player.stop()
        cursor = 0
        state = .stopped
        anchor()
        publishStatus()
    }

    /// Leave the source, and everything asked of it.
    private func letGo() {
        newGeneration()
        graph?.player.stop()
        waiting.removeAll()
        file = nil
        entry = nil
        cursor = 0
    }

    /// Close the file and stop the graph.
    private func close() {
        letGo()
        stopGraph()
        state = .idle
        anchor()
        publishStatus()
    }

    private func target(_ ms: UInt64) -> Int64 {
        min(Int64((Double(ms) * sampleRate / 1000).rounded(.down)), durationFrames)
    }

    /// Seek to `ms`, clamped to the source's duration. Playing keeps
    /// playing, paused stays paused, and a stopped or ended transport stays
    /// stopped there.
    private func seek(ms: UInt64) {
        let length = durationFrames, target = target(ms)
        switch state {
        case .idle, .loading: return
        case .playing:
            if let f = file, !canPlay(f) {
                cursor = target
                return restart(f)
            }
            newGeneration()
            schedule(from: target)
            if target >= length { finish(generation); return }
            startPlayer(from: target)
        case .paused:
            newGeneration()
            schedule(from: target)
        case .stopped, .ended:
            newGeneration()
            state = .stopped
        }
        cursor = target
        anchor()
        publishStatus()
    }

    /// Replace the schedule with the source from `start` to its end.
    private func schedule(from start: Int64) {
        guard let player = graph?.player, let f = file else { return }
        player.stop()
        segmentStart = start
        cursor = start
        let frames = f.length - start
        guard frames > 0 else { return }
        let gen = generation
        player.scheduleSegment(f, startingFrame: start, frameCount: AVAudioFrameCount(frames), at: nil, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            // On an AVAudioEngine thread: return to the main thread behind
            // the "playing" status. The generation decides there whether
            // this completion still counts.
            MainActorFIFO.shared.post { [weak self] in
                guard let self, self.context.canTurn() else { return }
                self.completed(gen)
            }
        }
    }

    /// The player is done with a schedule. That may be because its engine has
    /// stopped, and then the source has not ended.
    func completed(_ gen: UInt64) {
        pauseIfStopped()
        finish(gen)
    }

    /// Natural completion, accepted once, for the current generation only.
    private func finish(_ gen: UInt64) {
        guard gen == generation, endedGeneration != gen, state == .playing || state == .paused || state == .stopped, let f = file else { return }
        endedGeneration = gen
        graph?.player.stop()
        cursor = f.length
        state = .ended
        anchor()
        endings += 1
        var bytes: [UInt8] = [2]
        Wire.putU64(&bytes, track)
        event(bytes)
        publishStatus()
    }

    private func newGeneration() {
        finishLoading()
        if let opening { _ = context.fileService()?.reads.cancel(opening) }
        opening = nil
        starting?.cancel()
        starting = nil
        generation += 1
        endedGeneration = .max
    }

    // MARK: The timeline

    /// The source frame playback has rendered to: while playing, the
    /// player's own timeline (which pauses hold) after the segment start.
    /// While a source loads, it is where the waiting commands will leave it.
    func frame() -> Int64 {
        if state == .loading { return waitingCursor }
        guard state == .playing, let f = file else { return cursor }
        guard let player = running?.player else {
            // A stopped engine has no render time. It played on from the last
            // one that was read, at the source's rate.
            let since = manual ? 0 : Double(HostClock.elapsed(from: seen.at, to: HostClock.now())) / 1_000_000_000
            return min(seen.frame + Int64(since * sampleRate), f.length)
        }
        guard let nt = player.lastRenderTime, nt.isSampleTimeValid || nt.isHostTimeValid, let pt = player.playerTime(forNodeTime: nt) else { return seen.frame }
        seen = (min(max(segmentStart + pt.sampleTime, segmentStart), f.length), HostClock.now())
        return seen.frame
    }

    /// The frame that playback was last seen at, and when.
    private var seen: (frame: Int64, at: UInt64) = (0, 0)

    func ms(_ frames: Int64) -> UInt64 {
        guard let rate = file?.processingFormat.sampleRate, rate > 0 else { return 0 }
        return UInt64((Double(max(frames, 0)) * 1000 / rate).rounded(.down))
    }

    var sampleRate: Double { file?.processingFormat.sampleRate ?? 0 }
    var durationFrames: Int64 { file?.length ?? 0 }

    /// How long after it is rendered a sample is heard, in seconds (0 under
    /// the manual clock): the time from an IO cycle's output time stamp to the
    /// sound leaving the device. The queue read it with the device's name.
    var outputLatency: Double { manual ? 0 : graph?.device?.latency ?? 0 }
    /// Where the player last started: the node time and the source frame.
    private var started: (node: Int64, source: Int64)?

    /// How far ahead of the last render the player starts, in its frames:
    /// a render cycle or more under a real output, so the start time is
    /// still ahead when the next cycle renders; none under the manual clock.
    static let startLead: Int64 = 2048

    /// Start (or resume) the player at a known node time, so every rendered
    /// frame has a known place on the source timeline.
    private func startPlayer(from source: Int64) {
        seen = (source, HostClock.now())
        if let now = renderedNodeFrames(), sampleRate > 0 {
            let at = now + (manual ? 0 : AudioService.startLead)
            started = (at, source)
            graph?.player.play(at: AVAudioTime(sampleTime: at, atRate: sampleRate))
        } else {
            started = nil
            graph?.player.play()
        }
    }

    /// The anchor the tap measures against.
    private func anchor() {
        var a = AudioAnchor()
        a.generation = generation
        a.playing = state == .playing && started != nil
        a.startNode = started?.node ?? 0
        a.startSource = started?.source ?? 0
        a.sampleRate = sampleRate
        analysis.setAnchor(a)
        // Every transport change comes through here: on-demand surfaces
        // that read the measurements redraw.
        surfaceSources.changed()
    }

    /// The player's render time so far, in its frames (the source's rate,
    /// as the EQ's after it): under the manual clock, what has been rendered
    /// at the output's rate, converted (exact, since each source has an
    /// engine of its own whose times start at zero).
    private func renderedNodeFrames() -> Int64? {
        guard let graph = running else { return nil }
        if manual, sampleRate > 0 {
            return Int64((Double(graph.engine.manualRenderingSampleTime) * sampleRate / AudioService.manualRate).rounded(.down))
        }
        guard let t = graph.player.lastRenderTime, t.isSampleTimeValid else { return nil }
        return t.sampleTime
    }

    // MARK: Analysis: on while anyone consumes it

    /// Under the manual clock only a Roc subscription holds the analysis.
    /// A real output can also be measured for a surface or a capture.
    private var consumed: Bool {
        capturesClicks || feeds.contains { $0.kind == 343 } || (!manual && HostClock.elapsed(from: nativeLease, to: HostClock.now()) < 1_000_000_000)
    }

    private func refreshClickCapture() {
        let enabled = !manual && AVTiming.shared.recording && Observe.current?.recordsSurfaceFrames == true
        guard enabled || capturesClicks else { return }
        capturesClicks = enabled
        analysis.captureClicks(latency: enabled ? outputLatency : nil)
    }

    func markOnsets() {
        analysis.markOnsets()
        refreshClickCapture()
        if capturesClicks { updateAnalysis() }
    }

    func takeTimedClicks() -> [TimedClick] { analysis.takeTimedClicks() }

    func updateAnalysis() {
        guard consumed, running != nil else {
            tapped = false
            analysis.stop()
            return
        }
        if !tapped {
            tapped = true
            anchor()
            analysis.start()
        }
        if capturesClicks {
            // A timing mark can precede the first track or the spec's switch
            // to offline rendering. Only an active output runs the detector.
            Observe.current?.writer.noteAudioTiming()
            startLeaseTimer()
        }
    }

    /// Let go of the graph. Its queue stops it, because that waits for the
    /// output, and nothing that it still renders is measured or heard of.
    private func stopGraph(mayWaitForCapture: Bool = true) {
        tapped = false
        if let outputWatch { NotificationCenter.default.removeObserver(outputWatch) }
        outputWatch = nil
        analysis.stop()
        if let old = graph {
            graph = nil
            GraphStart.stop(old)
        }
        if capturesClicks { AVTiming.shared.drainAudioClicks(to: Observe.current, mayWait: mayWaitForCapture) }
    }

    /// A native consumer sampled the measurements.
    func sampledNatively() {
        if manual { return }
        let was = consumed
        nativeLease = HostClock.now()
        if !was { updateAnalysis() }
        startLeaseTimer()
    }

    private func startLeaseTimer() {
        guard leaseTimer == nil else { return }
        leaseTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.followDevice()
                let drained = self.capturesClicks && AVTiming.shared.drainAudioClicks(to: Observe.current)
                let consumed = self.consumed
                if !consumed || (self.capturesClicks && !self.tapped && HostClock.elapsed(from: self.nativeLease, to: HostClock.now()) >= 1_000_000_000) {
                    self.leaseTimer?.invalidate()
                    self.leaseTimer = nil
                    if !consumed { self.updateAnalysis() }
                } else if !drained {
                    self.idleWakes += 1
                }
            }
        }
        RunLoop.main.add(leaseTimer!, forMode: .common)
    }
    private var leaseTimer: Timer?
    /// Lease timer firings that changed nothing.
    private var idleWakes: Int64 = 0

    /// How far before the frame being heard the chosen snapshot's window
    /// centre sits: half a window, so the window ends where the listener
    /// is. A meter shows what has been heard; a window centred on the
    /// playhead holds the next 21 ms too, so a click would flash before it
    /// sounds.
    static let alignment = Double(AudioAnalysis.window / 2)

    /// The source frame heard at `time` (`systemUptime` seconds), less the
    /// visual offset: the newest render stamp's node frame, moved on at the
    /// node's rate by the time from its output time stamp to `time` less the
    /// output latency, on the source timeline. Without a stamp to go by
    /// (the manual clock, before the first render, paused or stopped) it
    /// is where playback has rendered to.
    func heardFrame(at time: Double) -> Double {
        guard state == .playing, !manual, let s = started, sampleRate > 0, let st = analysis.latestStamp(), st.host != 0 else { return Double(frame()) }
        let heard = time - outputLatency - visualOffsetMs / 1000
        let node = Double(st.node) + (heard - AVAudioTime.seconds(forHostTime: st.host)) * sampleRate
        return max(Double(s.source), Double(s.source) + node - Double(s.node))
    }

    /// The snapshot of the current generation whose window ends nearest
    /// the frame heard at `time`.
    func audibleSnapshot(at time: Double) -> AudioSnapshot? {
        let history = analysis.snapshots().filter { $0.generation == generation }
        guard !history.isEmpty else { return nil }
        let want = heardFrame(at: time) - AudioService.alignment
        let chosen = history.min { abs(Double($0.centreFrame) - want) < abs(Double($1.centreFrame) - want) }
        drawnCentre = chosen?.centreFrame ?? -1
        drawnShort = chosen.map { (want - Double($0.centreFrame)) * 1000 / sampleRate } ?? 0
        return chosen
    }

    /// The visual offset (`VisualOffset`), in milliseconds: how much later
    /// than the sound the measurements a picture reads are shown.
    private(set) var visualOffsetMs: Double = 0
    static let visualOffsetRange: ClosedRange<Double> = -500...500

    /// When each click found since `AVTiming.mark` was heard, in
    /// `systemUptime` seconds (`audibleTimes`).
    func audibleClicks() -> [Double] { audibleTimes(analysis.clickOnsets()).compactMap { $0 } }

    /// When each source frame of the current start was heard, in
    /// `systemUptime` seconds: the host time of the render stamp holding its
    /// node frame, plus its place in that buffer at the node's rate, plus
    /// the output's presentation latency; nil without a stamp for it.
    func audibleTimes(_ frames: [Int64]) -> [Double?] {
        guard let s = started, sampleRate > 0 else { return frames.map { _ in nil } }
        let stamps = analysis.renderStamps().filter { $0.host != 0 }
        return frames.map { c in
            let node = s.node + (c - s.source)
            guard let st = stamps.last(where: { $0.node <= node && node < $0.node + Int64($0.frames) }) else { return nil }
            return AVTiming.audibleTime(host: st.host, offset: node - st.node, rate: sampleRate, latency: outputLatency)
        }
    }

    /// The output device, for the timing report: its name, its
    /// presentation latency as AVAudioEngine reports it, and Core Audio's parts.
    func outputReport() -> String {
        guard let engine = graph?.engine, !manual else { return "manual clock" }
        let d = AudioOutput.device(of: engine)
        let l = AudioOutput.latency(d)
        let rate = l.rate > 0 ? l.rate : 48000
        func ms(_ frames: UInt32) -> String { SpecSteps.decimal(Double(frames) * 1000 / rate, 1) }
        return "\"\(AudioOutput.name(d))\" compensated \(SpecSteps.decimal(outputLatency * 1000, 1)) ms; presentationLatency \(SpecSteps.decimal(engine.outputNode.presentationLatency * 1000, 1)) ms; device \(ms(l.device)) + safety \(ms(l.safety)) + stream \(ms(l.stream)) ms, buffer \(l.buffer) frames (\(ms(l.buffer)) ms) at \(Int(rate)) Hz"
    }

    /// The window centre of the snapshot a surface last drew, in source
    /// frames (-1 for none), for AVTiming.
    private(set) var drawnCentre: Int64 = -1
    /// How far before the window wanted the drawn one was, in ms: more
    /// than half a hop when the measurement wanted was not made yet.
    private(set) var drawnShort = 0.0

    /// Take the name and latency of a device that the engine has moved to.
    /// Core Audio is asked once for each, on the queue, because it can wait.
    private func followDevice() {
        guard let graph, let id = graph.deviceID, id != graph.device?.id, id != asked else { return }
        asked = id
        let owner = ObjectIdentifier(graph)
        GraphStart.run {
            let device = OutputDevice(id)
            MainActorFIFO.shared.post { [weak self] in
                guard let self, self.context.canTurn() else { return }
                self.asked = nil
                guard let graph = self.graph, ObjectIdentifier(graph) == owner else { return }
                if graph.deviceID == id {
                    graph.device = device
                    self.refreshClickCapture()
                }
                self.publishStatus()
            }
        }
    }
    /// The device that the queue is asked about.
    private var asked: AudioObjectID?

    // MARK: Subscriptions

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard (341...343).contains(kind), handles.isEmpty, progressMS == 0 else {
            fatal("audio: invalid subscription for service \(Int(kind))")
        }
        let interval: UInt32 = kind == 341 ? 0 : min(max(r.u32(), 16), 60_000)
        guard r.done else { fatal("audio: subscription \(Int(kind)) has extra operands") }
        guard let request = context.requests[id]?.request else { fatal("audio: subscription has no live request") }
        let feed = Feed(id, request, kind, interval)
        feeds.append(feed)
        if kind == 342 { enqueue(feed, statusBytes()) }
        if kind == 343 { updateAnalysis() }
        rescheduleFeeds()
    }

    func cancel(_ id: UInt64) -> Bool {
        guard let index = feeds.firstIndex(where: { $0.id == id }) else { return false }
        let feed = feeds.remove(at: index)
        feed.cancelled = true
        if feed.kind == 343 { updateAnalysis() }
        rescheduleFeeds()
        return true
    }

    /// All subscribers to a kind share its smallest requested period.
    /// Restart their sleeps when the group or playback state changes.
    private func rescheduleFeeds() {
        for kind: UInt16 in [342, 343] {
            let group = feeds.filter { $0.kind == kind }
            for feed in group { context.requests.stopTask(feed.request) }
            guard !manual, state == .playing, let interval = group.map(\.interval).min() else { continue }
            for feed in group { sample(feed, interval: .milliseconds(interval)) }
        }
    }

    private func sample(_ feed: Feed, interval: Duration) {
        let clock = ContinuousClock()
        let first = clock.now.advanced(by: interval)
        context.requests.start(feed.request) { [weak self, weak feed] in
            var deadline = first
            while !Task.isCancelled {
                do { try await clock.sleep(until: deadline) } catch { return }
                guard !Task.isCancelled, let self, let feed, !feed.cancelled else { return }
                self.context.woke(feed.request)
                self.pauseIfStopped()
                guard !self.manual, self.state == .playing else { return }
                deadline = max(deadline, clock.now).advanced(by: interval)
                if feed.kind == 342 {
                    self.enqueue(feed, self.statusBytes())
                } else if let snap = self.audibleSnapshot(at: HostClock.seconds(HostClock.now())),
                          feed.lastSent != snap.seq {
                    feed.lastSent = snap.seq
                    self.enqueue(feed, self.snapshotBytes(snap))
                }
            }
        }
    }

    func publishStatus() {
        pauseIfStopped()
        if state != .playing { rescheduleFeeds() }
        guard feeds.contains(where: { $0.kind == 342 }) else { return }
        let bytes = statusBytes()
        for feed in feeds where feed.kind == 342 { enqueue(feed, bytes) }
    }

    /// Only the newest unsent window matters to a slow subscriber.
    func publishSnapshot() {
        guard let snap = audibleSnapshot(at: HostClock.seconds(HostClock.now())) else { return }
        for feed in feeds where feed.kind == 343 && feed.lastSent != snap.seq {
            feed.lastSent = snap.seq
            enqueue(feed, snapshotBytes(snap))
        }
    }

    private func event(_ bytes: [UInt8]) {
        for feed in feeds where feed.kind == 341 { enqueue(feed, bytes) }
    }

    private func failed(_ t: UInt64, _ error: AudioFailure, _ why: String) {
        var bytes: [UInt8] = [1]
        Wire.putU64(&bytes, t)
        bytes.append(error.rawValue)
        Wire.putStr(&bytes, why)
        event(bytes)
    }

    /// Events keep their order, up to 64 pending. Status and analysis each
    /// keep one value. The next drain runs outside the current engine turn.
    private func enqueue(_ feed: Feed, _ body: [UInt8]) {
        if feed.kind == 341 {
            guard feed.waiting.count < 64 else {
                context.say("audio: an event for subscription \(feed.id) was refused: 64 are waiting")
                return
            }
            feed.waiting.append(body)
        } else {
            feed.waiting = [body]
        }
        if !scheduled {
            scheduled = true
            context.postAnswer { [weak self] in self?.flush() }
        }
    }

    private func flush() {
        guard context.canTurn() else { return }
        if context.applying() {
            context.postAnswer { [weak self] in self?.flush() }
            return
        }
        scheduled = false
        if let first = feeds.first(where: { !$0.waiting.isEmpty }) { context.woke(first.request) }
        for feed in feeds {
            // Keep undelivered frames in the queue while Roc handles each
            // answer. Frames appended during delivery wait for the next drain.
            let count = feed.waiting.count
            for _ in 0..<count {
                // An earlier answer may have cancelled or replaced this feed.
                guard !feed.cancelled, context.canTurn() else { break }
                let bytes = feed.waiting.removeFirst()
                context.answer(feed.request, tag: feed.kind, bytes, last: false)
            }
        }
    }

    /// Fixed transport fields, ten EQ gains, then two UTF-8 device names.
    func statusBytes() -> [UInt8] {
        followDevice()
        var bytes: [UInt8] = []
        Wire.putU64(&bytes, track)
        Wire.putU64(&bytes, generation)
        switch state {
        case .idle: bytes.append(0)
        case .loading: bytes.append(1)
        case .stopped: bytes.append(2)
        case .playing: bytes.append(3)
        case .paused: bytes.append(4)
        case .ended: bytes.append(5)
        }
        Wire.putU64(&bytes, ms(frame()))
        Wire.putU64(&bytes, ms(durationFrames))
        Wire.putU32(&bytes, volume.bitPattern)
        Wire.putU32(&bytes, Float(outputLatency * 1000).bitPattern)
        Wire.putU32(&bytes, Float(visualOffsetMs).bitPattern)
        bytes.append(bypass ? 1 : 0)
        Wire.putU32(&bytes, preamp.bitPattern)
        for gain in gains { Wire.putU32(&bytes, gain.bitPattern) }
        Wire.putStr(&bytes, graph?.device?.name ?? "")
        Wire.putStr(&bytes, graph?.device?.uid ?? "")
        return bytes
    }

    func snapshotBytes(_ s: AudioSnapshot) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putU64(&bytes, track)
        Wire.putU64(&bytes, s.atMs.bitPattern)
        Wire.putU32(&bytes, s.rmsDb.bitPattern)
        Wire.putU32(&bytes, s.peakDb.bitPattern)
        for v in s.bandsDb { Wire.putU32(&bytes, v.bitPattern) }
        for v in s.envelopeMin { Wire.putU32(&bytes, v.bitPattern) }
        for v in s.envelopeMax { Wire.putU32(&bytes, v.bitPattern) }
        return bytes
    }

    func takeWork(into work: inout WorkCounters) {
        work.analysisWake += analysis.takeWakes()
        work.wakeWithoutTurn += idleWakes
        idleWakes = 0
    }

    // MARK: Teardown (quit and reload)

    /// The app is certain to end, and waits for what the queue has to do. So
    /// the engine stops now, and none starts any more.
    func stopStarting() {
        leaving = true
        letGo()
        stopGraph(mayWaitForCapture: false)
    }
    private var leaving = false

    func teardown() {
        letGo()
        leaseTimer?.invalidate(); leaseTimer = nil
        // Teardown must finish even if the capture writer has stalled.
        stopGraph(mayWaitForCapture: false)
        for feed in feeds {
            feed.cancelled = true
            context.requests.stopTask(feed.request)
        }
        feeds.removeAll()
        state = .idle
        loads.cancelAllWaiters()
        surfaceSources.unregister()
    }

    // MARK: The manual clock (audio:render)

    /// Render `ms` milliseconds of output offline, as the output device
    /// would have pulled them, then publish what changed.
    func render(ms: Int) {
        guard manual else { fatal("script: audio:render needs audio:manual first") }
        guard let engine = running?.engine else { fatal("script: audio:render before a source can play") }
        guard let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AudioService.manualChunk) else { fatal("audio: no render buffer") }
        var left = Int((Double(ms) * AudioService.manualRate / 1000).rounded())
        rendered.removeAll(keepingCapacity: true)
        while left > 0 {
            let n = AVAudioFrameCount(min(left, Int(AudioService.manualChunk)))
            do {
                let status = try engine.renderOffline(n, to: out)
                if status != .success { fatal("audio: offline render answered \(status.rawValue)") }
            } catch { fatal("audio: offline render failed: \(AudioService.describe(error))") }
            if let data = out.floatChannelData { rendered.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(out.frameLength))) }
            left -= Int(n)
            // Offline, the render notification delivers each render as this
            // loop renders it, far faster than the worker measures: wait while its ring is all
            // but full, so no chunk is overwritten. A dropped chunk restarts
            // the rolling window, and where it restarted would depend on the
            // worker's speed, so a spec's measurements would not repeat.
            if tapped { analysis.wait(for: .room) }
            if state == .playing, frame() >= durationFrames { finish(generation) }
        }
        // The tap is called within each render, so everything rendered is
        // in the ring: let the worker measure it, so what is published next
        // is the same on every run.
        if tapped, let to = renderedNodeFrames() {
            analysis.wait(for: .drained)
            let c = analysis.counters()
            context.trace("audio: rendered to \(Int(to)), tapped to \(Int(c.tappedTo)) in chunks of \(c.chunkFrames), \(Int(c.tapped)) taps, \(Int(c.consumed)) consumed, \(Int(c.busy)) busy")
        }
        publishStatus()
        publishSnapshot()
    }

    /// Under the manual clock no new samples arrive between renders.
    /// Resuming a stalled worker therefore has a definite end.
    func stallAnalysis(_ stalled: Bool) {
        analysis.setStalled(stalled)
        if !stalled, manual, tapped { analysis.wait(for: .drained) }
    }

    // MARK: Errors

    nonisolated static func describe(_ error: Error) -> String { error.localizedDescription }

    /// Why a file did not open, as `Audio.Error`'s tag and text: Core
    /// Audio's status code, found in the error's description (the longest
    /// run of digits), named by its four-character code. `typ?` and `fmt?`
    /// are formats the decoder does not play; anything else is a file that is
    /// not the audio it claims to be.
    nonisolated private static func openFailure(_ error: Error) -> (tag: AudioFailure, why: String) {
        var best: [UInt8] = [], run: [UInt8] = []
        for c in Array(describe(error).utf8) + [0x20] {
            if (c >= 0x30 && c <= 0x39) || (c == 0x2d && run.isEmpty) { run.append(c) } else {
                if run.count > best.count { best = run }
                run = []
            }
        }
        guard let code = Int(String(decoding: best, as: UTF8.self)), code >= -2147483648, code <= 4294967295 else { return (.corrupt, "the file did not open as audio") }
        let u = UInt32(truncatingIfNeeded: code)
        let bytes = [u >> 24, u >> 16, u >> 8, u].map { UInt8(truncatingIfNeeded: $0) }
        let fourCC = bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7f } ? "'" + String(decoding: bytes, as: UTF8.self) + "'" : String(code)
        switch fourCC {
        case "'typ?'": return (.unsupported, "not a file type the decoder plays (\(fourCC))")
        case "'fmt?'": return (.unsupported, "a data format the decoder does not play (\(fourCC))")
        case "'dta?'": return (.corrupt, "the file's data is not valid audio (\(fourCC))")
        default: return (.corrupt, "the file did not open as audio (Core Audio \(fourCC))")
        }
    }

    /// A path as a `file://` URL's path: every byte but the unreserved ones
    /// and `/` percent-encoded.
    nonisolated static func percentEncoded(_ path: String) -> String {
        let digits = Array("0123456789ABCDEF")
        var out = ""
        for b in path.utf8 {
            let c = Character(UnicodeScalar(b))
            if (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39) || "-._~/".utf8.contains(b) {
                out.append(c)
            } else {
                out += "%" + String(digits[Int(b >> 4)]) + String(digits[Int(b & 15)])
            }
        }
        return out
    }
}
