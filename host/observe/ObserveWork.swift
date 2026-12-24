import HostCore

/// Service results cross queues as integer tags. Only the owning main
/// actor writes author-facing lifecycle events, once it accepts a result.
package enum ObserveOutcome: Int64, Sendable {
    case ok, cancelled, timeout, failed, lostCrash, lostMemory

    var name: String {
        switch self {
        case .ok: "ok"
        case .cancelled: "cancelled"
        case .timeout: "timeout"
        case .failed: "failed"
        case .lostCrash: "lost-crash"
        case .lostMemory: "lost-memory"
        }
    }

    package static func fault(_ code: UInt8) -> Self {
        switch code {
        case 3: .lostMemory
        case 4, 5: .lostCrash
        default: .failed
        }
    }
}

/// One request of the capture. A page that reloads counts its request ids again.
/// Commands have no reply number and use negative capture-local ids.
package struct ObservedEffect: Sendable {
    package let session: Observe
    let id: Int64
    package let kind: UInt16
    package let key: Int64
    let instance: String
    package let requestCapture: ServiceRequestCapture?

    init(_ session: Observe, id: UInt64?, kind: UInt16, request: ServiceRequest? = nil, allowsUpdates: Bool = false) {
        self.session = session
        let key = session.nextID()
        self.key = key
        self.id = id.map { Int64($0) } ?? -key
        self.kind = kind
        instance = "effect-\(key)"
        requestCapture = request.flatMap {
            session.requestCapture(key: key, request: $0, kind: kind, allowsUpdates: allowsUpdates)
        }
    }

    /// A request that waits for a slot has no id yet. Its records have the number
    /// of its ticket, above every id.
    init(_ session: Observe, ticket: UInt64, kind: UInt16) {
        self.session = session
        key = session.nextID()
        id = Self.firstTicket + Int64(ticket)
        self.kind = kind
        instance = "effect-\(key)"
        requestCapture = nil
    }

    /// The same request, now that it is sent and has its id.
    init(sending waited: ObservedEffect, request: ServiceRequest, allowsUpdates: Bool) {
        (session, key, id, kind, instance) = (waited.session, waited.key, Int64(request.id), waited.kind, waited.instance)
        requestCapture = session.requestCapture(key: key, request: request, kind: kind, allowsUpdates: allowsUpdates)
    }

    /// The kind as the models have it, to which a request that sends a file is an HTTP request.
    var modelled: UInt16 { Self.modelled(kind) }
    static func modelled(_ kind: UInt16) -> UInt16 { kind == 12 ? 1 : kind }

    private static let firstTicket: Int64 = 1 << 52

    package func now() -> Int64 { session.now() }

    enum Event: String, Sendable {
        case waiting, requested, queued, started, progress, completed, delivered, cancelled
        case timedOut = "timed-out"
    }

    /// `thread` is nil for the main thread.
    func record(_ event: Event, thread: Int64? = nil, at: Int64? = nil, turn: Int64 = 0, bytes: Int = 0,
                outcome: ObserveOutcome? = nil) {
        let row = ObserveRecord([
            thread ?? session.ui, at ?? now(), session.nextID(), id, Int64(kind), turn, Int64(bytes), key,
        ], [event.rawValue, outcome?.name ?? ""])
        session.writer.record(.effects, row.bytes)
    }

    /// From any thread, since the last to work for the request records it.
    package func recordWork(_ part: RequestWork.Part, _ work: WorkCounters) {
        var row = ObserveRecord([session.ui, now(), key], [part.rawValue])
        row.put(work)
        session.writer.record(.requestWork, row.bytes)
    }

    package enum Span: String, Sendable {
        case job = "effect-job"
        case roc = "roc-work"
        case databaseBusy = "database-busy"
    }

    package func span(_ kind: Span, thread: Int64, start: Int64, end: Int64) {
        let row = ObserveRecord([thread, start, session.nextID(), id, end], [kind.rawValue])
        session.writer.record(.spans, row.bytes)
    }

    @MainActor
    package func workerJob(thread: Int64, task: String, queued: Int64, started: Int64, ended: Int64,
                   waited: Bool, run: Int64, cpu: Int64 = 0, waits: Int64 = 0, tries: Int64 = 0,
                   slices: (gaveWay: Int64, refusals: Int64, ready: Int64) = (0, 0, 0),
                   stop: (requested: Int64, done: Int64?)? = nil, outcome: ObserveOutcome,
                   work: AllocationCost = .none, prepare: AllocationCost = .none,
                   memory: (limit: Int64, peak: Int64, kept: Int64) = (0, 0, 0)) {
        let row = ObserveRecord([
            thread, queued, key, id, started, ended, run, cpu,
            work.calls, work.bytes, prepare.calls, prepare.bytes, waits, stop?.requested ?? -1, stop?.done ?? -1, tries,
            memory.limit, memory.peak, memory.kept, slices.gaveWay, slices.refusals, slices.ready,
        ], [ObserveRecord.label(task), waited ? "cpu" : "none", outcome.name])
        session.writer.record(.workerJobs, row.bytes)
    }
}

