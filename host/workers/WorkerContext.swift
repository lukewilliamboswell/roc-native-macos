import Foundation
import HostCore
import HostObserve
import RocABI
import RocHost
import Synchronization

/// Protocol status bytes shared across worker hosted functions (docs/wire-numbers.adoc).
enum WorkerAnswer {
    static let wrongContext: UInt8 = 254
    static let notGranted: UInt8 = 253
    static let closed: UInt8 = 48

    static func number(_ status: UInt8, _ value: Int) -> [UInt8] {
        var bytes = [status]
        Wire.putU64(&bytes, UInt64(value))
        return bytes
    }
}

/// The platform's hosted functions, which glue/SwiftGlue.roc exports as the
/// `roc_task_*` symbols. Each family adds its own in Hosted<Family>.swift. A
/// function that the glue declares and no family has is a compile error.
enum RocHosted: RocHostedFunctions {}

/// Install the worker routes before an instance can call into Roc. Keep
/// all references to the worker context on this side of the boundary.
@_cdecl("roc_grant_register_workers")
nonisolated func rocGrantRegisterWorkers() -> UInt8 {
    let result = Grants.register(.workers, teardownOrder: 3, WorkService.init)
    if result == 0 { MainActor.assumeIsolated { installWorkerHooks() } }
    return result
}

@MainActor
func installWorkerHooks() {
    precondition(Thread.isMainThread && workerRuntimeHooks == nil)
    waits_install(zl_waits())
    JobSystem.markOrigin = zl_clock()
    JobTimes.waits = { zl_clock() }
    workerRuntimeHooks = WorkerRuntimeHooks(
        hosted: RocHosted.self,
        allocate: { size, alignment in WorkerContext.current?.allocate(size, alignment) },
        deallocate: { ptr in
            guard let context = WorkerContext.current else { return false }
            context.deallocate(ptr)
            return true
        },
        reallocate: { ptr, size, alignment in WorkerContext.current?.reallocate(ptr, size, alignment) },
        checkStop: { WorkerContext.current?.checkStop() },
        observedJob: { WorkerContext.current?.pointee.observedJob ?? 0 },
        flushHandleTraces: { WorkerContext.current?.pointee.thread.table.flushRouteTraces(mayWait: false) },
        fault: { isExpect, bytes, length in
            guard let context = WorkerContext.current, context.pointee.inCall else { return }
            context.fault(isExpect ? .expectFailed : nil, bytes, length)
        }
    )
}

/// The bytes before each allocation of a worker instance: the links of its
/// heap list (previous, next), the size Roc asked for and the distance from
/// the allocation's start to what Roc sees. Roc never sees them.
private let linkBytes = 32

/// The limit of a job whose task sets none. It leaves room to add to it.
let unlimitedBytes = Int.max >> 1

/// The most diagnostic text a fault keeps.
let messageCapacity = 512

/// One instance's state for the runtime symbols, in memory of its own so
/// they reach it with plain loads (no reference counting on the hot path).
/// Only its coroutine touches it, except `stop`, which the main thread sets
/// to ask a running job to stop.
struct WorkerContext {
    /// The current guarded call's jump point.
    var jump: UnsafeMutablePointer<jmp_buf>
    /// A guarded call is running: a fault may unwind it.
    var inCall = false
    /// That call is a task's job, which may wait.
    var mayWait = false
    /// The running job in the schedule.
    var job: UInt64 = 0
    var observedJob: Int64 = 0
    var detailProducer: ObserveDetailProducer?
    /// The newest live allocation's link; the heap is a doubly linked list.
    var head: UnsafeMutableRawPointer? = nil
    var liveBytes = 0
    var peakLiveBytes = 0
    var liveCount = 0
    /// The most bytes that the job may have live, and the most that it had. A
    /// block that grows counts at its new size alone. `otherBytes` was live before
    /// the job and isn't its own, so the limit is above it and the peak counts it.
    var limitBytes = unlimitedBytes
    var jobPeakBytes = 0
    var otherBytes = 0
    /// Set where the job passed its limit, also when it could not unwind there.
    /// The peak then has the size that it asked for.
    var passedLimit = false
    var allocations = AllocTally()
    /// The running job's clocks and random bytes.
    var system = JobSystem()
    /// Set (non-zero) by the main thread when the job is stopped. Read on
    /// every allocation and hosted call. A stale read only delays the stop.
    var stop: UnsafeMutablePointer<Atomic<UInt8>>
    /// Why the last call unwound: 0 when it was stopped, else a `WorkFault`.
    var fault: UInt8 = 0
    var message: UnsafeMutablePointer<UInt8>
    var messageLength = 0
    /// The instance's handle table, as `roc_dealloc` checks an address.
    var tableStart: UnsafeMutableRawPointer
    var tableBytes = 0
    /// The `WorkerThread` that owns this context, unretained.
    var worker: UnsafeMutableRawPointer

