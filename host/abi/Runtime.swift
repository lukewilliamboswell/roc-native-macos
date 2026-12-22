// Runtime symbols compiled Roc calls, defined by the host.
//
// The page owns the main thread. Optional workers use their own heaps and
// handle tables, and unwind a failure only as far as the current job.

import AppKit
import Synchronization

/// A nil table leaves the page independent of the worker implementation.
/// A hook returns nil or false when the caller runs no worker. These C
/// functions carry no captured state across a guarded call's jump point.
struct WorkerRuntimeHooks {
    /// Roc also emits hosted task calls in programs with an empty catalogue.
    /// Only worker registration supplies the implementation of those calls.
    let hosted: RocHostedFunctions.Type
    let allocate: @convention(c) (Int, Int) -> UnsafeMutableRawPointer?
    let deallocate: @convention(c) (UnsafeMutableRawPointer) -> Bool
    let reallocate: @convention(c) (UnsafeMutableRawPointer?, Int, Int) -> UnsafeMutableRawPointer?
    let checkStop: @convention(c) () -> Void
    let observedJob: @convention(c) () -> Int64
    let flushHandleTraces: @convention(c) () -> Void
    let fault: @convention(c) (Bool, UnsafePointer<UInt8>?, Int) -> Void
}

// Zero-initialized storage. Written once on main, before workers can start.
nonisolated(unsafe) var workerRuntimeHooks: WorkerRuntimeHooks?

/// The active page is selected when it mounts. Stop leaves it selected
/// through the final Roc call, and reload abandons it before selecting another.
@MainActor private weak var livePage: Host?

@MainActor func activatePage(_ host: Host) {
    precondition(livePage == nil, "another page is still active")
    livePage = host
}

@MainActor func deactivatePage(_ host: Host) {
    if livePage === host { livePage = nil }
}

/// Every page registers its handle storage until the last callback releases
/// it. Workers must recognize page addresses without touching the table or
/// taking a lock from roc_dealloc. A node is reused for another range of
/// the same size. The chain grows only with simultaneous page lifetimes.
private final class PageRangeSlot: Sendable {
    let bytes: Int
    let start = Atomic<Int>(0)
    let next = AtomicLazyReference<PageRangeSlot>()

    init(bytes: Int) { self.bytes = bytes }

    func claim(_ address: Int, bytes: Int) -> PageRangeSlot {
        var slot = self
        while true {
            if slot.bytes == bytes,
               slot.start.compareExchange(expected: 0, desired: address, ordering: .acquiringAndReleasing).exchanged {
                return slot
            }
            slot = slot.next.load() ?? slot.next.storeIfNil(PageRangeSlot(bytes: bytes))
        }
    }
}

private let pageHandleRanges = PageRangeSlot(bytes: RocBoxU64.stride * handleCapacity)

final class PageHandleRange {
    // Clear the address before Swift can release the backing allocation.
    private let table: HandleTable
    private let slot: PageRangeSlot

    init(_ table: HandleTable) {
        self.table = table
        slot = pageHandleRanges.claim(Int(bitPattern: table.slots), bytes: table.slotBytes)
    }

    deinit { slot.start.store(0, ordering: .releasing) }
}

func isPageHandle(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let address = Int(bitPattern: ptr)
    var candidate: PageRangeSlot? = pageHandleRanges
    while let slot = candidate {
        let start = slot.start.load(ordering: .acquiring)
        let offset = address &- start
        if start != 0 && offset >= 0 && offset < slot.bytes { return true }
        candidate = slot.next.load()
    }
    return false
}

// MARK: - Runtime symbols Roc calls

@_cdecl("roc_alloc")
public func rocAlloc(_ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
    if let block = workerRuntimeHooks?.allocate(size, alignment) { return block }
    if let observation = Observe.current, observation.allocationSampler != nil {
        let block = ObservedPageBlock.allocate(size, alignment: alignment)
        if Settings.poisonAllocations { memset(block.pointer, 0x5A, max(size, 1)) }
        let address = UInt(bitPattern: block.pointer)
        let usable = block.usable
        MainActor.assumeIsolated {
            pageHeap.allocate(size)
            pageLive.change(by: usable)
            observation.recordPageAllocation(.alloc, address: address, bytes: size)
        }
        return block.pointer
    }
    var out: UnsafeMutableRawPointer? = nil
    let align = max(alignment, 16)
    if posix_memalign(&out, align, max(size, 1)) != 0 || out == nil {
        fatal("out of memory allocating \(size) bytes")
    }
    if Settings.poisonAllocations { memset(out!, 0x5A, max(size, 1)) }
    if Settings.countAllocations {
        let usable = malloc_size(out)
        MainActor.assumeIsolated {
            pageHeap.allocate(size)
            pageLive.change(by: usable)
        }
    }
    return out!
}

