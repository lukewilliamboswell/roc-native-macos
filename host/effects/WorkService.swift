import Foundation

@MainActor
final class WorkService: ServiceHandler {
    let kinds: [UInt16] = [8]
    let work = WorkPool()
    let context: ServiceContext

    init(_ context: ServiceContext) { self.context = context }

    var jobsInFlight: Int { work.jobs.count }
    var jobSummary: String { work.summary }
    var pageHandles: HandleTable { context.pageHandles }

    func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard progressMS == 0 else { fatal("a worker request expects no progress") }
        startWork(id: id, handles: handles, &r)
    }

    // MARK: Worker service 8

    /// Work takes `task:str input:u32+bytes n:u32 (start:u64 len:u64)*n
    /// timeout_ms:u32 cancel:u8 prepared:u8 [prep:str input_len:u32 input_files:u32]`.
    /// Resolve the envelope's handles now and send the files as `FileEntry`s.
    func startWork(id: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard let request = context.requests[id]?.request else { return }
        let task = r.str()
        let input = r.raw(Int(r.u32()))
        let count = Int(r.u32())
        guard count == handles.count else { fatal("worker request has a different number of file ranges and handles") }
        var files: [FileEntry] = []
        var ranges: [UInt64] = []
        for token in handles {
            let start = r.u64(), len = r.u64()
            let entry = context.resolve(token)
            guard start <= entry.size, len <= entry.size - start else { fatal("worker request has an out-of-bounds file range") }
            files.append(entry)
            ranges += [token, start, len]
        }
        let timeout = min(r.u32(), WorkPool.maxTimeoutMs), cancel = r.u8(), flag = r.u8()
        guard cancel == 1 || cancel == 2 else { fatal("contract: work request cancel policy \(cancel) is not 1 or 2") }
        var taskPrefix: [UInt8] = []
        Wire.putStr(&taskPrefix, task)
        let effect = context.observe(id)
        let job: WorkJob
        switch flag {
        case 0:
            job = WorkJob(request: request, task: task, payload: taskPrefix + input, files: files, prepared: nil, finish: cancel == 2, timeoutMs: timeout, token: effect?.token)
        case 1:
            let prep = r.str()
            let initLen = Int(r.u32()), initFiles = Int(r.u32())
            guard initLen <= input.count, initFiles <= count else { fatal("contract: malformed preparation operands for worker task \(task)") }
            let initBytes = Array(input[..<initLen])
            let key = PrepKey(name: prep, initBytes: initBytes, ranges: Array(ranges[..<(3 * initFiles)]))
            var prepPayload: [UInt8] = []
            Wire.putStr(&prepPayload, prep)
            prepPayload += initBytes
            job = WorkJob(request: request, task: task, payload: taskPrefix + input[initLen...], files: Array(files[initFiles...]),
                          prepared: (key, prepPayload, Array(files[..<initFiles])), finish: cancel == 2, timeoutMs: timeout, token: effect?.token)
        default:
            fatal("contract: work request flag \(flag) is not 0 or 1")
        }
        context.requests.holdPending(request)
        work.jobs[id] = job
        if timeout > 0 {
            let timer = Timer(timeInterval: Double(timeout) / 1000, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.timedOut(job) }
            }
            RunLoop.main.add(timer, forMode: .common)
            job.timer = timer
        }
        work.queue.append(job)
        effect?.step(.startWork, at: job.timing?.queued)
        context.trace("work \(id) \(task): queued (\(job.files.count) files\(job.prepared.map { ", preparation \($0.key.name)" } ?? ""))")
        // After the batch: a CANCEL later in it still wins over a free worker.
        pumpSoon()
    }

    /// Deliver a job's output and snapshots. Any boxes minted before a
    /// cancellation belong to the frame until it reaches Roc.
    func deliverWork(_ request: ServiceRequest, _ output: [UInt8], _ files: [FileEntry],
                     recordOutcome: (ObserveOutcome) -> Void = { _ in }) {
        guard context.requests.contains(request) else {
            recordOutcome(.cancelled)
            return
        }
        let free = pageHandles.free(of: .file)
        // The page may reject files after the worker's guarded call completes.
        // Record the page outcome before the answer can synchronously enter Roc.
        guard free >= files.count else {
            let fault = WorkFault.resourceLimit.rawValue
            recordOutcome(.fault(fault))
            context.say("roc worker fault [resource_limit] in work \(request.id): the job answered with \(files.count) files and the page has room for \(free)")
            return context.answer(request, tag: 11, [fault], last: true)
        }
        var body: [UInt8] = []
        Wire.putU32(&body, UInt32(files.count))
        var boxes: [UnsafeMutableRawPointer] = []
        for file in files {
            boxes.append(pageHandles.mint(file, as: .file)!)
            Wire.putU64(&body, file.size); Wire.putStr(&body, file.name); Wire.putStr(&body, file.mime)
        }
        recordOutcome(.ok)
        context.answer(request, tag: 10, body + output, handles: boxes, last: true)
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        switch line.verb {
        case "pool" where line.k == 0:
            guard let n = Int(line.fields.first ?? ""), n >= 1 else { fatal("spec input: pool needs a count") }
            work.limit = n
        case "hold-worker-replies" where line.k > 0:
            guard line.fields.isEmpty else { return .failed("hold-worker-replies takes no arguments", nil) }
            if work.heldReplies == nil { work.heldReplies = [] }
        case "await-work" where work.heldReplies != nil:
            // Keep the hold active while draining so no new reply can overtake these.
            while let (worker, reply) = work.heldReplies?.first {
                work.heldReplies?.removeFirst()
                workerReplied(worker, reply, releasingHeld: true)
            }
            work.heldReplies = nil
            return .awaitWork
        case "workers" where line.k > 0:
            let running = work.slots.filter { $0.job != nil }.count
            host.emit("@\(line.k) obs")
            for (name, count) in [("limit", work.limit), ("live", work.slots.count), ("running", running), ("queued", work.queue.count), ("started", work.spawned), ("answered", work.answered), ("lost", work.lost), ("stopped", work.stopped), ("timed-out", work.timedOut), ("dropped", work.dropped)] {
                host.emit("|\(name) \(count)")
            }
        default:
            return nil
        }
        return .next
    }
}