    var thread: WorkerThread { Unmanaged<WorkerThread>.fromOpaque(worker).takeUnretainedValue() }

    /// The context of the coroutine that runs here, or nil outside a worker.
    /// The coroutine can wake on another thread, so the runtime keeps this.
    static var current: UnsafeMutablePointer<WorkerContext>? {
        zl_current()?.assumingMemoryBound(to: WorkerContext.self)
    }

    /// In a hosted function: the running job's context. Outside a job a
    /// hosted effect is the caller's contract error, as in roc-signals: on
    /// the page's instance it stops the app.
    ///
    /// A function that uses a handle names it with `job(_:uses:as:)` instead.
    static func job(_ effect: String) -> UnsafeMutablePointer<WorkerContext> {
        let context = running(effect)
        context.pointee.thread.table.closeDropped()
        return context
    }

    /// The same for a function that uses a handle of a kind that moves. The
    /// resource stays open until the function calls `unpin`, also when this
    /// call was Roc's last use of the box. Nil means that the job's state sent
    /// the handle away before. The function then answers `Closed`.
    static func job(_ effect: String, uses token: UInt64, as kind: HandleKind) -> (UnsafeMutablePointer<WorkerContext>, HostResource?) {
        let context = running(effect)
        return (context, context.pin(token, as: kind))
    }

    /// The running task's context, for a function that can take its time. Nil on
    /// the page and in a preparation, where the function answers `WrongContext`.
    static func task() -> UnsafeMutablePointer<WorkerContext>? {
        guard let context = current, context.pointee.inCall, context.pointee.mayWait else { return nil }
        return context
    }

    /// A hosted function's answer where no task runs: in a preparation, or on the page.
    static func answer(_ bytes: [UInt8]) -> RocList { current?.list(bytes) ?? .ownedBytes(bytes) }

    /// The same for a function that asks for something the job then waits for.
    /// A preparation can't wait.
    static func waitingJob(_ effect: String, releasing list: RocList) -> UnsafeMutablePointer<WorkerContext> {
        let context = job(effect)
        if context.pointee.mayWait { return context }
        list.releaseBytes()
        context.fault(.contract, "contract: a preparation can't wait for a stored file or an asset; call Files.store!, Files.stored!, Files.remove! or Files.asset! in the task's job")
    }

    private static func running(_ effect: String) -> UnsafeMutablePointer<WorkerContext> {
        guard let context = current, context.pointee.inCall else {
            fatal("contract: \(effect) is a worker effect and ran outside a job; only a worker task's job (Worker.task) may call it")
        }
        context.checkStop()
        return context
    }
}

