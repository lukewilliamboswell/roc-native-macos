import HostCore
import RocABI

/// An event of the worker runtime, which a job waits for with no Swift frame on
/// its stack. Whatever may still set it holds it, on any thread.
final class ZlEvent: @unchecked Sendable {
    // `raw` never changes, and any thread may set it.
    let raw: OpaquePointer = zl_event_new()
    func set() { zl_event_set(raw) }
    deinit { zl_event_free(raw) }
}
