/// Service results cross queues as integer tags. Only the owning main
/// actor writes author-facing lifecycle events, once it accepts a result.
enum ObserveOutcome: Int64, Sendable {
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

    static func fault(_ code: UInt8) -> Self {
        switch code {
        case 3: .lostMemory
        case 4, 5: .lostCrash
        default: .failed
        }
    }
}

/// A single use of a wire id, even when a page reloads or recycles ids.
/// Commands have no reply number and use negative capture-local ids.
struct ObservedEffect: Sendable {
    let session: Observe
    let id: Int64
    let kind: UInt16
    let key: Int64
    let instance: String

    init(_ session: Observe, id: UInt32?, kind: UInt16) {
        self.session = session
        key = session.nextID()
        self.id = id.map { Int64($0) } ?? -key
        self.kind = kind
        instance = "effect-\(key)"
    }

    func now() -> Int64 { session.now() }

    enum Event: String, Sendable {
        case requested, queued, started, progress, completed, delivered, cancelled
        case timedOut = "timed-out"
    }

    @MainActor
    func record(_ event: Event, at: Int64? = nil, turn: Int64 = 0, bytes: Int = 0, outcome: ObserveOutcome? = nil) {
        let row = ObserveRecord([
            session.ui, at ?? now(), session.nextID(), id, Int64(kind), turn, Int64(bytes),
        ], [event.rawValue, outcome?.name ?? ""])
        session.writer.record(.effects, row.bytes)
    }

    enum Span: String, Sendable {
        case job = "effect-job"
        case roc = "roc-work"
    }

    func span(_ kind: Span, thread: Int64, start: Int64, end: Int64) {
        let row = ObserveRecord([thread, start, session.nextID(), id, end], [kind.rawValue])
        session.writer.record(.spans, row.bytes)
    }

    @MainActor
    func workerJob(thread: Int64, task: String, queued: Int64, started: Int64, ended: Int64,
                   waited: Bool, run: Int64, outcome: ObserveOutcome) {
        let row = ObserveRecord([
            thread, queued, key, id, started, ended, run,
        ], [ObserveRecord.label(task), waited ? "cpu" : "none", outcome.name])
        session.writer.record(.workerJobs, row.bytes)
    }
}

extension ObserveTick {
    /// Record a pass even when the dirty check chose the cheap path.
    @discardableResult
    func recordSync(window: Int64, start: Int64, end: Int64, turns: Int, bytes: Int,
                    changed: Int, structure: Int, removed: Int, full: Bool, mount: Bool,
                    arrange: Int64, layout: Int64, paths: String, work: WorkCounters) -> Int64 {
        let sync = session.nextID()
        arrangeNs += arrange
        var row = ObserveRecord([
            session.ui, start, sync, id, window, end, Int64(turns), Int64(bytes), Int64(changed),
            Int64(structure), Int64(removed), full ? 1 : 0, mount ? 1 : 0, arrange, layout,
            self.start, self.window,
        ], [paths])
        // The sync and its work must survive or be dropped together.
        for op in WorkOp.allCases where work[op] > 0 {
            Wire.putI64(&row.bytes, Int64(op.rawValue))
            Wire.putI64(&row.bytes, work[op])
        }
        session.writer.record(.syncs, row.bytes)
        return sync
    }

    func recordCommand(turn: Int64, opcode: UInt8, count: Int, bytes: Int) {
        guard session.recordsCommands else { return }
        let row = ObserveRecord([session.ui, session.now(), turn, Int64(opcode), Int64(count), Int64(bytes)])
        session.recordCommand(row.bytes)
    }
}
