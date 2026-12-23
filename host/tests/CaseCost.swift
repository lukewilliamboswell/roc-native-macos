import Foundation
@testable import HostCore

/// What one case has used since it started. Both limits are much the same on a
/// busy Mac: processor time, and the time in which the case waits and has
/// nothing to run, which `CaseLimit` sees.
struct CaseCost {
    static let processorLimit = 1.0
    static let waitedLimit = 4.0

    private let started = HostClock.now()
    private let used = CaseCost.processor()

    var elapsed: UInt64 { HostClock.now() - started }

    var processorTime: UInt64 { Self.processor() - used }

    static func problem(processor: Double, waited: Double) -> String? {
        let (did, spent, limit) = processor > processorLimit
            ? ("used %.1f s of processor time", processor, processorLimit) : ("waited %.1f s with nothing to run", waited, waitedLimit)
        guard spent > limit else { return nil }
        return String(format: did + ", and the limit is %.0f s. Make the test faster, or put it behind check -- --bench.", spent, limit)
    }

    /// Cases run children, and those count as well.
    private static func processor() -> UInt64 {
        HostClock.processorTime(RUSAGE_SELF) + HostClock.processorTime(RUSAGE_CHILDREN)
    }
}
