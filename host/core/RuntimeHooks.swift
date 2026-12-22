// What the runtime symbols share with the layers above the ABI: the optional
// workers' hooks and the page's allocation totals.

/// A nil table leaves the page independent of the worker implementation.
/// A hook returns nil or false when the caller runs no worker. These C
/// functions carry no captured state across a guarded call's jump point.
package struct WorkerRuntimeHooks {
    /// Roc also emits hosted task calls in programs with an empty catalogue.
    /// Only worker registration supplies the implementation of those calls.
    package let hosted: RocHostedFunctions.Type
    package let allocate: @convention(c) (Int, Int) -> UnsafeMutableRawPointer?
    package let deallocate: @convention(c) (UnsafeMutableRawPointer) -> Bool
    package let reallocate: @convention(c) (UnsafeMutableRawPointer?, Int, Int) -> UnsafeMutableRawPointer?
    package let checkStop: @convention(c) () -> Void
    package let observedJob: @convention(c) () -> Int64
    package let flushHandleTraces: @convention(c) () -> Void
    package let fault: @convention(c) (Bool, UnsafePointer<UInt8>?, Int) -> Void

    package init(hosted: RocHostedFunctions.Type,
                 allocate: @escaping @convention(c) (Int, Int) -> UnsafeMutableRawPointer?,
                 deallocate: @escaping @convention(c) (UnsafeMutableRawPointer) -> Bool,
                 reallocate: @escaping @convention(c) (UnsafeMutableRawPointer?, Int, Int) -> UnsafeMutableRawPointer?,
                 checkStop: @escaping @convention(c) () -> Void, observedJob: @escaping @convention(c) () -> Int64,
                 flushHandleTraces: @escaping @convention(c) () -> Void,
                 fault: @escaping @convention(c) (Bool, UnsafePointer<UInt8>?, Int) -> Void) {
        self.hosted = hosted
        self.allocate = allocate
        self.deallocate = deallocate
        self.reallocate = reallocate
        self.checkStop = checkStop
        self.observedJob = observedJob
        self.flushHandleTraces = flushHandleTraces
        self.fault = fault
    }
}

// Zero-initialized storage. Written once on main, before workers can start.
package nonisolated(unsafe) var workerRuntimeHooks: WorkerRuntimeHooks?

/// Page totals stay cumulative for the spec driver across ticks and reloads.
@MainActor package var pageHeap = AllocTally()
@MainActor package var pageLive = AllocLive()
