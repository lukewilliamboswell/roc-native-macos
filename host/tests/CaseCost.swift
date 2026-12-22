import Foundation
@testable import HostCore

/// What one case has used since it started. Processor time is the same on a
/// busy Mac, so its limit is close. The wide limit on elapsed time catches a
/// case that waits.
struct CaseCost {
    static let processorLimit = 1.0
    static let elapsedLimit = 5.0

    private let started = HostClock.now()
    private let used = CaseCost.processor()

    var elapsed: UInt64 { HostClock.now() - started }

    var processorTime: UInt64 { Self.processor() - used }

    func problem(elapsed: UInt64) -> String? {
        Self.problem(processor: HostClock.seconds(processorTime), elapsed: HostClock.seconds(elapsed))
    }

    static func problem(processor: Double, elapsed: Double) -> String? {
        let (kind, spent, limit) = processor > processorLimit
            ? ("processor time", processor, processorLimit) : ("elapsed time", elapsed, elapsedLimit)
        guard spent > limit else { return nil }
        return String(format: "used %.1f s of %@, and the limit is %.0f s. Make the test faster, or put it behind check -- --bench.",
                      spent, kind, limit)
    }

    /// Cases run children, and those count as well.
    private static func processor() -> UInt64 {
        HostClock.processorTime(RUSAGE_SELF) + HostClock.processorTime(RUSAGE_CHILDREN)
    }
}
