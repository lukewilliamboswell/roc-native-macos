import Foundation

enum ObserveFamily: UInt8, CaseIterable, Sendable {
    case threads, ticks, turns, logs, transitions
}

enum ObserveWriterState: String, Sendable {
    case complete
    case appCrashed = "app_crashed"
    case outputLimit = "output_limit"
    case recorderFailed = "recorder_failed"
}

struct ObserveGap {
    let family: ObserveFamily
    let first: Int64
    var last: Int64
    var count: Int64

    func merged(with other: Self) -> Self {
        ObserveGap(family: family, first: min(first, other.first), last: max(last, other.last),
                   count: count + other.count)
    }
}

struct ObserveFinal {
    let state: ObserveWriterState
    let stoppedSequence: Int64
    let dropped: [Int64]
    let lost: [ObserveGap]
    let committed: Int64
    let batches: Int64
    let peakBytes: Int
    let waits: Int64
    let waitNanoseconds: Int64
}

struct ObserveBatch {
    fileprivate static let headerSize = 13
    fileprivate let storage: UnsafeRawBufferPointer
    let gaps: [ObserveGap]

    // The supplied payload is borrowed for the visit, until write returns.
    func forEachRecord(_ visit: (ObserveFamily, Int64, UnsafeRawBufferPointer) throws -> Void) rethrows {
        let base = storage.baseAddress!
        var offset = 0
        while offset < storage.count {
            let length = Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            let family = ObserveFamily(rawValue: base.load(fromByteOffset: offset + 4, as: UInt8.self))!
            let sequence = Int64(littleEndian: base.loadUnaligned(fromByteOffset: offset + 5, as: Int64.self))
            let payload = UnsafeRawBufferPointer(start: base + offset + Self.headerSize, count: length)
            try visit(family, sequence, payload)
            offset += Self.headerSize + length
        }
    }
}

/// Constructed, used and released by the writer thread. A write is atomic;
/// true means that the committed batch took the file past its size limit.
protocol ObserveSink: AnyObject {
    func write(_ batch: ObserveBatch) throws -> Bool
    func finish(_ final: ObserveFinal) throws
}

// All operations on the two buffers' ownership and accounting require the
// writer's mutex. The detached bytes belong to the sink until write returns.
final class ObserveBuffer {
    enum Append { case appended, wait, dropped, closed }

    private let capacity: Int
    private var active: UnsafeMutableRawPointer
    private var draining: UnsafeMutableRawPointer
    private var used = 0
    private var activeCount: Int64 = 0
    private var detachedGaps: [ObserveGap] = []
    private var lost: [ObserveGap] = []
    private var drainingCount: Int64 = 0
    private var gaps = [ObserveGap?](repeating: nil, count: ObserveFamily.allCases.count)
    private var accepted = [ObserveGap?](repeating: nil, count: ObserveFamily.allCases.count)
    private var inFlight = [ObserveGap?](repeating: nil, count: ObserveFamily.allCases.count)
    private(set) var dropped = [Int64](repeating: 0, count: ObserveFamily.allCases.count)
    private(set) var sequence: Int64 = 0
    private(set) var committed: Int64 = 0
    private var batches: Int64 = 0
    private var peakBytes = 0
    private(set) var waits: Int64 = 0
    var waitNanoseconds: Int64 = 0
    private(set) var ending: ObserveWriterState?
    private(set) var stoppedSequence: Int64 = 0
    private(set) var sealed = false

    init(capacity: Int) {
        precondition(capacity >= ObserveBatch.headerSize)
        self.capacity = capacity
        active = .allocate(byteCount: capacity, alignment: 8)
        draining = .allocate(byteCount: capacity, alignment: 8)
    }

    deinit {
        active.deallocate()
        draining.deallocate()
    }

    var hasBatch: Bool { used != 0 || gaps.contains { $0 != nil } }

    func append(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer, wait: Bool) -> Append {
        if ending == .recorderFailed {
            dropped[Int(family.rawValue)] += 1
            return .dropped
        }
        guard !sealed, ending != .appCrashed, ending != .outputLimit else { return .closed }

        let fits = payload.count <= min(64 * 1024, capacity) - ObserveBatch.headerSize
        let length = fits ? ObserveBatch.headerSize + payload.count : 0
        if !fits || length > capacity - used {
            if fits, wait, ending == nil { return .wait }
            sequence += 1
            let index = Int(family.rawValue)
            dropped[index] += 1
            Self.count(family, sequence, in: &gaps[index])
            return .dropped
        }

        sequence += 1
        let frame = active + used
        // Serialize to byte offsets since frames need not be aligned.
        var headerLength = UInt32(payload.count).littleEndian
        var headerSequence = sequence.littleEndian
        withUnsafeBytes(of: &headerLength) { frame.copyMemory(from: $0.baseAddress!, byteCount: 4) }
        frame.storeBytes(of: family.rawValue, toByteOffset: 4, as: UInt8.self)
        withUnsafeBytes(of: &headerSequence) { (frame + 5).copyMemory(from: $0.baseAddress!, byteCount: 8) }
        if let bytes = payload.baseAddress, !payload.isEmpty {
            (frame + ObserveBatch.headerSize).copyMemory(from: bytes, byteCount: payload.count)
        }
        used += length
        peakBytes = max(peakBytes, used)
        activeCount += 1
        Self.count(family, sequence, in: &accepted[Int(family.rawValue)])
        return .appended
    }

