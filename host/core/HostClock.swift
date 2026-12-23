import Foundation

package enum HostClock {
    /// Monotonic nanoseconds since boot, excluding time spent asleep.
    package static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Processor time the calling thread has used, in nanoseconds. It stands
    /// still while the thread waits, sleeps or is queued for a processor.
    package static func threadCPU() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) }

    package static func elapsed(from start: UInt64, to end: UInt64) -> UInt64 {
        end >= start ? end - start : 0
    }

    /// User and system time in nanoseconds of this process (`RUSAGE_SELF`),
    /// or of its children that have ended and been waited for.
    package static func processorTime(_ whose: Int32) -> UInt64 {
        var usage = rusage()
        getrusage(whose, &usage)
        return nanoseconds(usage.ru_utime) + nanoseconds(usage.ru_stime)
    }

    private static func nanoseconds(_ time: timeval) -> UInt64 {
        UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_usec) * 1000
    }

    package static func seconds(_ nanoseconds: UInt64) -> Double {
        Double(nanoseconds) / 1_000_000_000
    }
}