/// Page totals stay cumulative for the spec driver across ticks and reloads.
@MainActor var pageHeap = AllocTally()
@MainActor var pageLive = AllocLive()

@_cdecl("roc_dealloc")
public func rocDealloc(_ ptr: UnsafeMutableRawPointer?, _ alignment: Int) {
    guard let ptr else { return }
    if workerRuntimeHooks?.deallocate(ptr) == true { return }
    // Releasing a handle's box retires its slot (Files.swift).
    if isPageHandle(ptr) {
        if pthread_main_np() == 0 { fatal("a page handle was released off the main thread") }
        // The C entry point is already on main. Carry the checked address
        // through the synchronous actor assertion as a Sendable value.
        let address = UInt(bitPattern: ptr)
        let routed = MainActor.assumeIsolated {
            livePage?.pageHandles.route(UnsafeMutableRawPointer(bitPattern: address)!) == true
        }
        guard routed else { fatal("a handle from an inactive page was released") }
        return
    }
    let allocation: UnsafeMutableRawPointer
    if let observation = Observe.current, observation.allocationSampler != nil {
        let block = ObservedPageBlock(pointer: ptr)
        let address = UInt(bitPattern: ptr)
        let requested = block.requested
        let usable = block.usable
        MainActor.assumeIsolated {
            pageHeap.deallocate(usable)
            pageLive.change(by: -usable)
            observation.recordPageAllocation(.free, address: address, bytes: 0, priorBytes: requested)
        }
        allocation = block.base
    } else {
        allocation = ptr
        if Settings.countAllocations {
            let usable = malloc_size(ptr)
            MainActor.assumeIsolated {
                pageHeap.deallocate(usable)
                pageLive.change(by: -usable)
            }
        }
    }
    #if HOST_TEST
    let address = UInt(bitPattern: ptr)
    #endif
    free(allocation)
    #if HOST_TEST
    HostTestHeapFrees.didFree(address)
    #endif
}

@_cdecl("roc_realloc")
public func rocRealloc(_ ptr: UnsafeMutableRawPointer?, _ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
    if let block = workerRuntimeHooks?.reallocate(ptr, size, alignment) { return block }
    if let observation = Observe.current, observation.allocationSampler != nil {
        return reallocateObservedPage(ptr, size, alignment, observation)
    }
    // Every allocation is 16-byte aligned by posix_memalign, and realloc
    // keeps malloc's 16-byte alignment, which covers every Roc layout here.
    let counting = Settings.countAllocations
    let oldUsable = counting ? (ptr.map { malloc_size($0) } ?? 0) : 0
    guard let next = realloc(ptr, max(size, 1)) else { fatal("out of memory reallocating \(size) bytes") }
    if counting {
        let usable = malloc_size(next)
        MainActor.assumeIsolated {
            pageHeap.reallocate(size, replacing: oldUsable)
            pageLive.change(by: usable - oldUsable)
        }
    }
    return next
}

/// Full recording needs the original request at free and realloc, including
/// for allocations that lie on the 64 KiB sampling boundary. Only the
/// capture mode selected before Roc starts adds this allocator header.
private struct ObservedPageBlock {
    static let headerBytes = 16
    let pointer: UnsafeMutableRawPointer
    private var header: UnsafeMutableRawPointer { pointer - Self.headerBytes }
    var requested: Int { header.load(as: Int.self) }
    var offset: Int { header.load(fromByteOffset: 8, as: Int.self) }
    var base: UnsafeMutableRawPointer { pointer - offset }
    var usable: Int { malloc_size(base) - offset }

    private static func initialize(_ raw: UnsafeMutableRawPointer, size: Int, offset: Int) -> Self {
        let block = Self(pointer: raw + offset)
        block.header.storeBytes(of: size, as: Int.self)
        block.header.storeBytes(of: offset, toByteOffset: 8, as: Int.self)
        return block
    }

    static func allocate(_ size: Int, alignment: Int) -> Self {
        let offset = max(alignment, headerBytes)
        var raw: UnsafeMutableRawPointer?
        guard size <= Int.max - offset,
              posix_memalign(&raw, offset, offset + max(size, 1)) == 0, let raw else {
            fatal("out of memory allocating \(size) bytes")
        }
        return initialize(raw, size: size, offset: offset)
    }

