import Foundation
import HostCore
import Synchronization

/// Published once on the main thread before starting any workers. A reload
/// replaces the page but keeps the session, thread ids and id allocator.
package final class Observe: Sendable {
    package nonisolated(unsafe) private(set) static var current: Observe?

    package let writer: ObserveWriter
    private let registry: ObserveThreadRegistry
    package let ui: Int64
    package let origin: UInt64
    let output: ObserveOutput
    private let detail: Settings.Observation.Detail
    package let allocationSampler: ObserveAllocationSampler?
    @MainActor private var pageDetail: ObserveDetailProducer
    private let counter = Atomic<Int64>(0)
    private let workerThreads = Mutex<Set<Int64>>([])
    fileprivate let uiTurn = Atomic<Int64>(0)
    var watch: MainThreadWatch { writer.watch }

    @MainActor private var frameRecords: FrameRecords?
    @MainActor package var frames: FrameRecords {
        if let frameRecords { return frameRecords }
        let records = FrameRecords(self)
        frameRecords = records
        return records
    }

    @MainActor package private(set) var runLoop: ObserveRunLoop?

    /// The parts of the app's start, until its first window is drawn.
    @MainActor package var launch: LaunchSpans?

    @MainActor package func observeMainRunLoop() {
        let runLoop = makeRunLoop()
        runLoop.install { [unowned self] in now() }
    }

    @MainActor func makeRunLoop() -> ObserveRunLoop {
        let runLoop = ObserveRunLoop(origin: origin, watch: watch, writePass: { [unowned self] pass, end, runLoopID, mayWait in
            let row = ObserveRecord([ui, pass.start, nextID(), 0, end] + Array(repeating: 0, count: 15) +
                                    [runLoopID, 0, pass.cpu, 0, pass.dispatched ? 1 : 0], ["poll"])
            writer.record(.ticks, row.bytes, mayWait: mayWait)
        }, writeWait: { [unowned self] wait, mayWait in
            let row = ObserveRecord([ui, wait.start, nextID(), wait.end, wait.cpu])
            writer.record(.inputWaits, row.bytes, mayWait: mayWait)
        }, writeInput: { [unowned self] input, mayWait in
            let row = ObserveRecord([
                ui, input.received, input.id, input.window, input.message,
                input.osTimeMs ?? Int64.min, input.turn ?? Int64.min, input.turnEnd ?? Int64.min,
                input.sync ?? Int64.min, input.syncEnd ?? Int64.min, input.painted ?? Int64.min,
            ])
            writer.record(.input, row.bytes, mayWait: mayWait)
        })
        self.runLoop = runLoop
        return runLoop
    }

    package var recordsInput: Bool { detail != .summary }
    package var recordsSurfaceFrames: Bool { detail != .summary }

    @MainActor
    func surfaceFrame(id: Int64, tick: Int64, tickStart: Int64, window: Int64, surface: Int64,
                      label: String, metal: Bool, refresh: Int64, target: Int64,
                      drawnFor: Int64, draw: Int64, presented: Int64?, gpu: Int64?, skipped: Bool, mayWait: Bool = true) {
        guard recordsSurfaceFrames else { return }
        let row = ObserveRecord([
            ui, tickStart, window, id, tick, refresh, target, drawnFor, draw,
            presented ?? Int64.min, gpu ?? Int64.min, skipped ? 1 : 0, surface,
        ], [ObserveRecord.label(label), metal ? "metal" : "core-graphics"])
        writer.record(.surfaceFrames, row.bytes, mayWait: mayWait)
    }

    @MainActor
    package func audioClick(heard: Double, latency: Double, mayWait: Bool = true) {
        guard recordsSurfaceFrames, heard > 0, latency >= 0,
              let at = FrameRecords.relative(heard, origin: origin),
              let delay = FrameRecords.nanoseconds(latency) else { return }
        let row = ObserveRecord([ui, at, nextID(), delay])
        writer.record(.audioClicks, row.bytes, mayWait: mayWait)
    }

    /// What the spec accepts in this recording: a limit of a turn,
    /// or how many jobs end in `measure`.
    @MainActor package func specRule(_ rule: String, place: String, measure: String, most: String, fix: String) {
        let row = ObserveRecord([ui, now(), nextID()], [rule, place, measure, most, ObserveRecord.message(fix)])
        writer.record(.specRules, row.bytes)
    }

    @MainActor private var tracksSpecPhases = false
    @MainActor private var specEngineNs: Int64 = 0
    @MainActor private var specApplyNs: Int64 = 0
    @MainActor private var specLayoutNs: Int64 = 0

    @MainActor package func beginSpecStep() -> SpecStepStart {
        let start = SpecStepStart(time: now(), engine: specEngineNs, apply: specApplyNs, layout: specLayoutNs)
        tracksSpecPhases = true
        return start
    }

    @MainActor func recordSpecPhases(engine: Int64, apply: Int64, layout: Int64) {
        guard tracksSpecPhases else { return }
        specEngineNs += engine
        specApplyNs += apply
        specLayoutNs += layout
    }

    @MainActor package func recordSpecStep(from start: SpecStepStart, file: String, test: String, line: Int64,
                                  column: Int64, text: String, expectation: String, work: WorkCounters) {
        let end = now()
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        // Peak resident set size is in bytes on macOS.
        var row = ObserveRecord([
            ui, start.time, nextID(), line, column, end, Int64(usage.ru_maxrss),
            specEngineNs - start.engine, specApplyNs - start.apply, specLayoutNs - start.layout,
        ], [ObserveRecord.message(file), ObserveRecord.label(test), ObserveRecord.message(text),
            ObserveRecord.message(expectation)])
        var counted = work
        for op in WorkBudget.ofNoUpdate { counted[op] = 0 }
        row.put(counted)
        writer.record(.specSteps, row.bytes)
    }

    /// Record the clicks the audio output still holds, without waiting.
    @MainActor package var drainAudioClicks: ((Observe) -> Void)?

    @MainActor private var pageCheckpoint = AllocTally()
    @MainActor private var reportedPageLive = 0
    // The first entry holds calls outside turns. Only the innermost turn
    // owns heap traffic if AppKit enters another turn during layout.
    @MainActor private var pageAllocations = [AllocTally()]

    @MainActor package static func start(_ options: Settings.Observation?) {
        guard let options else { return }
        precondition(current == nil)
        if options.signposts { Signposts.start() }
        if options.sentry { WorkSentry.start() }
        if options.noFile { return }
        do {
            let session = try Observe(options: options, poison: Settings.poisonAllocations,
                                      forcedDisplay: Settings.current.bench) { message in
                ObserveReport.stderr("roc-native-macos: \(message)\n")
            } onLimit: {
                // The writer has closed SQLite and allowed time for diagnostics.
                if options.lossless { exit(1) }
            }
            install(session)
            fputs("roc-native-macos: observatory recording to \(session.output.path) (\(options.detail.rawValue))\n", __stderrp)
        } catch {
            let message = (error as? ObserveOutput.Failure)?.message ?? (error as? SqliteLibrary.Failure)?.message
                ?? "The observatory could not start recording."
            fputs("roc-native-macos: \(message)\n", __stderrp)
            if options.lossless { exit(1) }
        }
    }

    @MainActor static func install(_ session: Observe?) { current = session }

    /// A session on this thread that writes with `writer`.
    @MainActor init(writer: ObserveWriter, registry: ObserveThreadRegistry, output: ObserveOutput, origin: UInt64,
                    detail: Settings.Observation.Detail, allocationSampler: ObserveAllocationSampler?) {
        self.writer = writer
        self.registry = registry
        self.output = output
        self.origin = origin
        self.detail = detail
        self.allocationSampler = allocationSampler
        ui = Self.threadID()
        pageDetail = ObserveDetailProducer(thread: ui)
    }

    @MainActor convenience init(options: Settings.Observation, poison: Bool = false, forcedDisplay: Bool = false,
                                onFailure: @escaping @Sendable (String) -> Void,
                                onLimit: @escaping @Sendable () -> Void) throws {
        let output = try ObserveOutput.reserve(options.destination)
        let ui = Self.threadID()
        let origin = HostClock.now()
        let registry = ObserveThreadRegistry()
        let writer: ObserveWriter
        do {
            let report = ObserveReport(path: output.path,
                                       limitMessage: "roc-native-macos: The observatory capture exceeded its \(options.maxMiB) MiB limit.\n",
                                       write: ObserveReport.stderr)
            writer = try ObserveWriter(lossless: options.lossless, quitReserve: ObserveWriter.quitTallySize,
                                       detailCapacity: options.detail == .full ? options.detailBufferMiB << 20 : nil,
                                       report: report, registry: registry, makeSink: {
                try ObserveDatabase(output: output, options: options, ui: ui, origin: origin, poison: poison,
                                    forcedDisplay: forcedDisplay)
            }, reportFailure: onFailure, reportOutputLimit: onLimit)
        } catch {
            output.discardEmptyFile()
            throw error
        }
        self.init(writer: writer, registry: registry, output: output, origin: origin, detail: options.detail,
                  allocationSampler: options.detail == .full ? ObserveAllocationSampler(rate: options.sampleRate) : nil)
        _ = registry.registerThread(ui, name: "ui", port: pthread_mach_thread_np(pthread_self())) { 0 }
        ObserveSampler.start(self, registry: registry, port: pthread_mach_thread_np(pthread_self()))
    }

    func recordMainThread(_ span: MainThreadWatch.Span) {
        let work = span.work
        let row = ObserveRecord([ui, span.start, nextID(), span.end, work.wait, work.tick, work.turn, work.kind,
                                 span.working, span.own, span.engineOwn, span.waiting, span.engineWaiting, span.recorder,
                                 span.suspended, span.unseen])
        // Neither the sampler nor a page that is quitting may wait here, and
        // the buffer is full just when the main thread waits for it.
        writer.recordLater(.mainThread, row.bytes)
    }

    @MainActor package func endAllocationWorkload() {
        if allocationSampler != nil { writer.endAllocationWorkload(at: now()) }
    }

    /// Closing the page lets go of every node, so count before it.
    package func endNodes() { writer.endNodes(RemovedNodes.count) }

    package func stop(crashed: Bool = false, diagnostic: String? = nil) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                // The writer's bounded quit wait starts below. A full
                // lossless buffer must not strand the main thread here.
                runLoop?.activity(.stop, at: now(), mayWait: false)
                frameRecords?.stop()
                if recordsSurfaceFrames {
                    drainAudioClicks?(self)
                }
                checkpointPage()
                let unscoped = pageAllocations[0]
                if !unscoped.isEmpty {
                    recordAllocations(unscoped, thread: ui, turn: 0, started: 0, mayWait: false)
                    pageAllocations[0] = AllocTally()
                }
            }
        }
        watch.close().forEach(recordMainThread)
        let state = writer.stop(crashed: crashed, diagnostic: diagnostic)
        // A spec can finish while a lossless size limit is still being
        // reported. Its own successful exit must not hide that failure.
        if state == .outputLimit && writer.lossless && self === Self.current { exit(1) }
    }

    package var recordsCommands: Bool { detail == .full }

    @MainActor func recordCommand(_ payload: [UInt8]) {
        guard let lane = writer.detailLane else { return }
        _ = payload.withUnsafeBytes { lane.record(.commands, $0, producer: &pageDetail) }
    }

    @MainActor package func recordPageAllocation(_ kind: ObserveAllocationSampler.Kind, address: UInt, bytes: Int,
                                         prior: UInt = 0, priorBytes: Int = -1) {
        guard let allocationSampler, let lane = writer.detailLane else { return }
        allocationSampler.record(kind, address: address, bytes: bytes, prior: prior, priorBytes: priorBytes,
                                 turn: currentTurn, origin: origin, lane: lane, producer: &pageDetail)
    }

    @MainActor func flushPageDetail() {
        writer.detailLane?.flush(&pageDetail)
    }
    @MainActor package var currentTurn: Int64 { uiTurn.load(ordering: .relaxed) }

    package func nextID() -> Int64 { counter.wrappingAdd(1, ordering: .relaxed).newValue }

    package func now() -> Int64 { Int64(HostClock.now() - origin) }

    package static func threadID() -> Int64 {
        var id: UInt64 = 0
        pthread_threadid_np(nil, &id)
        return Int64(bitPattern: id)
    }

    private func context(_ thread: Int64) -> Int64 {
        if thread == ui { return uiTurn.load(ordering: .relaxed) }
        return workerRuntimeHooks?.observedJob() ?? 0
    }

    package func registerThread(_ name: String) {
        let id = Self.threadID()
        guard let at = registry.registerThread(id, name: name, port: pthread_mach_thread_np(pthread_self()), now: now)
        else { return }
        writer.record(.threads, ObserveRecord([id, at], [name]).bytes)
    }

    /// The calling thread, which runs worker jobs. It is registered the
    /// first time and lives as long as the recording.
    package func workerThread() -> Int64 {
        let id = Self.threadID()
        let number = workerThreads.withLock { $0.insert(id).inserted ? $0.count : nil }
        if let number { registerThread("roc-worker-\(number)") }
        return id
    }

    package func threadExit() {
        _ = registry.threadExit(Self.threadID(), now: now)
    }

    package func log(_ kind: String, _ message: String) {
        let thread = Self.threadID()
        writer.recordLog(kind, message, thread: thread, ui: ui, at: now(), id: nextID(), turn: context(thread))
    }

    package func recordAllocations(_ tally: AllocTally, thread: Int64, turn: Int64, started: Int64, mayWait: Bool = true) {
        let row = ObserveRecord([
            thread, started, nextID(), turn, now(), tally.allocs, tally.reallocs, tally.frees,
            tally.allocatedBytes, tally.releasedBytes,
            tally.class64, tally.class1K, tally.class64K, tally.class1M, tally.classLarge,
        ])
        assert(ObserveBatch.headerSize + row.bytes.count == ObserveWriter.quitTallySize)
        writer.record(.allocTotals, row.bytes, mayWait: mayWait)
    }

    package func recordArenaReleased(job: Int64, bytes: Int, blocks: Int) {
        let row = ObserveRecord([Self.threadID(), now(), nextID(), job, Int64(bytes), Int64(blocks)])
        writer.record(.arenaReleased, row.bytes)
    }

    @MainActor private func checkpointPage() {
        pageAllocations[pageAllocations.count - 1] += pageHeap.delta(since: pageCheckpoint)
        pageCheckpoint = pageHeap
        let change = pageLive.checkpoint(since: reportedPageLive)
        writer.noteHeap(delta: change.delta, peakDelta: change.peakDelta)
        reportedPageLive = pageLive.bytes
    }

    @MainActor fileprivate func beginAllocations() {
        checkpointPage()
        pageAllocations.append(AllocTally())
    }

    @MainActor fileprivate func finishAllocations() -> AllocTally {
        checkpointPage()
        return pageAllocations.removeLast()
    }

    /// Record before publishing the effect of the transition. The model
    /// owns the integer encoding and the instance's snapshot cadence.
    package static func transition(_ model: String, _ instance: String, _ action: String, _ args: [Int64]) {
        current?.step(model, instance, action, args)
    }

    package static func snapshot(_ model: String, _ instance: String, _ state: [Int64]) {
        current?.step(model, instance, "", state)
    }

    package var recordsSteps: Bool { detail != .summary }

    package func handleTable(_ owner: String) -> HandleTable.Record? {
        guard detail != .summary else { return nil }
        let instance = "\(owner)-\(nextID())"
        return { [self] action, args, mayWait in
            step("handle_table", instance, action, args, mayWait: mayWait)
        }
    }

    package func workerPool() -> WorkerSchedule.Record? {
        guard detail != .summary else { return nil }
        let instance = "pool-\(nextID())"
        return { [self] action, args in step("worker_pool", instance, action, args) }
    }

    package func stream() -> (@Sendable (String, [Int64]) -> Void)? {
        guard detail != .summary else { return nil }
        let instance = "stream-\(nextID())"
        return { [self] action, args in step("stream_delivery", instance, action, args) }
    }

    package func connection() -> (@Sendable (String, [Int64]) -> Void)? {
        guard detail != .summary else { return nil }
        let instance = "connection-\(nextID())"
        return { [self] action, args in step("tcp_connection", instance, action, args) }
    }

    func requestCapture(key: Int64, request: ServiceRequest, kind: UInt16, allowsUpdates: Bool) -> ServiceRequestCapture? {
        guard detail != .summary else { return nil }
        return ServiceRequestCapture(self, key: key, request: request, kind: kind, allowsUpdates: allowsUpdates)
    }

    func step(_ model: String, _ instance: String, _ action: String, _ args: [Int64], mayWait: Bool = true) {
        guard detail != .summary else { return }
        let thread = Self.threadID()
        let encoded = args.map { String($0) }.joined(separator: " ")
        let record = ObserveRecord([thread, now(), context(thread)], [model, instance, action, encoded])
        writer.record(.transitions, record.bytes, mayWait: mayWait)
    }
}

