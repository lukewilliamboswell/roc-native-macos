import Foundation

package enum HostClock {
    /// Monotonic nanoseconds since boot, excluding time spent asleep.
    package static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    package static func elapsed(from start: UInt64, to end: UInt64) -> UInt64 {
        end >= start ? end - start : 0
    }

    package static func seconds(_ nanoseconds: UInt64) -> Double {
        Double(nanoseconds) / 1_000_000_000
    }
}
