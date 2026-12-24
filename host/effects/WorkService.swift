import Foundation
import HostCore
import RocABI
import HostObserve
import RocHost
import class RocHost.Host

@MainActor
final class WorkService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(8), .byItself(184), .byItself(185)]
    let work = WorkPool()
    let context: ServiceContext
    /// By the clock of the jobs' waits, which a spec holds.
    let reports: ProgressReports
    var inFlight = InFlight.current
    /// The jobs that a quit lets finish, by their request's id.
    private var saving: [UInt64: (job: WorkJob, claim: InFlightClaim)] = [:]
    /// The claims of saves that failed in the batch that is being applied.
    private var failed: [InFlightClaim] = []

    init(_ context: ServiceContext) {
        self.context = context
        reports = ProgressReports(context, now: { zl_clock() })
    }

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
        guard progressMS == 0 || kind == 8 else { fatal("only a worker task can say how far it has come") }
        if kind == 185 { return keep(id: id, handles: handles, &r) }
        var stream: StreamQueue?
        if kind == 184 {
            let keep = r.u8()
            guard keep == 0 else { fatal("contract: a stream's keep rule \(keep) is not 0") }
            stream = StreamQueue(record: Observe.current?.stream())
        }
        startWork(id: id, handles: handles, stream, progressMS: progressMS, &r)
    }

    func allowsUpdates(_ kind: UInt16) -> Bool { kind == 184 }

    /// What `startWork` reads, up to the rule for a quit.
    func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? {
        guard kind == 8 else { return nil }
        var r = r
        r.skip(Int(r.u32()))
        r.skip(Int(r.u32()))
        r.skip(4 + 16 * handles.count(where: { HandleKind.of($0) == .file }))
        r.skip(8)
        return r.u8() == 2 ? InFlightClaim(.saving, in: inFlight) : nil
    }

    // MARK: Worker services 8, 184 and 185

    /// A stream has a byte for its keep rule before this.
    /// Work takes `task:str input:u32+bytes n:u32 record*n
    /// timeout_ms:u32 memory_mib:u32 on_quit:u8 cancel:u8 prepared:u8 rest`. The rest is nothing
    /// for 0, a job without a preparation, and `prep:str input_len:u32 input_files:u32` for 1.
    /// For 2 it is `prep:str`, and the request's first handle is the input that the host keeps.
    /// For 3 it is `why:u8`: the platform could not send the request, and a quit would have
    /// waited for its job.
    /// A file's record is its range, `start:u64 len:u64`, and any other kind has
    /// none. The handles go into the job's message here. A request that cannot
    /// have them all is refused, and moves nothing.
    func startWork(id: UInt64, handles all: [UInt64], _ stream: StreamQueue? = nil, progressMS: UInt32 = 0, _ r: inout Reader) {
        guard let request = context.requests[id]?.request else { return }
        let task = r.str()
        let input = r.raw(Int(r.u32()))
        let kept = all.first.flatMap { HandleKind.of($0) == .kept ? $0 : nil }
        let handles = kept == nil ? all : Array(all.dropFirst()), count = handles.count
        let ranges = fileRanges(of: handles, &r)
        let timeout = r.u32(), memory = Int(r.u32()), quit = r.u8(), cancel = r.u8(), flag = r.u8()
        guard memory <= 1 << 20 else { fatal("contract: a memory limit of \(memory) MiB is above 1048576") }
        guard quit == 1 || quit == 2 else { fatal("contract: work request quit policy \(quit) is not 1 or 2") }
        guard cancel == 1 || cancel == 2 else { fatal("contract: work request cancel policy \(cancel) is not 1 or 2") }
        var taskPrefix: [UInt8] = []
        Wire.putStr(&taskPrefix, task)
        let effect = context.observe(id), counts = context.requests[id]?.work
        guard (flag == 2) == (kept != nil) else { fatal("contract: work request flag \(flag) does not agree with its handles") }
        var prep: (name: String, bytes: [UInt8], source: PrepKey.Input)?
        var initLen = 0, initFiles = 0
        switch flag {
        case 0: break
        case 1:
            let name = r.str()
            (initLen, initFiles) = (Int(r.u32()), Int(r.u32()))
            guard initLen <= input.count, initFiles <= count else { fatal("contract: malformed preparation operands for worker task \(task)") }
            let bytes = Array(input[..<initLen])
            // A preparation takes files alone, so its ranges come first.
            prep = (name, bytes, .value(bytes, ranges: Array(ranges.prefix(3 * initFiles))))
        case 2:
            prep = (r.str(), keptInput(kept!).bytes, .kept(kept!))
        case 3:
            return refuseUnsent(request, saves: quit == 2, why: r.u8())
        default:
            fatal("contract: work request flag \(flag) is not 0 to 3")
        }
        let forState = Array(handles[..<initFiles]), forTask = Array(handles[initFiles...])
        if let (fault, why) = refusal(of: forTask, forState) { return refuse(request, task, saves: quit == 2, fault, why) }
        guard let taskHandles = pageHandles.send(forTask), let stateHandles = kept.map({ keptInput($0).files.again() }) ?? pageHandles.send(forState) else {
            fatal("a request names a handle with an operation in flight on the page")
        }
        let job = WorkJob(request: request, task: task, payload: taskPrefix + input[initLen...], handles: taskHandles,
                          prepared: prep.map { (PrepKey(name: $0.name, input: $0.source), PreparationInput(name: $0.name, bytes: $0.bytes, handles: stateHandles)) },
                          memoryLimit: memory == 0 ? unlimitedBytes : memory << 20, saves: quit == 2, stream: stream, progressMs: progressMS, token: effect?.token, work: counts)
        context.requests.holdPending(request)
        effect?.step(.startWork, at: job.timing?.queued)
        context.trace("work \(id) \(task): queued (\(job.handles.count) handles\(job.prepared.map { ", preparation \($0.key.name)" } ?? ""))")
        if let stream { follow(job, stream) }
        if job.saves { holdQuit(for: job) }
        submit(job, finish: cancel == 2, timeoutMs: timeout)
    }

    /// The range of each file among a request's handles, which are as many as
    /// the records it announces.
    private func fileRanges(of handles: [UInt64], _ r: inout Reader) -> [UInt64] {
        guard Int(r.u32()) == handles.count else { fatal("worker request has a different number of records and handles") }
        var ranges: [UInt64] = []
        for token in handles where HandleKind.of(token) == .file {
            let start = r.u64(), len = r.u64()
            let entry = context.resolve(token)
            guard start <= entry.size, len <= entry.size - start else { fatal("worker request has an out-of-bounds file range") }
            ranges += [token, start, len]
        }
        return ranges
    }

    private func keptInput(_ token: UInt64) -> KeptPreparationInput {
        guard let input = pageHandles.batchResource(token) as? KeptPreparationInput else { fatal("a request names kept input token \(token), which the host does not hold") }
        return input
    }

    /// Keep a preparation's input, `most:u32 input:u32+bytes n:u32 record*n`, and
    /// answer its handle, or 194 when the page keeps `most` of them.
    private func keep(id: UInt64, handles: [UInt64], _ r: inout Reader) {
        guard let flight = context.requests[id] else { return }
        let request = flight.request
        let most = Int(r.u32()), bytes = r.raw(Int(r.u32()))
        _ = fileRanges(of: handles, &r)
        let refused = refusal(of: [], handles)
        // The batch can drop the last box of a file that this names, so take it now.
        let files = refused == nil ? pageHandles.send(handles) : nil
        context.requests.holdPending(request)
        context.postAnswer(for: flight.work) { [weak self] in
            guard let self, context.requests.contains(request) else { return }
            if let (fault, why) = refused {
                context.say("roc worker fault [\(fault.name)] for a kept input: \(why)")
                return context.answer(request, tag: 11, [fault.rawValue], .last(.fault(fault.rawValue)))
            }
            guard let files else { fatal("a request to keep an input names a file that the host does not hold") }
            // An open group of answers keeps the handles that its handlers let go.
            if pageHandles.liveCount(of: .kept) >= most { context.closeAnswers() }
            guard context.requests.contains(request) else { return }
            guard pageHandles.liveCount(of: .kept) < most else { return context.answer(request, tag: 194, [0], .last(.failed)) }
            guard let box = pageHandles.mint(KeptPreparationInput(bytes: bytes, files: files), as: .kept) else {
                return context.answer(request, tag: 194, [1], .last(.failed))
            }
            context.trace("kept \(bytes.count) bytes and \(files.count) files for preparations")
            context.answer(request, tag: 193, [], handles: [box], .last(.ok))
        }
    }

    /// Until the page has had its turn for the end of the job. That turn can
    /// begin the next one, and so the quit goes on waiting.
    private func holdQuit(for job: WorkJob) {
        let claim = context.takeQuitClaim() ?? InFlightClaim(.saving, in: inFlight)
        // The page asks once more for the same as its answer to a failure, which is now
        // that of the new job. Files are not compared, so with them it is another job.
        for (old, _) in saving.values where old.isUnsaved && old.isSame(as: job) { (old.isUnsaved, job.isUnsaved) = (false, true) }
        saving[job.id] = (job, claim)
        claim.whenQuitWaits { [weak self, weak job] in
            if let self, let job { goFirst(job) }
        }
        context.requests.whenOver(job.request) { [weak self] in
            // A cancelled job that finishes can still save.
            if job.finishingClaim == nil { self?.letQuit(job) }
        }
    }

    /// Whether a quit still waits for a job.
    var isSaving: Bool { !saving.isEmpty }
    func saves(_ job: WorkJob) -> Bool { saving[job.id] != nil }

    func letQuit(_ job: WorkJob) {
        guard let claim = saving.removeValue(forKey: job.id)?.claim else { return }
        if job.isUnsaved { endFailed(claim) } else { claim.end() }
    }

    /// End the claim of a save that failed. The page takes the failure over when it gives
    /// the quit back in the same turn. The batch of that turn can say so after the command
    /// that cancels the save, so this waits for the end of the batch.
    private func endFailed(_ claim: InFlightClaim) {
        failed.append(claim)
        if !context.applying() { batchApplied() }
    }

    func batchApplied() {
        guard !failed.isEmpty else { return }
        let end: InFlight.End = context.givesQuitBack() ? .done : .failed(0)
        for claim in failed { claim.end(end) }
        failed.removeAll()
    }

    /// The app is certain to end, so the page has no further turn and no job
    /// begins. Only the jobs that run still save.
    func letQuitWithoutPage() {
        for job in work.requested.values { forgetReports(of: job) }
        for (job, _) in saving.values {
            if work.schedule.isRunning(job.id) { job.stream?.stopReading() } else { letQuit(job) }
        }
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

    /// No job saves this, so a quit counts it as failed.
    private func failToSave(_ request: ServiceRequest) {
        let claim = context.takeQuitClaim() ?? InFlightClaim(.saving, in: inFlight)
        context.requests.whenOver(request) { [weak self] in
            if let self { endFailed(claim) } else { claim.end(.failed(0)) }
        }
    }

    private func refuseUnsent(_ request: ServiceRequest, saves: Bool, why: UInt8) {
        guard saves else { fatal("contract: only a job that a quit waits for says that it was not sent") }
        failToSave(request)
        context.answer(request, tag: 195, [why], .last(.failed))
    }

    private func refuse(_ request: ServiceRequest, _ task: String, saves: Bool, _ fault: WorkFault, _ why: String) {
        if saves { failToSave(request) }
        context.say("roc worker fault [\(fault.name)] in task \"\(task)\": \(why)")
        context.answer(request, tag: 11, [fault.rawValue], .last(.fault(fault.rawValue)))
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
            return context.answer(request, tag: 11, [fault], .last(.fault(fault)))
        }
        var body: [UInt8] = []
        Wire.putU32(&body, UInt32(boxes.count))
        for box in boxes {
            // A file's snapshot. Another kind has none.
            guard let file = pageHandles.batchFile(RocBoxU64.value(of: box)) else { continue }
            Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
        }
        recordOutcome(.ok)
        context.answer(request, tag: 10, body + output, handles: boxes, .last(.ok))
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        switch line.verb {
        case "pool" where line.k == 0:
            guard let n = Int(line.fields.first ?? ""), (1...WorkerSchedule.maxLimit).contains(n) else {
                fatal("spec input: pool takes a count from 1 to \(WorkerSchedule.maxLimit)")
            }
            work.schedule.limit = n
        case "hold-answers":
            guard line.fields.isEmpty else { return .failed("hold-answers takes no arguments", nil) }
            if work.heldAnswers == nil { work.heldAnswers = HeldAnswers() }
        case "await-work" where line.fields.isEmpty && work.heldAnswers != nil:
            // The group is the same on any Mac (docs/specs.adoc, "Effects").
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
            for (name, count) in [("limit", schedule.limit), ("live", schedule.live), ("running", schedule.running), ("waiting", schedule.asleep), ("queued", schedule.waiting), ("started", counts.started), ("answered", counts.answered), ("lost", counts.lost), ("stopped", counts.stopped), ("timed-out", counts.timedOut), ("dropped", counts.dropped), ("prepared", counts.prepared), ("preempted", work.tally.preempted), ("peak-mib", work.tally.peakMib)] {
                host.emit("|\(name) \(count)")
            }
        default:
            return nil
        }
        return .next
    }
}
