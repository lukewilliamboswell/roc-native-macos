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

/// Workers can reject page addresses without reading a main-actor object.
/// Register the address range for the whole storage lifetime, including
/// while a callback still retains a retired host.
private let pageHandleRanges = Mutex<[Int: Int]>([:])

final class PageHandleRange {
    // Keeping the table alive ties deregistration to the allocation lifetime.
    private let table: HandleTable
    private let start: Int

    init(_ table: HandleTable) {
        self.table = table
        start = Int(bitPattern: table.slots)
        pageHandleRanges.withLock { $0[start] = table.slotBytes }
    }

    deinit {
        pageHandleRanges.withLock { $0[start] = nil }
    }
}

func isPageHandle(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let address = Int(bitPattern: ptr)
    return pageHandleRanges.withLock { ranges in
        ranges.contains { start, bytes in
            let offset = address &- start
            return offset >= 0 && offset < bytes
        }
    }
}

// MARK: - Runtime symbols Roc calls

@_cdecl("roc_alloc")
public func rocAlloc(_ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
    if let block = workerRuntimeHooks?.allocate(size, alignment) { return block }
    var out: UnsafeMutableRawPointer? = nil
    let align = max(alignment, 16)
    if posix_memalign(&out, align, max(size, 1)) != 0 || out == nil {
        fatal("out of memory allocating \(size) bytes")
    }
    if Settings.poisonAllocations { memset(out!, 0x5A, max(size, 1)) }
    if Settings.countAllocations {
        MainActor.assumeIsolated {
            pageHeap.allocations += 1
            pageHeap.bytes += size
        }
    }
    return out!
}

/// The page instance's heap traffic, counted only while a spec runs
/// for its allocation metrics: every `roc_alloc`,
/// `roc_realloc` and `roc_dealloc` of the page's instance, and the bytes
/// `roc_alloc` and `roc_realloc` were asked for. Main thread only, like
/// the page's instance; a worker instance's heap is not
/// counted. Handle releases do not count toward heap traffic.
struct HeapCounts {
    var allocations = 0
    var reallocations = 0
    var deallocations = 0
    var bytes = 0
}

@MainActor var pageHeap = HeapCounts()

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
    if Settings.countAllocations { MainActor.assumeIsolated { pageHeap.deallocations += 1 } }
    #if HOST_TEST
    let address = UInt(bitPattern: ptr)
    #endif
    free(ptr)
    #if HOST_TEST
    HostTestHeapFrees.didFree(address)
    #endif
}

@_cdecl("roc_realloc")
public func rocRealloc(_ ptr: UnsafeMutableRawPointer?, _ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
    if let block = workerRuntimeHooks?.reallocate(ptr, size, alignment) { return block }
    // Every allocation is 16-byte aligned by posix_memalign, and realloc
    // keeps malloc's 16-byte alignment, which covers every Roc layout here.
    guard let next = realloc(ptr, max(size, 1)) else { fatal("out of memory reallocating \(size) bytes") }
    if Settings.countAllocations {
        MainActor.assumeIsolated {
            pageHeap.reallocations += 1
            pageHeap.bytes += size
        }
    }
    return next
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
    // the page and every other worker are untouched (Workers.swift).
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
