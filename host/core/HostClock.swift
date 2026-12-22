import Foundation

package enum HostClock {
    /// Monotonic nanoseconds since boot, excluding time spent asleep.
    package static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    package static func elapsed(from start: UInt64, to end: UInt64) -> UInt64 {
        end >= start ? end - start : 0
    }

    /// User and system time in nanoseconds of this process (`RUSAGE_SELF`),
    /// or of its children that have ended and been waited for.
    package static func processorTime(_ whose: Int32) -> UInt64 {
        var usage = rusage()
        getrusage(whose, &usage)
        return [usage.ru_utime, usage.ru_stime].reduce(0) {
            $0 + UInt64($1.tv_sec) * 1_000_000_000 + UInt64($1.tv_usec) * 1000
        }
    }

    package static func seconds(_ nanoseconds: UInt64) -> Double {
        Double(nanoseconds) / 1_000_000_000
    }
}
