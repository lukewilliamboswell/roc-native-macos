import Synchronization

/// Where a job's clocks and random bytes come from. An app reads the system's.
/// The harness gives another source when it starts, and the same code reads
/// through it (docs/architecture-services.adoc, "A job's clocks and random
/// bytes"). A given clock moves as the waits' clock does, which the harness
/// holds, so only its `advance-time` moves it.
package enum JobTimes {
    /// What the waits' clock read when the harness gave its clock.
    private static let base = Atomic<UInt64>(0)
    private static let start = Atomic<Int64>(0)
    private static let clockGiven = Atomic<Bool>(false)
    private static let seed = Atomic<UInt64>(0)
    private static let seedGiven = Atomic<Bool>(false)
    /// The latest time, in microseconds, of a job whose answer the page has.
    @MainActor private static var delivered: Int64 = 0
    /// The requests made with no answer for a cause. A reload keeps the count.
    @MainActor private static var roots: UInt64 = 0
    /// The clock of the waits, in nanoseconds. The workers set it before a
    /// harness can give a clock.
    nonisolated(unsafe) package static var waits: @Sendable () -> UInt64 = { 0 }

    /// Give jobs the harness's clock, which reads `milliseconds` now.
    @MainActor
    package static func give(clock milliseconds: Int64) {
        delivered = 0
        base.store(waits(), ordering: .relaxed)
        start.store(milliseconds, ordering: .relaxed)
        clockGiven.store(true, ordering: .releasing)
    }

    /// Give jobs random bytes that follow from `value`.
    @MainActor
    package static func give(seed value: UInt64) {
        roots = 0
        seed.store(value, ordering: .relaxed)
        seedGiven.store(true, ordering: .releasing)
    }

    /// Jobs have all from the system again: its clocks, its generator, its network and its programs.
    @MainActor
    package static func giveNothing() {
        clockGiven.store(false, ordering: .releasing)
        seedGiven.store(false, ordering: .releasing)
        delivered = 0
        roots = 0
        JobNetwork.isAbsent.store(false, ordering: .relaxed)
        JobPrograms.isAbsent.store(false, ordering: .relaxed)
    }

    /// The key of a request that no answer asked for: input or the start did.
    @MainActor
    static func rootKey() -> UInt64 {
        roots += 1
        return SeededBytes.key(0, roots)
    }

    /// The seed that jobs' random bytes follow from, if the harness gave one.
    package static var givenSeed: UInt64? { seedGiven.load(ordering: .acquiring) ? seed.load(ordering: .relaxed) : nil }

    /// The time of a job that is submitted now, if the harness gave a clock.
    /// It is never before the end of a job whose answer the page has, so a
    /// mark that a job answered is not in a later job's future.
    @MainActor
    package static func submitted() -> JobTime? {
        guard clockGiven.load(ordering: .acquiring) else { return nil }
        return JobTime(micros: max(milliseconds * 1000, delivered), origin: start.load(ordering: .relaxed))
    }

    /// The page has the answer of a job whose time ended at `time`.
    @MainActor
    package static func answered(_ time: JobTime?) {
        if let time { delivered = max(delivered, time.micros) }
    }

    /// The harness's clock now, in milliseconds since 1970.
    fileprivate static var milliseconds: Int64 {
        start.load(ordering: .relaxed) &+ Int64(clamping: (waits() &- base.load(ordering: .relaxed)) / 1_000_000)
    }
}

/// One job's time under the harness's clock: its own, and never before the
/// harness's at a read.
package struct JobTime: Sendable {
    package private(set) var micros: Int64
    /// The harness's clock at its start, which marks count from.
    package let origin: Int64

    package init(micros: Int64, origin: Int64) {
        self.micros = micros
        self.origin = origin
    }

    /// Read the time, in milliseconds since 1970. Every read moves it on by a
    /// microsecond, so a job that waits for time to pass by reading ends, after
    /// the same number of reads in every run.
    package mutating func read() -> Int64 {
        micros = max(micros, JobTimes.milliseconds &* 1000)
        let now = micros >= 0 ? micros / 1000 : -((999 - micros) / 1000)
        micros &+= 1
        return now
    }

    /// A sleep of `milliseconds` ended. The job's time is that much later, and
    /// at least the harness's clock.
    package mutating func waited(_ milliseconds: UInt64) {
        let length = Int64(clamping: milliseconds).multipliedReportingOverflow(by: 1000)
        let after = micros.addingReportingOverflow(length.overflow ? Int64.max : length.partialValue)
        micros = max(after.overflow ? Int64.max : after.partialValue, JobTimes.milliseconds &* 1000)
    }
}

/// A job's random bytes under a seed: byte `n` of the job with `key` follows from
/// the seed, the key and `n` alone, so two draws give what one gives.
package struct SeededBytes: Sendable {
    private let key: UInt64
    private var drawn: UInt64 = 0

    package init(seed: UInt64, job: UInt64) { key = Self.mix(seed ^ Self.mix(job &* Self.gamma)) }

    /// The key of the `n`th thing that the one with `parent` asked for.
    static func key(_ parent: UInt64, _ n: UInt64) -> UInt64 { mix(parent ^ mix(n &* gamma)) }

    private static let gamma: UInt64 = 0x9e37_79b9_7f4a_7c15

    /// SplitMix64's finalizer.
    private static func mix(_ value: UInt64) -> UInt64 {
        var z = value
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    package mutating func fill(_ bytes: UnsafeMutableRawBufferPointer) {
        var word: UInt64 = 0
        for index in bytes.indices {
            if index == 0 || drawn % 8 == 0 { word = Self.mix(key &+ (drawn / 8 &+ 1) &* Self.gamma) }
            bytes[index] = UInt8(truncatingIfNeeded: word >> (8 * (drawn % 8)))
            drawn &+= 1
        }
    }
}
