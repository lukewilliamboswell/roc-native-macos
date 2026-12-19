import Foundation
import Synchronization

/// Published once on the main thread before starting any workers. A reload
/// replaces the page but keeps the session, thread ids and id allocator.
final class Observe: Sendable {
    nonisolated(unsafe) private(set) static var current: Observe?

    let writer: ObserveWriter
    let ui: Int64
    let origin: UInt64
    let output: ObserveOutput
    private let detail: Settings.Observation.Detail
    private let counter = Atomic<Int64>(0)
    fileprivate let uiTurn = Atomic<Int64>(0)

    @MainActor static func start(_ options: Settings.Observation?) {
        guard let options else { return }
        precondition(current == nil)
        do {
            let session = try Observe(options: options) { message in
                ObserveReport.stderr("roc-native-macos: \(message)\n")
            } onLimit: {
                // The writer has closed SQLite and allowed time for diagnostics.
                if options.lossless { exit(1) }
            }
            current = session
            fputs("roc-native-macos: observatory recording to \(session.output.path) (\(options.detail.rawValue))\n", __stderrp)
        } catch {
            let message = (error as? ObserveOutput.Failure)?.message ?? (error as? SqliteLibrary.Failure)?.message
                ?? "The observatory could not start recording."
            fputs("roc-native-macos: \(message)\n", __stderrp)
            if options.lossless { exit(1) }
        }
    }

    init(options: Settings.Observation,
         onFailure: @escaping @Sendable (String) -> Void,
         onLimit: @escaping @Sendable () -> Void) throws {
        let output = try ObserveOutput.reserve(options.destination)
        let ui = Self.threadID()
        let origin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        self.output = output
        self.ui = ui
        self.origin = origin
        self.detail = options.detail
        do {
            let report = ObserveReport(path: output.path,
                                       limitMessage: "roc-native-macos: The observatory capture exceeded its \(options.maxMiB) MiB limit.\n",
                                       write: ObserveReport.stderr)
            self.writer = try ObserveWriter(lossless: options.lossless, report: report, makeSink: {
                try ObserveDatabase(output: output, options: options, ui: ui, origin: origin)
            }, reportFailure: onFailure, reportOutputLimit: onLimit)
        } catch {
            output.discardEmptyFile()
            throw error
        }
    }

    func stop(crashed: Bool = false, diagnostic: String? = nil) {
        let state = writer.stop(crashed: crashed, diagnostic: diagnostic)
        // A spec can finish while a lossless size limit is still being
        // reported. Its own successful exit must not hide that failure.
        if state == .outputLimit && writer.lossless && self === Self.current { exit(1) }
    }

    func nextID() -> Int64 { counter.wrappingAdd(1, ordering: .relaxed).newValue }

    func now() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - origin) }

    static func threadID() -> Int64 {
        var id: UInt64 = 0
        pthread_threadid_np(nil, &id)
        return Int64(bitPattern: id)
    }

    private func context(_ thread: Int64) -> Int64 {
        if thread == ui { return uiTurn.load(ordering: .relaxed) }
        return workerRuntimeHooks?.observedJob() ?? 0
    }

    func thread(_ name: String) {
        writer.record(.threads, ObserveRecord([Self.threadID(), now()], [name]).bytes)
    }

    func log(_ kind: String, _ message: String) {
        let thread = Self.threadID()
        writer.recordLog(kind, message, thread: thread, ui: ui, at: now(), id: nextID(), turn: context(thread))
    }

    /// Record before publishing the effect of the transition. The model
    /// owns the integer encoding and the instance's snapshot cadence.
    static func transition(_ model: String, _ instance: String, _ action: String, _ args: [Int64]) {
        current?.step(model, instance, action, args)
    }

    static func snapshot(_ model: String, _ instance: String, _ state: [Int64]) {
        current?.step(model, instance, "", state)
    }

    func handleTable(_ owner: String) -> HandleTable.Record? {
        guard detail != .summary else { return nil }
        let instance = "\(owner)-\(nextID())"
        return { [self] action, args in step("handle_table", instance, action, args) }
    }

    func step(_ model: String, _ instance: String, _ action: String, _ args: [Int64]) {
        guard detail != .summary else { return }
        let thread = Self.threadID()
        let encoded = args.map { String($0) }.joined(separator: " ")
        let record = ObserveRecord([thread, now(), context(thread)], [model, instance, action, encoded])
        writer.record(.transitions, record.bytes)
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
final class ObserveTick {
    let session: Observe
    let id: Int64
    let window: Int64
    let start: Int64
    var engineNs: Int64 = 0
    var applyNs: Int64 = 0
    var syncNs: Int64 = 0
    var layoutNs: Int64 = 0
    var effectsStarted: Int64 = 0
    var effectsCompleted: Int64 = 0
    private var turns: Int64 = 0
    private var commands: Int64 = 0

    init(_ session: Observe, window: Int64) {
        self.session = session
        self.window = window
        self.id = session.nextID()
        self.start = session.now()
    }

    func finish() {
        let row = ObserveRecord([
            session.ui, start, id, window, session.now(), engineNs, applyNs, syncNs,
            layoutNs, effectsStarted, effectsCompleted, turns, commands,
        ], [window == 0 ? "other" : "deliver"])
        session.writer.record(.ticks, row.bytes)
    }

    func beginTurn() -> Turn {
        let next = session.nextID()
        let previous = session.uiTurn.exchange(next, ordering: .relaxed)
        return Turn(id: next, previous: previous, start: session.now(), syncAtStart: syncNs)
    }

    struct Turn {
        let id: Int64
        let previous: Int64
        let start: Int64
        let syncAtStart: Int64
    }

    func finishTurn(_ turn: Turn, engineDone: Int64, event: QueuedEvent?, handles: Bool, bytes: Int, layout: Bool) {
        let end = session.now()
        session.uiTurn.store(turn.previous, ordering: .relaxed)
        let elapsed = engineDone - turn.start
        // sync includes measurement and layout. Exclude the whole interval
        // from command application so the two phases can be added.
        let applied = max(0, end - engineDone - (syncNs - turn.syncAtStart))
        engineNs += elapsed
        applyNs += applied
        turns += 1
        commands += Int64(bytes)
        let row = ObserveRecord([
            session.ui, turn.start, id, window, start, turn.id, Int64(event?.node ?? 0),
            Int64(event?.handler ?? 0), end, elapsed, applied, Int64(event?.payload.count ?? 0),
            Int64(bytes), layout ? 0 : 1,
        ], [Self.kind(event, handles: handles)])
        session.writer.record(.turns, row.bytes)
    }

    static func kind(_ event: QueuedEvent?, handles: Bool) -> String {
        guard let event else { return "mount" }
        if handles { return "handles" }
        guard event.node == Wire.effectNode else { return "event" }
        if event.handler == 0, event.service == nil {
            if event.payload.first == 254 { return "private" }
            if event.payload.first == 255 { return "opportunity" }
        }
        return "effect-answer"
    }
}

extension Host {
    func observeTick(_ window: WindowHost?) -> ObserveTick? {
        guard let session = Observe.current else { return nil }
        let previous = observation
        observation = ObserveTick(session, window: window?.observationID ?? 0)
        return previous
    }

    func endTick(_ previous: ObserveTick?) {
        guard let observation else { return }
        self.observation = previous
        observation.finish()
    }
}