    static func reallocate(_ old: Self?, size: Int) -> Self {
        guard size <= Int.max - headerBytes, let raw = realloc(old?.base, headerBytes + max(size, 1)) else {
            fatal("out of memory reallocating \(size) bytes")
        }
        return initialize(raw, size: size, offset: headerBytes)
    }
}

private func reallocateObservedPage(_ pointer: UnsafeMutableRawPointer?, _ size: Int, _ alignment: Int,
                                    _ observation: Observe) -> UnsafeMutableRawPointer {
    let old = pointer.map(ObservedPageBlock.init(pointer:))
    let prior = UInt(bitPattern: pointer)
    let priorBytes = old?.requested ?? -1
    let oldUsable = old?.usable ?? 0
    let realign = alignment > ObservedPageBlock.headerBytes || (old?.offset ?? 0) > ObservedPageBlock.headerBytes
    let next: ObservedPageBlock
    if realign {
        next = ObservedPageBlock.allocate(size, alignment: alignment)
        if let pointer { memcpy(next.pointer, pointer, min(priorBytes, size)) }
    } else {
        next = ObservedPageBlock.reallocate(old, size: size)
    }
    let address = UInt(bitPattern: next.pointer)
    let usable = next.usable
    MainActor.assumeIsolated {
        pageHeap.reallocate(size, replacing: oldUsable)
        pageLive.change(by: usable - oldUsable)
        observation.recordPageAllocation(.realloc, address: address, bytes: size, prior: prior, priorBytes: priorBytes)
    }
    if realign { free(old?.base) }
    return next.pointer
}

@_cdecl("roc_dbg")
public func rocDbg(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
    workerRuntimeHooks?.checkStop()
    Observe.current?.log("dbg", text(bytes, len))
    fputs("[dbg] \(text(bytes, len))\n", __stderrp)
}

@_cdecl("roc_expect_failed")
public func rocExpectFailed(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
    // A failed `expect` in a job poisons its worker instance, as in
    // roc-signals (class expect_failed); on the page it is reported.
    Observe.current?.log("expect_failed", text(bytes, len))
    workerRuntimeHooks?.fault(true, bytes, len)
    fputs("[expect failed] \(text(bytes, len))\n", __stderrp)
}

@_cdecl("roc_crashed")
public func rocCrashed(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
    // A crash in a job unwinds that job's call and discards its instance;
    // the page and every other worker are untouched (WorkerContext.swift).
    Observe.current?.log("crashed", text(bytes, len))
    workerRuntimeHooks?.fault(false, bytes, len)
    fatal("Roc crashed: \(text(bytes, len))")
}

private func text(_ bytes: UnsafePointer<UInt8>?, _ len: Int) -> String {
    guard let bytes else { return "" }
    return String(decoding: UnsafeBufferPointer(start: bytes, count: len), as: UTF8.self)
}

/// Set once the app is stopping on an error: no further turn runs, so the
/// alert's modal loop cannot re-enter Roc from a timer or queued event.
private let haltFlag = Atomic(false)
var halted: Bool { haltFlag.load(ordering: .relaxed) }

/// Stop on an error: print it, show it in an alert (not in a spec run,
/// which must never block), then exit non-zero. A Roc crash arrives here
/// from inside a Roc call, so nothing after it calls Roc again.
func fatal(_ message: String) -> Never {
    let diagnostic = "roc-native-macos: \(message)\n"
    if let recorder = Observe.current {
        if Thread.isMainThread {
            MainActor.assumeIsolated { livePage?.pageHandles.flushRouteTraces(mayWait: false) }
        } else {
            workerRuntimeHooks?.flushHandleTraces()
        }
        recorder.stop(crashed: true, diagnostic: diagnostic)
    } else {
        fputs(diagnostic, __stderrp)
    }
    // A failing background task must not read or mutate the page's state.
    guard Thread.isMainThread else { exit(1) }
    let wasHalted = haltFlag.exchange(true, ordering: .relaxed)
    if !wasHalted {
        MainActor.assumeIsolated {
            livePage?.retireTurns()
            if Settings.current.alerts { showFatalAlert(message) }
            livePage?.allowTerminationOnFatal()
        }
    }
    exit(1)
}

@MainActor private func showFatalAlert(_ message: String) {
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "\(ProcessInfo.processInfo.processName) stopped"
    alert.informativeText = message
    alert.addButton(withTitle: "Quit")
    NSApp.activate()
    alert.runModal()
}
