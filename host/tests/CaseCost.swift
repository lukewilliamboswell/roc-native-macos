import Foundation
@testable import HostCore

/// What one case has used since it started. Both limits are much the same on a
/// busy Mac: the instructions that the process retired, and the time in which the
/// case waits and has nothing to run, which `CaseLimit` sees. Processor time is
/// not: when others share the cores, the same work takes up to twice as long.
struct CaseCost {
    /// What a second of a case that computes comes to.
    static let instructionLimit: UInt64 = 10_000_000_000
    /// Only for a Mac that counts no instructions. It leaves room for others that
    /// share the cores.
    static let processorLimit = 3.0
    static let waitedLimit = 4.0

    private let started = HostClock.now()
    private let own = CaseCost.retired()
    private let process = HostClock.processorTime(RUSAGE_SELF)
    private let children = HostClock.processorTime(RUSAGE_CHILDREN)

    var elapsed: UInt64 { HostClock.now() - started }

    /// Cases run children, and those count as well.
    func problem(waited: Double) -> String? {
        let children = HostClock.processorTime(RUSAGE_CHILDREN) - children
        let instructions: UInt64? = if let own, let now = Self.retired() { Self.total(own: now - own, children: children) } else { nil }
        let processor = HostClock.processorTime(RUSAGE_SELF) - process + children
        return Self.problem(instructions: instructions, processor: HostClock.seconds(processor), waited: waited)
    }

    /// Processor time judges only a case whose instructions nobody counted.
    static func problem(instructions: UInt64?, processor: Double, waited: Double) -> String? {
        let did = if let instructions, instructions > instructionLimit {
            String(format: "retired %.1f billion instructions, and the limit is %.0f billion", Double(instructions) / 1e9, Double(instructionLimit) / 1e9)
        } else if instructions == nil, processor > processorLimit {
            String(format: "used %.1f s of processor time, and the limit is %.0f s", processor, processorLimit)
        } else if waited > waitedLimit {
            String(format: "waited %.1f s with nothing to run, and the limit is %.0f s", waited, waitedLimit)
        } else {
            String?.none
        }
        return did.map { $0 + ". Make the test faster, or put it behind check -- --bench." }
    }

    /// macOS keeps only the processor time of children that have been reaped. Each second
    /// of it counts as the limit.
    static func total(own: UInt64, children nanoseconds: UInt64) -> UInt64 {
        own + nanoseconds * (instructionLimit / 1_000_000_000)
    }

    /// The instructions of this process, or nil when macOS does not say.
    static func retired() -> UInt64? {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 && usage.ri_instructions > 0 ? usage.ri_instructions : nil
    }
}
