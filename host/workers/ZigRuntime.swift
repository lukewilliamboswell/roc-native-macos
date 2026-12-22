import HostCore
import RocABI

// Zig traps and unrecoverable worker runtime errors take the same path as
// a host failure. The message borrows the panic frame only for this call.
@_cdecl("zl_host_fatal")
public func workerRuntimeFatal(_ bytes: UnsafePointer<CChar>?, _ length: UInt64) -> Never {
    guard let bytes, let count = Int(exactly: length) else {
        fatal("The worker runtime stopped without a readable diagnostic.")
    }
    let detail = String(decoding: UnsafeRawBufferPointer(start: bytes, count: count), as: UTF8.self)
    fatal("the worker runtime stopped: \(detail)")
}

// Swift checks the exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkFatalSignature(_ message: UnsafePointer<CChar>) {
    zl_host_fatal(message, 0)
}

/// The threads that every worker instance shares. They start with the first
/// worker and stay until the process ends.
@MainActor
enum WorkerRuntime {
    /// Each instance runs Roc on a stack of its own: jobs recurse (the
    /// payload codec does, up to 128 levels of the app's data). It is
    /// committed at once, and memory is used only for the pages a job touches.
    static let stackBytes: UInt64 = 64 << 20

    private static var started = false

    static func start(limit: Int) {
        guard !started else { return }
        #if HOST_TEST
        // The pools of all tests share the threads that the first one starts.
        let limit = max(limit, 8)
        #endif
        guard zl_start(UInt32(WorkerSchedule.executors(limit: limit)), stackBytes) == 1 else {
            fatal("the host could not start its worker threads")
        }
        started = true
    }
}