extension UnsafeMutablePointer where Pointee == WorkerContext {
    /// Start a hosted function's operation on a handle, then close what else
    /// Roc dropped. Nil means that the handle moved away, and there is no
    /// operation to end. A slot is free only after Roc dropped its box, so a
    /// stale token is a mistake in the module that made the call.
    func pin(_ token: UInt64, as kind: HandleKind?) -> HostResource? {
        let table = pointee.thread.table
        let resource = kind.flatMap { table.pin(token, as: $0) }
        if resource != nil || HandleKind.of(token) == kind && table.hasMoved(token) {
            table.closeDropped()
            return resource
        }
        fault(.contract, "contract: a hosted call names a handle that is closed; its module must read the token for this call, with no other hosted call in between")
    }

    /// `roc_alloc` in a worker: from the instance's heap.
    func allocate(_ size: Int, _ alignment: Int, mayStop: Bool = true) -> UnsafeMutableRawPointer {
        let counting = Settings.countAllocations
        let block = linkBlock(size, alignment, counting: counting, mayStop: mayStop)
        if counting { pointee.allocations.allocate(size) }
        noteAllocation(.alloc, block, bytes: size)
        return block
    }

    /// Give Roc a hosted function's answer. No stop unwinds here, because that
    /// would leave the Swift array behind. Roc's next allocation or hosted call
    /// sees the stop. A job that passes its limit here ends there too.
    func list(_ bytes: [UInt8]) -> RocList {
        .ownedBytes(bytes) { size, alignment in allocate(size, alignment, mayStop: false) }
    }

    /// A list of `count` bytes, more than none, that `fill` writes in place.
    func list(count: Int, fill: (UnsafeMutableRawBufferPointer) -> Void) -> RocList {
        let header = MemoryLayout<Int>.size
        let base = allocate(header + count, header, mayStop: false)
        base.storeBytes(of: 1, as: Int.self)
        fill(UnsafeMutableRawBufferPointer(start: base + header, count: count))
        return RocList(elements: base + header, length: count, capacity_or_alloc_ptr: count << 1)
    }

    /// Count a job's memory. It uses what its instance holds now, or else has
    /// its limit on top of that.
    func beginJob(limit: Int, usesHeld: Bool = true) {
        pointee.otherBytes = usesHeld ? 0 : pointee.liveBytes
        pointee.limitBytes = pointee.otherBytes + limit
        pointee.jobPeakBytes = pointee.liveBytes
        pointee.passedLimit = false
    }

    /// The most that the job had live, or asked for as it passed its limit.
    var jobPeak: Int { pointee.jobPeakBytes - pointee.otherBytes }

    /// Whether this many bytes more stay within the job's limit.
    func hasRoom(for bytes: Int) -> Bool {
        if bytes <= pointee.limitBytes - pointee.liveBytes { return true }
        notePassed(by: bytes)
        return false
    }

    /// End the job here if this many bytes more pass its limit.
    func reserve(_ bytes: Int) {
        if !hasRoom(for: bytes) { endPassed() }
    }

    /// The job's peak rises. It stays within the limit, so `linkBlock`
    /// compares with the peak alone.
    private func raisePeak(by growth: Int, mayStop: Bool) {
        if hasRoom(for: growth) {
            pointee.jobPeakBytes = pointee.liveBytes + growth
        } else if mayStop, pointee.inCall {
            endPassed()
        }
    }

    private func notePassed(by bytes: Int) {
        pointee.passedLimit = true
        pointee.jobPeakBytes = pointee.liveBytes + min(bytes, unlimitedBytes - pointee.liveBytes)
    }

    private func endPassed() -> Never {
        fault(.outOfMemory, "out_of_memory: the job passed its memory limit")
    }

