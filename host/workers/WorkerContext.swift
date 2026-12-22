import Foundation
import HostCore
import HostObserve
import RocABI
import RocHost
import Synchronization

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
    // Fatal reporting can look up the current worker as soon as these hooks are installed.
    _ = workerKey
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

/// The most diagnostic text a fault keeps.
let messageCapacity = 512

/// One worker thread's state for the runtime symbols, in memory of its own
/// so they reach it with plain loads (no reference counting on the hot
/// path). Only its thread touches it, except `stop`, which the main thread
/// sets to ask a running job to stop.
struct WorkerContext {
    /// The current guarded call's jump point.
    var jump: UnsafeMutablePointer<jmp_buf>
    /// A guarded call is running: a fault may unwind it.
    var inCall = false
    var observedJob: Int64 = 0
    var detailProducer: ObserveDetailProducer?
    /// The newest live allocation's link; the heap is a doubly linked list.
    var head: UnsafeMutableRawPointer? = nil
    var liveBytes = 0
    var peakLiveBytes = 0
    var liveCount = 0
    var allocations = AllocTally()
    /// Set (non-zero) by the main thread when the job is stopped. Read on
    /// every allocation and hosted call; a stale read only delays the stop to
    /// the next one.
    var stop: UnsafeMutablePointer<Atomic<UInt8>>
    /// Why the last call unwound: 0 when it was stopped, else a `WorkFault`.
    var fault: UInt8 = 0
    var message: UnsafeMutablePointer<UInt8>
    var messageLength = 0
    /// The instance's handle table, as `roc_dealloc` checks an address.
    var tableStart: UnsafeMutableRawPointer
    var tableBytes = 0
    /// The `WorkerThread` running this instance, unretained: it outlives its
    /// thread's context.
    var worker: UnsafeMutableRawPointer

    var thread: WorkerThread { Unmanaged<WorkerThread>.fromOpaque(worker).takeUnretainedValue() }

    /// The worker context of the calling thread, or nil on the main thread
    /// (and any thread that runs no worker instance).
    static var current: UnsafeMutablePointer<WorkerContext>? {
        pthread_getspecific(workerKey)?.assumingMemoryBound(to: WorkerContext.self)
    }

    /// In a hosted function: the running job's context. Outside a job a
    /// hosted effect is the caller's contract error, as in roc-signals: on
    /// the page's instance it stops the app.
    static func job(_ effect: String) -> UnsafeMutablePointer<WorkerContext> {
        guard let context = current, context.pointee.inCall else {
            fatal("contract: \(effect) is a worker effect and ran outside a job; only a worker task's job (Worker.task) may call it")
        }
        context.checkStop()
        return context
    }
}

/// The thread-specific key of `WorkerContext.current`; only worker threads
/// set it.
let workerKey: pthread_key_t = {
    var key = pthread_key_t()
    if pthread_key_create(&key, nil) != 0 { fatal("cannot create the worker thread key") }
    return key
}()

extension UnsafeMutablePointer where Pointee == WorkerContext {
    /// `roc_alloc` on a worker thread: from the instance's heap.
    func allocate(_ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
        let counting = Settings.countAllocations
        let block = linkBlock(size, alignment, counting: counting)
        if counting { pointee.allocations.allocate(size) }
        noteAllocation(.alloc, block, bytes: size)
        return block
    }

    private func linkBlock(_ size: Int, _ alignment: Int, counting: Bool) -> UnsafeMutableRawPointer {
        checkStop()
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

    /// `roc_dealloc` on a worker thread: a handle retires its slot in the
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

    /// `roc_realloc` on a worker thread: a new allocation, the old contents
    /// copied, the old one freed.
    func reallocate(_ ptr: UnsafeMutableRawPointer?, _ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
        let counting = Settings.countAllocations
        // Both payloads are live until the old one has been copied and freed.
        let next = linkBlock(size, alignment, counting: counting)
        var released = 0
        if let ptr {
            if isPageHandle(ptr) { fatal("a page handle reached a worker instance") }
            let old = (ptr - linkBytes).load(fromByteOffset: 16, as: Int.self)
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

    /// A stopped job unwinds at its next allocation or hosted call.
    func checkStop() {
        if pointee.inCall, pointee.stop.pointee.load(ordering: .relaxed) != 0 {
            pointee.fault = 0
            pointee.messageLength = 0
            roc_guard_unwind(pointee.jump)
        }
    }

    /// Unwind the running call with a fault: the class (or, for a Roc crash,
    /// the class its message names) and the diagnostic, copied into the
    /// context without allocating.
    func fault(_ kind: WorkFault?, _ bytes: UnsafePointer<UInt8>?, _ len: Int) -> Never {
        let kept = min(max(len, 0), messageCapacity)
        if let bytes, kept > 0 { memcpy(pointee.message, bytes, kept) }
        pointee.messageLength = kept
        pointee.fault = (kind ?? classify(pointee.message, kept)).rawValue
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