    func countWait() { waits += 1 }

    private static func count(_ family: ObserveFamily, _ at: Int64, in range: inout ObserveGap?) {
        if range == nil {
            range = ObserveGap(family: family, first: at, last: at, count: 1)
        } else {
            range!.last = at
            range!.count += 1
        }
    }

    func swapBatch() -> ObserveBatch {
        Swift.swap(&active, &draining)
        let batch = ObserveBatch(storage: UnsafeRawBufferPointer(start: draining, count: used),
                                 gaps: gaps.compactMap { $0 })
        detachedGaps = batch.gaps
        used = 0
        drainingCount = activeCount
        activeCount = 0
        Swift.swap(&accepted, &inFlight)
        for index in gaps.indices { gaps[index] = nil }
        return batch
    }

    func didCommit() {
        detachedGaps = []
        committed += drainingCount
        drainingCount = 0
        batches += 1
        for index in inFlight.indices { inFlight[index] = nil }
    }

    func stop(crashed: Bool) {
        guard !sealed, ending == nil || ending == .complete else { return }
        if ending == nil { stoppedSequence = sequence }
        ending = crashed ? .appCrashed : .complete
    }

    func outputLimit() {
        if ending == nil { stoppedSequence = sequence }
        if ending != .appCrashed { ending = .outputLimit }
        // Rows accepted while the limiting transaction ran are now gaps.
        for index in accepted.indices {
            if let range = accepted[index] {
                dropped[index] += range.count
                gaps[index] = gaps[index]?.merged(with: range) ?? range
                accepted[index] = nil
            }
        }
        used = 0
        activeCount = 0
    }

    func fail() {
        if ending == nil { stoppedSequence = sequence }
        ending = .recorderFailed
        sealed = true
        // These assigned ranges never reached a successful COMMIT.
        // Save them separately from the (now closed) producer buffers so
        // a surviving connection can report them in the final transaction.
        lost = detachedGaps
        for index in dropped.indices {
            if let gap = gaps[index] { lost.append(gap) }
            if let range = inFlight[index] { lost.append(range) }
            if let range = accepted[index] { lost.append(range) }
            dropped[index] += (inFlight[index]?.count ?? 0) + (accepted[index]?.count ?? 0)
            gaps[index] = nil
            accepted[index] = nil
            inFlight[index] = nil
        }
        used = 0
        activeCount = 0
        drainingCount = 0
    }

    func seal() -> ObserveFinal {
        sealed = true
        return ObserveFinal(state: ending!, stoppedSequence: stoppedSequence, dropped: dropped, lost: lost,
                            committed: committed, batches: batches, peakBytes: peakBytes, waits: waits,
                            waitNanoseconds: waitNanoseconds)
    }

    #if HOST_TEST
    var pendingBatch: ObserveBatch {
        ObserveBatch(storage: UnsafeRawBufferPointer(start: active, count: used), gaps: gaps.compactMap { $0 })
    }
    #endif
}