    /// `replaced` bytes leave the heap for this block, after they were copied.
    private func linkBlock(_ size: Int, _ alignment: Int, counting: Bool, mayStop: Bool = true, replacing replaced: Int = 0) -> UnsafeMutableRawPointer {
        if mayStop { checkStop() }
        let growth = max(size, 1) - replaced
        if growth > pointee.jobPeakBytes - pointee.liveBytes { raisePeak(by: growth, mayStop: mayStop) }
        let header = alignment > linkBytes ? alignment : linkBytes
        var raw: UnsafeMutableRawPointer? = nil
        if posix_memalign(&raw, max(alignment, 16), header + max(size, 1)) != 0 || raw == nil {
            fault(.outOfMemory, "out_of_memory: a worker job could not allocate memory")
        }
        let payload = raw! + header
        let link = payload - linkBytes
        let next = pointee.head
        link.storeBytes(of: nil, toByteOffset: 0, as: UnsafeMutableRawPointer?.self)
        link.storeBytes(of: next, toByteOffset: 8, as: UnsafeMutableRawPointer?.self)
        link.storeBytes(of: size, toByteOffset: 16, as: Int.self)
        link.storeBytes(of: header, toByteOffset: 24, as: Int.self)
        next?.storeBytes(of: link, toByteOffset: 0, as: UnsafeMutableRawPointer?.self)
        pointee.head = link
        pointee.liveBytes += max(size, 1)
        if counting { pointee.peakLiveBytes = max(pointee.peakLiveBytes, pointee.liveBytes) }
        pointee.liveCount += 1
        if Settings.poisonAllocations { memset(payload, 0x5A, max(size, 1)) }
        return payload
    }

    /// `roc_dealloc` in a worker: a handle retires its slot in the
    /// instance's table; anything else leaves the heap.
    func deallocate(_ ptr: UnsafeMutableRawPointer) {
        let offset = ptr - pointee.tableStart
        if offset >= 0, offset < pointee.tableBytes {
            if pointee.thread.table.route(ptr) { return }
        }
        if isPageHandle(ptr) { fatal("a page handle reached a worker instance") }
        noteFree(ptr)
        let usable = unlinkBlock(ptr)
        if Settings.countAllocations { pointee.allocations.deallocate(usable) }
    }

    private func unlinkBlock(_ ptr: UnsafeMutableRawPointer) -> Int {
        let link = ptr - linkBytes
        let prev = link.load(fromByteOffset: 0, as: UnsafeMutableRawPointer?.self)
        let next = link.load(fromByteOffset: 8, as: UnsafeMutableRawPointer?.self)
        let size = link.load(fromByteOffset: 16, as: Int.self)
        let header = link.load(fromByteOffset: 24, as: Int.self)
        if let prev { prev.storeBytes(of: next, toByteOffset: 8, as: UnsafeMutableRawPointer?.self) } else { pointee.head = next }
        next?.storeBytes(of: prev, toByteOffset: 0, as: UnsafeMutableRawPointer?.self)
        let usable = max(size, 1)
        pointee.liveBytes -= usable
        pointee.liveCount -= 1
        free(ptr - header)
        return usable
    }

    /// `roc_realloc` in a worker: a new allocation, the old contents
    /// copied, the old one freed.
    func reallocate(_ ptr: UnsafeMutableRawPointer?, _ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
        let counting = Settings.countAllocations
        // Both payloads are live until the old one has been copied and freed.
        var old = 0, released = 0
        if let ptr {
            if isPageHandle(ptr) { fatal("a page handle reached a worker instance") }
            old = (ptr - linkBytes).load(fromByteOffset: 16, as: Int.self)
        }
        let next = linkBlock(size, alignment, counting: counting, replacing: ptr == nil ? 0 : max(old, 1))
        if let ptr {
            memcpy(next, ptr, min(old, size))
            noteAllocation(.realloc, next, bytes: size, old: ptr, priorBytes: old)
            released = unlinkBlock(ptr)
        } else {
            noteAllocation(.realloc, next, bytes: size)
        }
        if counting { pointee.allocations.reallocate(size, replacing: released) }
        return next
    }

    private func noteFree(_ ptr: UnsafeMutableRawPointer) {
        guard pointee.detailProducer != nil else { return }
        let requested = (ptr - linkBytes).load(fromByteOffset: 16, as: Int.self)
        noteAllocation(.free, ptr, bytes: 0, priorBytes: requested)
    }

