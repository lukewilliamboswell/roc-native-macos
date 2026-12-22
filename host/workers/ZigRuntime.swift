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
