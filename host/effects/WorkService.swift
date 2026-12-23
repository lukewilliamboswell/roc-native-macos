import Foundation
import HostCore
import HostObserve
import RocHost
import class RocHost.Host

@MainActor
final class WorkService: ServiceHandler {
    let kinds: [UInt16] = [8, 184]
    let work = WorkPool()
    let context: ServiceContext

    init(_ context: ServiceContext) { self.context = context }

    var jobsInFlight: Int { work.requested.count }
    func updatedJobSummary() -> String {
        heedWaits()
        return work.summary
    }
    var pageHandles: HandleTable { context.pageHandles }

    func takeWork(into counts: inout WorkCounters) {
        counts.wakeWithoutTurn += work.idleWakes
        work.idleWakes = 0
    }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard progressMS == 0 else { fatal("a worker request expects no progress") }
        var stream: StreamQueue?
        if kind == 184 {
            let keep = r.u8()
            guard keep == 0 else { fatal("contract: a stream's keep rule \(keep) is not 0") }
            stream = StreamQueue(record: Observe.current?.stream())
        }
        startWork(id: id, handles: handles, stream, &r)
    }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 184 }

    // MARK: Worker services 8 and 184

    /// A stream has a byte for its keep rule before this.
    /// Work takes `task:str input:u32+bytes n:u32 record*n
    /// timeout_ms:u32 memory_mib:u32 cancel:u8 prepared:u8 [prep:str input_len:u32 input_files:u32]`.
    /// A file's record is its range, `start:u64 len:u64`, and any other kind has
    /// none. The handles go into the job's message here. A request that cannot
    /// have them all is refused, and moves nothing.
    func startWork(id: UInt64, handles: [UInt64], _ stream: StreamQueue? = nil, _ r: inout Reader) {
        guard let request = context.requests[id]?.request else { return }
        let task = r.str()
        let input = r.raw(Int(r.u32()))
        let count = Int(r.u32())
        guard count == handles.count else { fatal("worker request has a different number of records and handles") }
        var ranges: [UInt64] = []
        for token in handles where HandleKind.of(token) == .file {
            let start = r.u64(), len = r.u64()
            let entry = context.resolve(token)
            guard start <= entry.size, len <= entry.size - start else { fatal("worker request has an out-of-bounds file range") }
            ranges += [token, start, len]
        }
        let timeout = min(r.u32(), WorkPool.maxTimeoutMs), memory = Int(r.u32()), cancel = r.u8(), flag = r.u8()
        guard memory <= 1 << 20 else { fatal("contract: a memory limit of \(memory) MiB is above 1048576") }
        guard cancel == 1 || cancel == 2 else { fatal("contract: work request cancel policy \(cancel) is not 1 or 2") }
        var taskPrefix: [UInt8] = []
        Wire.putStr(&taskPrefix, task)
        let effect = context.observe(id), counts = context.requests[id]?.work
        var prep: (key: PrepKey, prepare: [UInt8])?
        var initLen = 0, initFiles = 0
        switch flag {
        case 0: break
        case 1:
            let name = r.str()
            (initLen, initFiles) = (Int(r.u32()), Int(r.u32()))
            guard initLen <= input.count, initFiles <= count else { fatal("contract: malformed preparation operands for worker task \(task)") }
            let initBytes = Array(input[..<initLen])
            var prepPayload: [UInt8] = []
            Wire.putStr(&prepPayload, name)
            // A preparation takes files alone, so its ranges come first.
            prep = (PrepKey(name: name, initBytes: initBytes, ranges: Array(ranges.prefix(3 * initFiles))), prepPayload + initBytes)
        default:
            fatal("contract: work request flag \(flag) is not 0 or 1")
        }
        let forState = Array(handles[..<initFiles]), forTask = Array(handles[initFiles...])
        if let (fault, why) = refusal(of: forTask, forState) { return refuse(request, task, fault, why) }
        guard let taskHandles = pageHandles.send(forTask), let stateHandles = pageHandles.send(forState) else {
            fatal("a request names a handle with an operation in flight on the page")
        }
        let job = WorkJob(request: request, task: task, payload: taskPrefix + input[initLen...], handles: taskHandles,
                          prepared: prep.map { ($0.key, $0.prepare, stateHandles) },
                          memoryLimit: memory == 0 ? unlimitedBytes : memory << 20, stream: stream, token: effect?.token, work: counts)
        context.requests.holdPending(request)
        effect?.step(.startWork, at: job.timing?.queued)
        context.trace("work \(id) \(task): queued (\(job.handles.count) handles\(job.prepared.map { ", preparation \($0.key.name)" } ?? ""))")
        if let stream { follow(job, stream) }
        submit(job, finish: cancel == 2, timeoutMs: timeout)
    }

    /// Why no job can take these handles, before any of them moves.
    private func refusal(of forTask: [UInt64], _ forState: [UInt64]) -> (WorkFault, String)? {
        let moving = (forTask + forState).filter { HandleKind.of($0)?.sending == .moves }
        if !pageHandles.holdsEach(of: moving) {
            return (.handleUnavailable, "the request has a handle twice, or one that an earlier request took")
        }
        if forState.contains(where: { HandleKind.of($0)?.sending == .moves }) {
            return (.exclusiveInPreparation, "a preparation keeps its state after the job, so it cannot take a handle that moves")
        }
        let wanted = Dictionary(grouping: moving) { HandleKind.of($0)! }
        for (kind, tokens) in wanted where tokens.count > kind.perJob {
            return (.tooManyHandles, "the request has \(tokens.count) handles of kind \(kind.name), and a job can hold \(kind.perJob)")
        }
        return nil
    }

    private func refuse(_ request: ServiceRequest, _ task: String, _ fault: WorkFault, _ why: String) {
        context.say("roc worker fault [\(fault.name)] in task \"\(task)\": \(why)")
        context.answer(request, tag: 11, [fault.rawValue], last: true)
    }

    /// Deliver a job's output and snapshots. Any boxes minted before a
    /// cancellation belong to the frame until it reaches Roc.
    func deliverWork(_ request: ServiceRequest, _ output: [UInt8], _ handles: SentHandles,
                     recordOutcome: (ObserveOutcome) -> Void = { _ in }) {
        // An open group of answers keeps the handles that its handlers let go.
        // An answer in it can cancel this request.
        if !pageHandles.hasRoom(for: handles) { context.closeAnswers() }
        guard context.requests.contains(request) else {
            recordOutcome(.cancelled)
            return
        }
        // The page may have no room after the worker's guarded call completes.
        // Record the page outcome before the answer can synchronously enter Roc.
        guard let boxes = pageHandles.receive(handles) else {
            let fault = WorkFault.resourceLimit.rawValue
            recordOutcome(.fault(fault))
            context.say("roc worker fault [resource_limit] in work \(request.id): the job answered with \(handles.count) handles and the page has no room for them")
            return context.answer(request, tag: 11, [fault], last: true)
        }
        var body: [UInt8] = []
        Wire.putU32(&body, UInt32(boxes.count))
        for box in boxes {
            // A file's snapshot. Another kind has none.
            guard let file = pageHandles.batchFile(RocBoxU64.value(of: box)) else { continue }
            Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
        }
        recordOutcome(.ok)
        context.answer(request, tag: 10, body + output, handles: boxes, last: true)
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        switch line.verb {
        case "pool" where line.k == 0:
            guard let n = Int(line.fields.first ?? ""), (1...WorkerSchedule.maxLimit).contains(n) else {
                fatal("spec input: pool takes a count from 1 to \(WorkerSchedule.maxLimit)")
            }
            work.schedule.limit = n
        case "hold-worker-replies":
            guard line.fields.isEmpty else { return .failed("hold-worker-replies takes no arguments", nil) }
            if work.heldAnswers == nil { work.heldAnswers = HeldAnswers() }
        case "await-work" where work.heldAnswers != nil:
            // Every job has answered first, so the group is the same on any Mac.
            return .later { [weak self, weak host] in
                guard let self, let host else { return .awaitWork }
                let end = await answersAreHeld()
                guard end == .held else {
                    let why = end == .waitsForClock ? Host.onlyClockIsLeftText : "worker jobs were still running after 30 s, while the spec held their answers"
                    return .failed("\(why): \(work.summary)", nil)
                }
                releaseHeldAnswers { host.answeringTogether(limit: .max, $0) }
                return .awaitWork
            }
        case "workers" where line.k > 0:
            heedWaits()
            let schedule = work.schedule, counts = work.counts
            host.emit("@\(line.k) obs")
            for (name, count) in [("limit", schedule.limit), ("live", schedule.live), ("running", schedule.running), ("waiting", schedule.asleep), ("queued", schedule.waiting), ("started", counts.started), ("answered", counts.answered), ("lost", counts.lost), ("stopped", counts.stopped), ("timed-out", counts.timedOut), ("dropped", counts.dropped), ("peak-mib", work.memory.peakMib)] {
                host.emit("|\(name) \(count)")
            }
        default:
            return nil
        }
        return .next
    }
}