    private func noteAllocation(_ kind: ObserveAllocationSampler.Kind, _ pointer: UnsafeMutableRawPointer, bytes: Int,
                                old: UnsafeMutableRawPointer? = nil, priorBytes: Int = -1) {
        guard pointee.detailProducer != nil,
              let observation = pointee.thread.observation,
              let sampler = observation.allocationSampler, let lane = observation.writer.detailLane else { return }
        sampler.record(kind, address: UInt(bitPattern: pointer), bytes: bytes, prior: UInt(bitPattern: old),
                       priorBytes: priorBytes, turn: pointee.observedJob, origin: observation.origin,
                       lane: lane, producer: &pointee.detailProducer!)
    }

    func flushAllocationDetail() {
        guard pointee.detailProducer != nil else { return }
        pointee.thread.observation?.writer.detailLane?.flush(&pointee.detailProducer!)
    }

    /// Free every allocation the instance holds: its heap is abandoned with
    /// whatever Roc was doing in it.
    func discardHeap() {
        var cursor = pointee.head
        while let link = cursor {
            cursor = link.load(fromByteOffset: 8, as: UnsafeMutableRawPointer?.self)
            let header = link.load(fromByteOffset: 24, as: Int.self)
            let payload = link + linkBytes
            noteFree(payload)
            free(payload - header)
        }
        pointee.head = nil
        pointee.liveBytes = 0
        pointee.liveCount = 0
        flushAllocationDetail()
    }

    /// A stopped job unwinds here, if a signal has not reached it first. So does
    /// one that passed its limit where it could not unwind.
    func checkStop() {
        guard pointee.inCall else { return }
        if pointee.stop.pointee.load(ordering: .relaxed) != 0 { roc_guard_unwind(pointee.jump) }
        if pointee.passedLimit { endPassed() }
    }

    /// Unwind the running call with a fault: the class (or, for a Roc crash,
    /// the class its message names) and the diagnostic, copied into the
    /// context without allocating.
    func fault(_ kind: WorkFault?, _ bytes: UnsafePointer<UInt8>?, _ len: Int) -> Never {
        say(bytes, len)
        faultAsSaid(kind)
    }

    private func say(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
        let kept = min(max(len, 0), messageCapacity)
        if let bytes, kept > 0 { memcpy(pointee.message, bytes, kept) }
        pointee.messageLength = kept
    }

    /// Say why the job fails, before `faultAsSaid`. A fault leaves the stack without
    /// releasing anything, so a text that is put together must be gone by then.
    func say(_ message: String) {
        var message = message
        message.withUTF8 { say($0.baseAddress, $0.count) }
    }

    func faultAsSaid(_ kind: WorkFault?) -> Never {
        pointee.fault = (kind ?? classify(pointee.message, pointee.messageLength)).rawValue
        guard pointee.inCall else { fatal("a worker failed outside a job: \(faultMessage)") }
        roc_guard_unwind(pointee.jump)
    }

    func fault(_ kind: WorkFault, _ message: StaticString) -> Never {
        fault(kind, message.utf8Start, message.utf8CodeUnitCount)
    }

    /// The class a crash message names (design.md, "Error Containment"):
    /// Explicit contract, resource-limit and internal crashes keep their
    /// class. Other crashes are app crashes.
    private func classify(_ text: UnsafeMutablePointer<UInt8>, _ len: Int) -> WorkFault {
        func starts(_ prefix: StaticString) -> Bool {
            let n = prefix.utf8CodeUnitCount
            return len >= n && memcmp(text, prefix.utf8Start, n) == 0
        }
        if starts("contract:") { return .contract }
        if starts("resource_limit:") { return .resourceLimit }
        if starts("internal:") { return .internal }
        return .appCrash
    }

    var faultMessage: String { String(decoding: UnsafeBufferPointer(start: pointee.message, count: pointee.messageLength), as: UTF8.self) }
}
