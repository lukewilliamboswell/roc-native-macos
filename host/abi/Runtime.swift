// Runtime symbols compiled Roc calls, defined by the host.
//
// The page owns the main thread. Optional workers use their own heaps and
// handle tables, and unwind a failure only as far as the current job.

import AppKit

/// A nil table leaves the page independent of the worker implementation.
/// A hook returns nil or false when the caller runs no worker. These C
/// functions carry no captured state across a guarded call's jump point.
struct WorkerRuntimeHooks {
    let allocate: @convention(c) (Int, Int) -> UnsafeMutableRawPointer?
    let deallocate: @convention(c) (UnsafeMutableRawPointer) -> Bool
    let reallocate: @convention(c) (UnsafeMutableRawPointer?, Int, Int) -> UnsafeMutableRawPointer?
    let checkStop: @convention(c) () -> Void
    let fault: @convention(c) (Bool, UnsafePointer<UInt8>?, Int) -> Void
}

// Zero-initialized storage. Written once on main, before workers can start.
nonisolated(unsafe) var workerRuntimeHooks: WorkerRuntimeHooks?

// MARK: - Runtime symbols Roc calls

@_cdecl("roc_alloc")
public func rocAlloc(_ size: Int, _ alignment: Int) -> UnsafeMutableRawPointer {
    if let block = workerRuntimeHooks?.allocate(size, alignment) { return block }
    var out: UnsafeMutableRawPointer? = nil
    let align = max(alignment, 16)
    if posix_memalign(&out, align, max(size, 1)) != 0 || out == nil {
        fatal("out of memory allocating \(size) bytes")
    }
    if poisonAllocations { memset(out!, 0x5A, max(size, 1)) }
    if countAllocations {
        pageHeap.allocations += 1
        pageHeap.bytes += size
    }
    return out!
}

/// The page instance's heap traffic, counted only while a spec runs
/// for its allocation metrics: every `roc_alloc`,
/// `roc_realloc` and `roc_dealloc` of the page's instance, and the bytes
/// `roc_alloc` and `roc_realloc` were asked for. Main thread only, like
/// the page's instance; a worker instance's heap is not
/// counted. A file handle's release is not a heap release, so it is not
/// counted either.
struct HeapCounts {
    var allocations = 0
    var reallocations = 0
    var deallocations = 0
    var bytes = 0
}

var pageHeap = HeapCounts()

/// Whether to count: only in a spec run, so a normal run pays one test of
/// a constant per call.
let countAllocations = driven

/// `ROC_POISON=1` fills every new allocation with 'Z', to expose reads of
/// uninitialized memory.
let poisonAllocations = getenv("ROC_POISON") != nil

@_cdecl("roc_dealloc")
public func rocDealloc(_ ptr: UnsafeMutableRawPointer?, _ alignment: Int) {
    guard let ptr else { return }
    if workerRuntimeHooks?.deallocate(ptr) == true { return }
    // A file handle's box lives in the handle table, not the heap: releasing
    // it retires its slot (Files.swift).
    if fileHandles.contains(ptr) {
        if pthread_main_np() == 0 { fatal("a page file handle was released off the main thread") }
        if fileHandles.route(ptr) { return }
    }
    if countAllocations { pageHeap.deallocations += 1 }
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
    if countAllocations {
        pageHeap.reallocations += 1
        pageHeap.bytes += size
    }
    return next
}

@_cdecl("roc_dbg")
public func rocDbg(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
    workerRuntimeHooks?.checkStop()
    fputs("[dbg] \(text(bytes, len))\n", __stderrp)
}

@_cdecl("roc_expect_failed")
public func rocExpectFailed(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
    // A failed `expect` in a job poisons its worker instance, as in
    // roc-signals (class expect_failed); on the page it is reported.
    workerRuntimeHooks?.fault(true, bytes, len)
    fputs("[expect failed] \(text(bytes, len))\n", __stderrp)
}

@_cdecl("roc_crashed")
public func rocCrashed(_ bytes: UnsafePointer<UInt8>?, _ len: Int) {
    // A crash in a job unwinds that job's call and discards its instance;
    // the page and every other worker are untouched (Workers.swift).
    workerRuntimeHooks?.fault(false, bytes, len)
    fatal("Roc crashed: \(text(bytes, len))")
}

private func text(_ bytes: UnsafePointer<UInt8>?, _ len: Int) -> String {
    guard let bytes else { return "" }
    return String(decoding: UnsafeBufferPointer(start: bytes, count: len), as: UTF8.self)
}

/// Set once the app is stopping on an error: no further turn runs, so the
/// alert's modal loop cannot re-enter Roc from a timer or queued event.
var halted = false

/// The test runner has no NSApplication to present an alert.
var fatalAlerts = true

/// Stop on an error: print it, show it in an alert (not in a spec run,
/// which must never block), then exit non-zero. A Roc crash arrives here
/// from inside a Roc call, so nothing after it calls Roc again.
func fatal(_ message: String) -> Never {
    fputs("roc-native-macos: \(message)\n", __stderrp)
    // A failing background task must not read or mutate the page's state.
    guard Thread.isMainThread else { exit(1) }
    if !halted, fatalAlerts, !driven {
        halted = true
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "\(ProcessInfo.processInfo.processName) stopped"
        alert.informativeText = message
        alert.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
    halted = true
    exit(1)
}
