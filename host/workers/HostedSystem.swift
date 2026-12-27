import Foundation
import HostCore
import RocABI
import RocHost

/// What a job reads of its clocks and random bytes: the system's, or what the
/// harness gave (`JobTimes`).
struct JobSystem {
    /// What passes between the main thread and the worker about one job. The
    /// main thread writes it before it posts the job, the worker before it
    /// replies, and the main thread reads it again after that.
    final class Ledger: @unchecked Sendable {
        /// What asked for the job, which its random bytes follow from.
        var key: UInt64 = 0
        /// The job's time under the harness's clock, at its start and then at
        /// its end.
        var time: JobTime?
        /// How far the job has come. This one can change while the job runs.
        let progress = ProgressSlot()
    }

    /// `zl_clock` when the app started, which marks count from. Set on the main
    /// thread before a worker can start.
    nonisolated(unsafe) static var markOrigin: UInt64 = 0

    var time: JobTime?
    private var bytes: SeededBytes?

    init(_ ledger: Ledger? = nil) {
        time = ledger?.time
        bytes = JobTimes.givenSeed.map { SeededBytes(seed: $0, job: ledger?.key ?? 0) }
    }

    /// The wall clock, in milliseconds since 1970.
    mutating func wallClock() -> Int64 {
        if let now = time?.read() { return now }
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        return Int64(now.tv_sec) * 1000 + Int64(now.tv_nsec) / 1_000_000
    }

    /// Milliseconds since the app started, on the clock of the waits.
    mutating func mark() -> UInt64 {
        if let origin = time?.origin, let now = time?.read() { return UInt64(max(0, now - origin)) }
        return (zl_clock() &- Self.markOrigin) / 1_000_000
    }

    mutating func draw(_ into: UnsafeMutableRawBufferPointer) {
        if bytes == nil {
            arc4random_buf(into.baseAddress, into.count)
        } else {
            bytes!.fill(into)
        }
    }
}

/// The status of an answer, before its bytes.
private enum Status {
    static let done: UInt8 = 0
    static let tooLarge: UInt8 = 108
    static let wrongContext: UInt8 = WorkerAnswer.wrongContext
}

/// The most bytes one draw gives.
private let mostRandomBytes: UInt64 = 65_536

/// The hosted functions for a job's clocks and random bytes. None waits. Each
/// answers bytes that `platform/System.roc` reads.
extension RocHosted {
    static func jobInputHostClockNow() -> RocList {
        reading("System.read_wall_clock") { UInt64(bitPattern: $0.wallClock()) }
    }

    static func jobInputHostClockMonotonic() -> RocList { reading("System.mark_time") { $0.mark() } }

    static func jobInputHostRandomBytes(_ count: UInt64) -> RocList {
        guard WorkerContext.task() != nil else { return WorkerContext.answer([Status.wrongContext]) }
        let context = WorkerContext.job("System.draw_random_bytes")
        guard count <= mostRandomBytes else { return context.list([Status.tooLarge]) }
        return context.list(count: Int(count) + 1) { answer in
            answer[0] = Status.done
            context.pointee.system.draw(UnsafeMutableRawBufferPointer(rebasing: answer[1...]))
        }
    }

    private static func reading(_ effect: String, _ read: (inout JobSystem) -> UInt64) -> RocList {
        guard WorkerContext.task() != nil else { return WorkerContext.answer([Status.wrongContext]) }
        let context = WorkerContext.job(effect)
        let value = read(&context.pointee.system)
        return context.list(count: 9) { answer in
            answer[0] = Status.done
            answer.storeBytes(of: value.littleEndian, toByteOffset: 1, as: UInt64.self)
        }
    }
}