extension Observe {
    /// Work away from the main thread that belongs to no request.
    package enum HostSpan: String, Sendable {
        case audioStart = "audio-start"
        case metalSetup = "metal-setup"
        case shaderCompile = "shader-compile"
        case pictureDecode = "picture-decode"
        case databaseClose = "database-close"
        case pictureDraw = "picture-draw"
    }

    package func measure<T>(_ span: HostSpan, _ work: () throws -> T) rethrows -> T {
        let start = now()
        defer { record(span, from: start) }
        return try work()
    }

    package func record(_ span: HostSpan, from start: Int64, arg: Int64 = 0) {
        writer.record(.spans, ObserveRecord([Observe.threadID(), start, nextID(), arg, now()], [span.rawValue]).bytes)
    }
}

extension ObserveTick {
    /// Record a pass even when the dirty check chose the cheap path.
    @discardableResult
    package func recordSync(window: Int64, start: Int64, end: Int64, turns: Int, bytes: Int,
                    changed: Int, structure: Int, removed: Int, full: Bool, mount: Bool,
                    arrange: Int64, layout: Int64, paths: String, views: Int64, work: WorkCounters) -> Int64 {
        let sync = session.nextID()
        arrangeNs += arrange
        var row = ObserveRecord([
            session.ui, start, sync, id, window, end, Int64(turns), Int64(bytes), Int64(changed),
            Int64(structure), Int64(removed), full ? 1 : 0, mount ? 1 : 0, arrange, layout,
            self.start, self.window, views,
        ], [paths])
        // The sync and its work must survive or be dropped together.
        row.put(work)
        session.writer.record(.syncs, row.bytes)
        if let input { session.runLoop?.sync(input: input, window: window, id: sync, at: end) }
        return sync
    }

    func recordCommand(turn: Int64, opcode: UInt8, count: Int, bytes: Int) {
        guard session.recordsCommands else { return }
        let row = ObserveRecord([session.ui, session.now(), turn, Int64(opcode), Int64(count), Int64(bytes)])
        session.recordCommand(row.bytes)
    }
}

extension Observe {
    /// Work between updates has no sync to join, so it has its own rows.
    package func recordIdle(window: Int64, work: WorkCounters) {
        for op in WorkBudget.idle where work[op] > 0 { recordIdle(window: window, op, work[op]) }
    }

    /// No update of the window follows its close.
    package func recordClose(window: Int64) { recordIdle(window: window, .windowClose, 1) }

    private func recordIdle(window: Int64, _ op: WorkOp, _ count: Int64) {
        writer.record(.idleWork, ObserveRecord([ui, now(), nextID(), window, count], [op.name]).bytes)
    }
}

extension Observe {
    /// Which views asked for a new size in an update, or outside one.
    package func recordSizeRequests(window: Int64, sync: Int64 = 0, at: Int64, _ askers: [(path: String, view: String, count: Int64)]) {
        for asker in askers {
            let row = ObserveRecord([ui, at, nextID(), window, sync, asker.count], [asker.path, asker.view])
            writer.record(.sizeRequests, row.bytes)
        }
    }
}

/// One limiter across windows and reloads. When there is no SQLite session
/// a local sequence still identifies the pass in a live diagnostic.
@MainActor
package final class WorkSentry {
    package private(set) static var current: WorkSentry?
    private var limiter = WorkBudget.Limiter()
    private var sequence: Int64 = 0

    static func start() {
        precondition(current == nil)
        current = WorkSentry()
    }

    /// A sentence for the author about something that no count shows.
    package func tell(_ sentence: String) { ObserveReport.stderr("roc-native-macos: \(sentence)\n") }

    package func report(id: Int64?, changed: Int, removed: Int, mount: Bool, paths: [String], duration: Int64, views: Int64, work: WorkCounters) {
        if id == nil { sequence += 1 }
        let findings = WorkBudget.judge(work, changed: Int64(changed), removed: Int64(removed), views: views, mount: mount)
        guard let worst = findings.max(by: { $0.value < $1.value }),
              let held = limiter.report(at: HostClock.now(), count: findings.count) else { return }
        var line = "roc-native-macos: budget: sync \(id ?? sequence) changed \(changed) node"
        if changed != 1 { line += "s" }
        line += ", \(worst.op.name) \(ObserveSummary.grouped(worst.value)) (allowed \(ObserveSummary.grouped(worst.allowance)))"
        line += ", \(ObserveSummary.milliseconds(duration))"
        if held != 0 { line += ", \(held) held back" }
        if !paths.isEmpty { line += "  " + paths.joined(separator: ", ") }
        ObserveReport.stderr(line + "\n")
    }
}