extension ObserveWriter {
    func recordLog(_ kind: String, _ message: String, thread: Int64, ui: Int64, at: Int64, id: Int64, turn: Int64) {
        let payload = ObserveRecord([thread, at, id, turn], [kind, ObserveRecord.message(message)])
        // A page crash must reach the bounded fatal drain even when the
        // writer has stalled. A worker fault unwinds just that job.
        record(.logs, payload.bytes, mayWait: kind != "crashed" || thread != ui)
    }
}

/// One delivery may drain several queued turns. A synchronous AppKit
/// callback during layout can begin a distinct delivery on the same stack.
@MainActor
package final class ObserveTick {
    package enum Activity: String {
        case scroll, show
    }

    package let session: Observe
    let id: Int64
    let window: Int64
    let start: Int64
    private let activity: Activity?
    package var forcedDisplayNs: Int64 = 0
    private let runLoopID: Int64
    private let suspendedAtStart: Int64
    private let suspendedCPUAtStart: Int64
    private let cpuAtStart: Int64
    package var paint = false
    package var input: Int64?
    var engineNs: Int64 = 0
    var applyNs: Int64 = 0
    package var syncNs: Int64 = 0
    package var layoutNs: Int64 = 0
    var arrangeNs: Int64 = 0
    package var effectsStarted: Int64 = 0
    package var effectsCompleted: Int64 = 0
    /// Time the host took to start requests and commands.
    package var effectsStartNs: Int64 = 0
    /// The same for the turn in progress, which another can interrupt.
    private var turnEffects: (started: Int64, ns: Int64) = (0, 0)
    private var turns: Int64 = 0
    private var commands: Int64 = 0
    private var allocations = AllocTally()

    /// The host begins to start a request or a command. Give the result to
    /// `startedEffect`.
    package func startEffect() -> Int64 {
        effectsStarted += 1
        turnEffects.started += 1
        return session.now()
    }

    package func startedEffect(since start: Int64) {
        let spent = session.now() - start
        effectsStartNs += spent
        turnEffects.ns += spent
    }

    package init(_ session: Observe, window: Int64, activity: Activity? = nil) {
        self.session = session
        self.window = window
        self.activity = activity
        self.id = session.nextID()
        self.start = session.now()
        self.runLoopID = session.runLoop?.beginTick(at: start) ?? 0
        self.suspendedAtStart = session.runLoop?.suspendedNs ?? 0
        self.suspendedCPUAtStart = session.runLoop?.suspendedCPU ?? 0
        session.watch.beginTick(id)
        self.cpuAtStart = HostClock.threadCPU()
    }

    package func finish() {
        let cpu = HostClock.threadCPU() - cpuAtStart
        session.watch.endTick(id)
        session.recordSpecPhases(engine: engineNs, apply: applyNs, layout: layoutNs)
        session.runLoop?.finishTick()
        let heap = session.writer.heapUsage()
        let suspended = (session.runLoop?.suspendedNs ?? 0) - suspendedAtStart
        let suspendedCPU = (session.runLoop?.suspendedCPU ?? 0) - suspendedCPUAtStart
        let row = ObserveRecord([
            session.ui, start, id, window, session.now(), engineNs, applyNs, syncNs,
            layoutNs, effectsStarted, effectsCompleted, turns, commands,
            allocations.allocatedBytes, allocations.allocs, allocations.frees, heap.live, heap.peak, arrangeNs, forcedDisplayNs, runLoopID,
            suspended, cpu, suspendedCPU, 0,
        ], [activity?.rawValue ?? (paint ? "paint" : window == 0 ? "other" : "deliver")])
        session.writer.record(.ticks, row.bytes)
        session.flushPageDetail()
    }

    package func beginTurn(_ kind: TurnKind = .event) -> Turn {
        session.beginAllocations()
        let next = session.nextID()
        let previous = session.uiTurn.exchange(next, ordering: .relaxed)
        session.watch.beginTurn(next, kind: Int64(kind.rawValue))
        let outerEffects = turnEffects
        turnEffects = (0, 0)
        let uptime = HostClock.now()
        session.runLoop?.beginTurn(at: Int64(HostClock.elapsed(from: session.origin, to: uptime)), input: input)
        return Turn(id: next, previous: previous, uptime: uptime, cpu: HostClock.threadCPU(), syncAtStart: syncNs,
                    outerEffects: outerEffects)
    }

    /// The rest of the turn applies commands and updates windows.
    package func engineReturned() { session.watch.engineReturned() }

    package struct Turn {
        package let id: Int64
        let previous: Int64
        package let uptime: UInt64
        let cpu: Int64
        let syncAtStart: Int64
        let outerEffects: (started: Int64, ns: Int64)
    }

    /// `answers` is how many service answers shared the turn, and `payloadBytes`
    /// what they brought. An event of its own brings its payload.
    package func finishTurn(_ turn: Turn, engineDone: Int64, engineCPU: Int64? = nil, event: QueuedEvent?, handles: Bool, answers: Int = 0,
                    payloadBytes: Int? = nil, bytes: Int, readers: Int64 = 0,
                    layout: Bool, totals: [UInt8: CommandTotals] = [:],
                    appliedAt: Int64? = nil, endedAt: UInt64 = HostClock.now()) {
        let cpu = HostClock.threadCPU()
        let began = Int64(HostClock.elapsed(from: session.origin, to: turn.uptime))
        let end = Int64(HostClock.elapsed(from: session.origin, to: endedAt))
        let tally = session.finishAllocations()
        allocations += tally
        session.recordAllocations(tally, thread: session.ui, turn: turn.id, started: began)
        session.uiTurn.store(turn.previous, ordering: .relaxed)
        session.watch.endTurn(turn.id)
        let elapsed = engineDone - began
        // A live probe has the exact end of application. Tests can also
        // drive a tick directly, without a probe or a window.
        let applyEnd = appliedAt ?? (end - (syncNs - turn.syncAtStart))
        let applied = max(0, applyEnd - engineDone)
        engineNs += elapsed
        applyNs += applied
        turns += 1
        commands += Int64(bytes)
        let row = ObserveRecord([
            session.ui, began, id, window, start, turn.id, Int64(event?.node ?? 0),
            event?.recipient ?? 0, end, elapsed, applied, Int64(payloadBytes ?? event?.payload.count ?? 0),
            Int64(bytes), layout ? 0 : 1, tally.allocatedBytes, tally.allocs, Int64(answers),
            cpu - turn.cpu, (engineCPU ?? cpu) - turn.cpu,
            turnEffects.started, turnEffects.ns, readers,
        ], [Self.kind(event, handles: handles)])
        turnEffects = turn.outerEffects
        // Nested layouts can finish their own turn first. Keep each batch's
        // opcodes behind its parent, even across a buffer swap or a cutoff.
        guard session.writer.record(.turns, row.bytes, commandRows: totals.count) else { return }
        for (opcode, total) in totals {
            recordCommand(turn: turn.id, opcode: opcode, count: total.count, bytes: total.bytes)
        }
    }

    package enum TurnKind: UInt8 {
        case mount = 1, event, handles, effectAnswer, opportunity, enginePrivate

        var name: String {
            switch self {
            case .mount: "mount"
            case .event: "event"
            case .handles: "handles"
            case .effectAnswer: "effect-answer"
            case .opportunity: "opportunity"
            case .enginePrivate: "private"
            }
        }
    }

    package var isInCurrentRunLoop: Bool {
        runLoopID == (session.runLoop?.runLoopID ?? 0)
    }

    static func kind(_ event: QueuedEvent?, handles: Bool) -> String {
        turnKind(event, handles: handles).name
    }

    package static func turnKind(_ event: QueuedEvent?, handles: Bool) -> TurnKind {
        guard let event else { return .mount }
        if handles { return .handles }
        guard event.node == Wire.effectNode else { return .event }
        if event.handler == 0, event.service == nil {
            if event.payload.first == 254 { return .enginePrivate }
            if event.payload.first == 255 { return .opportunity }
        }
        return .effectAnswer
    }
}

package struct CommandTotals {
    package var count = 0
    package var bytes = 0

    package init(count: Int = 0, bytes: Int = 0) {
        self.count = count
        self.bytes = bytes
    }
}