final class ObserveWriter: @unchecked Sendable {
    private let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    private let condition = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)
    private let buffer: ObserveBuffer
    private let lossless: Bool
    private var started = false
    private var startupError: (any Error)?
    private var completion: ObserveWriterState?
    private var waiting = 0

    // Callbacks run on roc-observe after releasing the sink and mutex, before
    // stop returns. They may report or exit. They cannot call stop or host/AppKit.
    init(lossless: Bool, capacity: Int = 8 * 1024 * 1024,
         makeSink: @escaping @Sendable () throws -> any ObserveSink,
         reportFailure: @escaping @Sendable (String) -> Void = { _ in },
         reportOutputLimit: @escaping @Sendable () -> Void = {}) throws {
        self.lossless = lossless
        buffer = ObserveBuffer(capacity: capacity)
        precondition(pthread_mutex_init(mutex, nil) == 0)
        precondition(pthread_cond_init(condition, nil) == 0)
        let thread = Thread { [self] in
            let (final, error, limited) = autoreleasepool { run(makeSink) }
            // A committed size limit remains fatal in waiting mode even
            // when the final metadata transaction then fails.
            if limited && lossless { reportOutputLimit() }
            else if let error { reportFailure(error) }
            else if limited { reportOutputLimit() }
            pthread_mutex_lock(mutex)
            completion = final
            pthread_cond_broadcast(condition)
            pthread_mutex_unlock(mutex)
        }
        thread.name = "roc-observe"
        thread.qualityOfService = lossless ? .userInitiated : .utility
        thread.start()

        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        while !started { pthread_cond_wait(condition, mutex) }
        if let startupError { throw startupError }
    }

    deinit {
        pthread_cond_destroy(condition)
        pthread_mutex_destroy(mutex)
        condition.deallocate()
        mutex.deallocate()
    }

    @discardableResult
    func record(_ family: ObserveFamily, _ payload: [UInt8], mayWait: Bool = true) -> Bool {
        payload.withUnsafeBytes { record(family, $0, mayWait: mayWait) }
    }

    @discardableResult
    func record(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer, mayWait: Bool = true) -> Bool {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        var counted = false
        while true {
            switch buffer.append(family, payload, wait: lossless && mayWait) {
            case .appended:
                pthread_cond_signal(condition)
                return true
            case .dropped:
                pthread_cond_signal(condition)
                return false
            case .closed:
                return false
            case .wait:
                if !counted {
                    buffer.countWait()
                    counted = true
                }
                pthread_cond_signal(condition)
                waiting += 1
                let before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                pthread_cond_wait(condition, mutex)
                buffer.waitNanoseconds += Int64(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - before)
                waiting -= 1
                if waiting == 0, buffer.ending != nil { pthread_cond_broadcast(condition) }
            }
        }
    }

    /// A crash gives SQLite at most two seconds to flush in-flight work.
    @discardableResult
    func stop(crashed: Bool = false) -> ObserveWriterState? {
        let deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 2_000_000_000
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        buffer.stop(crashed: crashed)
        pthread_cond_broadcast(condition)
        while completion == nil {
            if crashed {
                let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                guard now < deadline else { return nil }
                let remaining = Int(deadline - now)
                var timeout = timespec(tv_sec: remaining / 1_000_000_000,
                                       tv_nsec: remaining % 1_000_000_000)
                pthread_cond_timedwait_relative_np(condition, mutex, &timeout)
            } else {
                pthread_cond_wait(condition, mutex)
            }
        }
        return completion
    }

    private func run(_ makeSink: () throws -> any ObserveSink) -> (ObserveWriterState, String?, Bool) {
        let sink: any ObserveSink
        do {
            sink = try makeSink()
        } catch {
            pthread_mutex_lock(mutex)
            startupError = error
            started = true
            pthread_cond_broadcast(condition)
            pthread_mutex_unlock(mutex)
            return (.recorderFailed, nil, false)
        }
        pthread_mutex_lock(mutex)
        started = true
        pthread_cond_broadcast(condition)

        var writing = false
        var reachedLimit = false
        do {
            while true {
                if buffer.hasBatch {
                    let detached = buffer.swapBatch()
                    pthread_cond_broadcast(condition)
                    pthread_mutex_unlock(mutex)

                    writing = true
                    let limited = try sink.write(detached)
                    writing = false

                    pthread_mutex_lock(mutex)
                    buffer.didCommit()
                    if limited, buffer.ending != .appCrashed {
                        reachedLimit = true
                        buffer.outputLimit()
                        pthread_cond_broadcast(condition)
                    }
                } else if buffer.ending != nil, waiting == 0 {
                    let final = buffer.seal()
                    pthread_mutex_unlock(mutex)
                    try sink.finish(final)
                    return (final.state, nil, reachedLimit)
                } else {
                    var deadline = timespec()
                    clock_gettime(CLOCK_REALTIME, &deadline)
                    deadline.tv_nsec += 50_000_000
                    if deadline.tv_nsec >= 1_000_000_000 {
                        deadline.tv_sec += 1
                        deadline.tv_nsec -= 1_000_000_000
                    }
                    pthread_cond_timedwait(condition, mutex, &deadline)
                }
            }
        } catch {
            pthread_mutex_lock(mutex)
            buffer.fail()
            pthread_cond_broadcast(condition)
            while waiting != 0 { pthread_cond_wait(condition, mutex) }
            let final = buffer.seal()
            pthread_mutex_unlock(mutex)
            // The SQL error may be transient. Preserve the failure in the
            // capture when SQLite can still accept the closing transaction.
            if writing { try? sink.finish(final) }
            return (.recorderFailed, String(describing: error), reachedLimit)
        }
    }

    #if HOST_TEST
    var waitingProducers: Int {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return waiting
    }
    #endif
}
