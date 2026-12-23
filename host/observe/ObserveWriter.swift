import Foundation
import HostCore
import RocABI
import Synchronization

enum ObserveFamily: UInt8, CaseIterable, Sendable {
    case threads, ticks, turns, logs, transitions, allocTotals, arenaReleased, samples
    case syncs, commands, effects, workerJobs, spans, surfaceFrames, audioClicks, allocations, specSteps, input, idleWork, specRules, mainThread, inputWaits, sizeRequests, requestWork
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
    var thread: Int64 = 0

    func merged(with other: Self) -> Self {
        ObserveGap(family: family, first: min(first, other.first), last: max(last, other.last),
                   count: count + other.count, thread: thread)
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
    var waits: Int64
    var waitNanoseconds: Int64
    let rocPeakBytes: Int64
    let timedAudio: Bool
    var allocationWorkloadCutoff: Int64?
    var nodes: RemovedNodes.Count?
}

struct ObserveBatch {
    static let headerSize = 13
    fileprivate let storage: UnsafeRawBufferPointer
    fileprivate(set) var gaps: [ObserveGap]
    fileprivate var detail = ObserveDetailBatch()
    fileprivate var firstDetailID: Int64 = 0
    let samples: [ObserveSample]
    let exits: [ObserveThreadRegistry.Retirement]
    let firstSampleID: Int64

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
        try detail.forEachSequencedRecord(start: firstDetailID, visit)
    }
}

/// Constructed, used and released by the writer thread. A write is atomic;
/// true means that the committed batch took the file past its size limit.
protocol ObserveSink: AnyObject {
    func write(_ batch: ObserveBatch) throws -> Bool
    func finish(_ final: ObserveFinal, deferCompletion: Bool) throws
    func publishCompletion() throws
    func summary() throws -> String?
    func markIncomplete(_ state: ObserveWriterState) throws
}

/// Finalization committed an output-limit verdict after the last data batch.
struct ObserveFinalOutputLimit: Error {}

extension ObserveSink {
    func publishCompletion() throws {}
    func summary() throws -> String? { nil }
    func markIncomplete(_ state: ObserveWriterState) throws {}
}

/// Claim each message under the mutex. A delayed writer cannot report
/// success after the path was printed for a timeout or crash.
struct ObserveQuit {
    private(set) var quitting = false
    private(set) var noticed = false
    private(set) var gaveUp = false
    private(set) var pathPrinted = false
    private(set) var summarized = false
    private(set) var publishing = false
    private(set) var publicationUnconfirmed = false

    mutating func begin(crashed: Bool) -> Bool {
        guard !pathPrinted else { return false }
        quitting = !crashed
        pathPrinted = crashed
        return crashed
    }

    mutating func stillWriting() -> Bool {
        guard quitting, !noticed else { return false }
        noticed = true
        return true
    }

    mutating func giveUp() -> Bool {
        guard quitting, !publishing else { return false }
        quitting = false
        gaveUp = true
        pathPrinted = true
        return true
    }

    mutating func beginPublication() -> Bool {
        guard !pathPrinted, !publishing else { return false }
        publishing = true
        return true
    }

    mutating func endPublication() {
        publishing = false
    }

    // Once SQLite owns the publication, COMMIT may already have
    // succeeded. Stop waiting without claiming a failed transaction.
    mutating func publicationUnknown() -> Bool {
        guard quitting, publishing else { return false }
        quitting = false
        pathPrinted = true
        publicationUnconfirmed = true
        return true
    }

    mutating func summarize() -> Bool {
        guard !pathPrinted, !publishing else { return false }
        quitting = false
        pathPrinted = true
        summarized = true
        return true
    }
}

struct ObserveQuitClock: Sendable {
    var now: @Sendable () -> UInt64 = { HostClock.now() }
    var notice: UInt64 = 2_000_000_000
    var deadline: UInt64 = 60_000_000_000
}

struct ObserveReport: Sendable {
    let path: String
    var limitMessage: String? = nil
    let write: @Sendable (String) -> Void

    /// A slow pipe must never hold the stdio lock during process exit.
    static func stderr(_ message: String) {
        let bytes = Array(message.utf8)
        bytes.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(STDERR_FILENO, start + offset, buffer.count - offset)
                if written < 0 && __error().pointee == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}

// All operations on the two buffers' ownership and accounting require the
// writer's mutex. The detached bytes belong to the sink until write returns.
final class ObserveBuffer {
    enum Append { case appended, wait, dropped, closed }

    private let capacity: Int
    private let quitReserve: Int
    private var active: UnsafeMutableRawPointer
    private var draining: UnsafeMutableRawPointer
    private var used = 0
    private var activeCount: Int64 = 0
    private var detachedGaps: [ObserveGap] = []
    private var lost: [ObserveGap] = []
    private var drainingCount: Int64 = 0
    private var drainingBytes = 0
    private var drainingSampleBytes = 0
    var pendingBytes: Int { used + drainingBytes + drainingSampleBytes }
    var reservedBytes: Int { 2 * capacity }
    let observedBacklogBytes = Atomic(0)
    let observedSampleBytes = Atomic(0)

    private func publishBacklog() {
        observedBacklogBytes.store(pendingBytes, ordering: .relaxed)
        observedSampleBytes.store(drainingSampleBytes, ordering: .relaxed)
    }
    private var gaps = [ObserveGap?](repeating: nil, count: ObserveFamily.allCases.count)
    private var accepted = [ObserveGap?](repeating: nil, count: ObserveFamily.allCases.count)
    private var detailInFlight: [ObserveGap] = []
    private var inFlight = [ObserveGap?](repeating: nil, count: ObserveFamily.allCases.count)
    private(set) var dropped = [Int64](repeating: 0, count: ObserveFamily.allCases.count)
    private(set) var sequence: Int64 = 0
    private(set) var committed: Int64 = 0
    private var batches: Int64 = 0
    private var peakBytes = 0
    private(set) var rocLiveBytes: Int64 = 0
    private(set) var rocPeakBytes: Int64 = 0
    var timedAudio = false
    private(set) var waits: Int64 = 0
    var waitNanoseconds: Int64 = 0
    private(set) var ending: ObserveWriterState?
    private(set) var stoppedSequence: Int64 = 0
    private(set) var sealed = false
    /// Rows that found the buffer full. They go first into the next one.
    private var late: [(family: ObserveFamily, payload: [UInt8])] = []

    init(capacity: Int, quitReserve: Int = 0) {
        precondition(quitReserve >= 0 && capacity - quitReserve >= ObserveBatch.headerSize)
        self.capacity = capacity
        self.quitReserve = quitReserve
        active = .allocate(byteCount: capacity, alignment: 8)
        draining = .allocate(byteCount: capacity, alignment: 8)
    }

    deinit {
        active.deallocate()
        draining.deallocate()
    }

    var hasBatch: Bool { used != 0 || !late.isEmpty || gaps.contains { $0 != nil } }

    /// Take a row without waiting for room and without losing it. Only for
    /// rows that are few and small, since nothing bounds how many are kept.
    func appendLater(_ family: ObserveFamily, _ payload: [UInt8]) {
        guard ending == nil || ending == .complete, !sealed else { return }
        late.append((family, payload))
        placeLate()
    }

    private func placeLate() {
        while let row = late.first, ObserveBatch.headerSize + row.payload.count <= capacity - quitReserve - used {
            row.payload.withUnsafeBytes { put(row.family, $0) }
            late.removeFirst()
        }
    }

    private func loseLate() {
        for row in late { drop(row.family, count: 1) }
        late = []
    }

    func append(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer, wait: Bool, finalTally: Bool = false) -> Append {
        if ending == .recorderFailed {
            dropped[Int(family.rawValue)] += 1
            return .dropped
        }
        guard !sealed, ending != .appCrashed, ending != .outputLimit else { return .closed }

        // Keep room inside the original buffer for the last unscoped
        // allocation row. It must never wait on I/O before stop starts.
        let limit = finalTally ? capacity : capacity - quitReserve
        let fits = payload.count <= min(64 * 1024, limit) - ObserveBatch.headerSize
        let length = fits ? ObserveBatch.headerSize + payload.count : 0
        if !fits || length > limit - used {
            if fits, wait, ending == nil { return .wait }
            sequence += 1
            let index = Int(family.rawValue)
            dropped[index] += 1
            Self.count(family, sequence, in: &gaps[index])
            return .dropped
        }
        put(family, payload)
        return .appended
    }

    private func put(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer) {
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
        used += ObserveBatch.headerSize + payload.count
        publishBacklog()
        peakBytes = max(peakBytes, used)
        activeCount += 1
        Self.count(family, sequence, in: &accepted[Int(family.rawValue)])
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

    private func reserve(_ family: ObserveFamily, _ count: Int) -> ObserveGap {
        let first = sequence + 1
        sequence += Int64(count)
        return ObserveGap(family: family, first: first, last: sequence, count: Int64(count))
    }

    func drop(_ family: ObserveFamily, count: Int) {
        guard count > 0 else { return }
        let gap = reserve(family, count)
        let index = Int(family.rawValue)
        dropped[index] += gap.count
        gaps[index] = gaps[index]?.merged(with: gap) ?? gap
    }

    private func accept(_ family: ObserveFamily, count: Int) {
        guard count > 0 else { return }
        let range = reserve(family, count)
        let index = Int(family.rawValue)
        accepted[index] = accepted[index]?.merged(with: range) ?? range
    }

    func swapBatch(samples: [ObserveSample] = [], exits: [ObserveThreadRegistry.Retirement] = []) -> ObserveBatch {
        let firstSampleID = sequence + 1
        accept(.samples, count: samples.count)
        accept(.threads, count: exits.count)
        Swift.swap(&active, &draining)
        let batch = ObserveBatch(storage: UnsafeRawBufferPointer(start: draining, count: used),
                                 gaps: gaps.compactMap { $0 }, samples: samples, exits: exits, firstSampleID: firstSampleID)
        detachedGaps = batch.gaps
        drainingBytes = used
        used = 0
        drainingCount = activeCount + Int64(samples.count + exits.count)
        drainingSampleBytes = samples.reduce(0) { $0 + MemoryLayout<ObserveSample>.stride + $1.cpuBytes }
        publishBacklog()
        activeCount = 0
        Swift.swap(&accepted, &inFlight)
        for index in gaps.indices { gaps[index] = nil }
        placeLate()
        return batch
    }

    private func detailGap(_ loss: ObserveDetailLoss) -> ObserveGap {
        var gap = reserve(loss.family, loss.count)
        gap.thread = loss.thread
        dropped[Int(loss.family.rawValue)] += gap.count
        return gap
    }

    func loseDetail(_ losses: [ObserveDetailLoss]) {
        lost.append(contentsOf: losses.map(detailGap))
    }

    func attachDetail(_ detail: ObserveDetailBatch, to batch: inout ObserveBatch) {
        batch.gaps.append(contentsOf: detail.losses.map(detailGap))
        detachedGaps = batch.gaps
        batch.firstDetailID = sequence + 1
        batch.detail = detail
        detail.forEachChunk { thread, allocations, commands in
            let counts: [(ObserveFamily, Int)] = [(.allocations, allocations), (.commands, commands)]
            for (family, count) in counts where count > 0 {
                var gap = reserve(family, count)
                gap.thread = thread
                detailInFlight.append(gap)
                drainingCount += gap.count
            }
        }
    }

    func didCommit() {
        detachedGaps = []
        detailInFlight.removeAll(keepingCapacity: true)
        committed += drainingCount
        drainingCount = 0
        drainingBytes = 0
        drainingSampleBytes = 0
        publishBacklog()
        batches += 1
        for index in inFlight.indices { inFlight[index] = nil }
    }

    func stop(crashed: Bool) {
        guard !sealed, ending == nil || ending == .complete else { return }
        if ending == nil { stoppedSequence = sequence }
        ending = crashed ? .appCrashed : .complete
    }

    // A transaction may still own the detached buffer. Let it commit.
    func giveUp() {
        if ending == .complete { ending = .recorderFailed }
    }

    func outputLimit() {
        loseLate()
        if ending == nil { stoppedSequence = sequence }
        if ending != .appCrashed && ending != .recorderFailed { ending = .outputLimit }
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
        loseLate()
        sealed = true
        // These assigned ranges never reached a successful COMMIT.
        // Save them separately from the (now closed) producer buffers so
        // a surviving connection can report them in the final transaction.
        lost = detachedGaps + detailInFlight
        for gap in detailInFlight { dropped[Int(gap.family.rawValue)] += gap.count }
        detailInFlight.removeAll()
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
        drainingBytes = 0
        drainingSampleBytes = 0
        publishBacklog()
    }

    func noteHeap(delta: Int, peakDelta: Int) {
        // Normal shutdown still accepts worker rows until the writer
        // seals the last batch. Include peaks from the same interval.
        guard !sealed, ending == nil || ending == .complete else { return }
        rocPeakBytes = max(rocPeakBytes, rocLiveBytes + Int64(peakDelta))
        rocLiveBytes = max(0, rocLiveBytes + Int64(delta))
    }

    func seal() -> ObserveFinal {
        sealed = true
        return ObserveFinal(state: ending!, stoppedSequence: stoppedSequence, dropped: dropped, lost: lost,
                            committed: committed, batches: batches, peakBytes: peakBytes, waits: waits,
                            waitNanoseconds: waitNanoseconds, rocPeakBytes: rocPeakBytes, timedAudio: timedAudio)
    }

    #if HOST_TEST
    var pendingBatch: ObserveBatch {
        ObserveBatch(storage: UnsafeRawBufferPointer(start: active, count: used),
                     gaps: gaps.compactMap { $0 }, samples: [], exits: [], firstSampleID: 0)
    }
    #endif
}

private final class ObserveWriterSignal: @unchecked Sendable {
    let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)
    let condition = UnsafeMutablePointer<pthread_cond_t>.allocate(capacity: 1)

    init() {
        precondition(pthread_mutex_init(mutex, nil) == 0)
        precondition(pthread_cond_init(condition, nil) == 0)
    }

    deinit {
        pthread_cond_destroy(condition)
        pthread_mutex_destroy(mutex)
        condition.deallocate()
        mutex.deallocate()
    }

    // Called after releasing the detail pool lock. Sharing the summary
    // mutex prevents a missed wake between inspecting the pool and waiting.
    func notify() {
        pthread_mutex_lock(mutex)
        pthread_cond_broadcast(condition)
        pthread_mutex_unlock(mutex)
    }
}

package final class ObserveWriter: @unchecked Sendable {
    private let signal = ObserveWriterSignal()
    private var mutex: UnsafeMutablePointer<pthread_mutex_t> { signal.mutex }
    private var condition: UnsafeMutablePointer<pthread_cond_t> { signal.condition }
    private let buffer: ObserveBuffer
    package let detailLane: ObserveDetailLane?
    package let gauges = ObserveGauges()
    let samples = ObserveSampleQueue()
    let watch = MainThreadWatch()
    private let threadPort = Atomic<mach_port_t>(0)
    /// The thread that writes the recording.
    var thread: mach_port_t { threadPort.load(ordering: .acquiring) }
    private let registry: ObserveThreadRegistry
    let lossless: Bool
    private var started = false
    private var startupError: (any Error)?
    private var completion: ObserveWriterState?
    private var waiting = 0
    private var quit = ObserveQuit()
    private let report: ObserveReport?
    private let output = DispatchQueue(label: "roc-observe.output", qos: .userInitiated)
    private var reportsPending = 0
    private var summaryPending = false
    private var crashRequested = false
    private var limitReached = false
    private let allocationWorkloadCutoff = Atomic<Int64>(-1)
    private let nodes = Mutex<RemovedNodes.Count?>(nil)
    private let clock: ObserveQuitClock

    static let quitTallySize = ObserveBatch.headerSize + 15 * MemoryLayout<Int64>.size

    // Callbacks run after the writer releases its sink. They cannot
    // call stop or host/AppKit. A fatal limit has a bounded output wait.
    init(lossless: Bool, capacity: Int = 8 * 1024 * 1024, quitReserve: Int = 0, detailCapacity: Int? = nil,
         report: ObserveReport? = nil, clock: ObserveQuitClock = ObserveQuitClock(),
         registry: ObserveThreadRegistry = ObserveThreadRegistry(),
         makeSink: @escaping @Sendable () throws -> any ObserveSink,
         reportFailure: @escaping @Sendable (String) -> Void = { _ in },
         reportOutputLimit: @escaping @Sendable () -> Void = {}) throws {
        self.lossless = lossless
        self.report = report
        self.clock = clock
        self.registry = registry
        buffer = ObserveBuffer(capacity: capacity, quitReserve: quitReserve)
        let signal = self.signal
        let watch = self.watch
        detailLane = detailCapacity.map { bytes in
            ObserveDetailLane(capacity: bytes, lossless: lossless, watch: watch, wake: signal.notify)
        }
        let thread = Thread { [self] in
            threadPort.store(pthread_mach_thread_np(pthread_self()), ordering: .releasing)
            let (final, error, limited) = autoreleasepool { run(makeSink) }
            if limited && (lossless || error == nil) {
                flushLimitMessage()
                reportOutputLimit()
            } else if let error {
                output.async { [self] in
                    reportFailure(error)
                    finishReporting(final)
                }
                return
            }
            finishReporting(final)
        }
        thread.name = "roc-observe"
        thread.qualityOfService = lossless ? .userInitiated : .utility
        thread.start()

        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        while !started { pthread_cond_wait(condition, mutex) }
        if let startupError { throw startupError }
    }

    /// A lossless limit must terminate even if stderr is full. Wait for
    /// ordered delivery for at most the crash budget after closing SQLite.
    private func flushLimitMessage() {
        let start = clock.now()
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        if let message = report?.limitMessage { enqueue(message) }
        while reportsPending > 0 {
            let elapsed = clock.now() &- start
            guard elapsed < clock.notice else { return }
            waitForChange(clock.notice - elapsed)
        }
    }

    private func waitForChange(_ nanoseconds: UInt64) {
        let remaining = Int(nanoseconds)
        var timeout = timespec(tv_sec: remaining / 1_000_000_000, tv_nsec: remaining % 1_000_000_000)
        pthread_cond_timedwait_relative_np(condition, mutex, &timeout)
    }

    private func finishReporting(_ final: ObserveWriterState) {
        pthread_mutex_lock(mutex)
        completion = final
        pthread_cond_broadcast(condition)
        pthread_mutex_unlock(mutex)
    }

    @discardableResult
    func record(_ family: ObserveFamily, _ payload: [UInt8], mayWait: Bool = true, commandRows: Int = 0) -> Bool {
        payload.withUnsafeBytes { record(family, $0, mayWait: mayWait, commandRows: commandRows) }
    }

    @discardableResult
    func record(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer, mayWait: Bool = true,
                commandRows: Int = 0) -> Bool {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        var counted = false
        while true {
            switch buffer.append(family, payload, wait: lossless && mayWait,
                                 finalTally: family == .allocTotals && !mayWait) {
            case .appended:
                pthread_cond_signal(condition)
                return true
            case .dropped:
                // A dropped turn also loses the opcode rows that would have
                // referred to it. Count them before the writer can swap.
                if commandRows > 0 { buffer.drop(.commands, count: commandRows) }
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
                let before = HostClock.now()
                watch.waitForRecorder { pthread_cond_wait(condition, mutex) }
                buffer.waitNanoseconds += Int64(HostClock.now() - before)
                waiting -= 1
                if waiting == 0, buffer.ending != nil { pthread_cond_broadcast(condition) }
            }
        }
    }

    /// Record a row that must neither wait for the writer nor be lost.
    func recordLater(_ family: ObserveFamily, _ payload: [UInt8]) {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        buffer.appendLater(family, payload)
        pthread_cond_signal(condition)
    }

    /// Distinguish a detector that heard no clicks from a disabled detector.
    package func noteAudioTiming() {
        pthread_mutex_lock(mutex)
        buffer.timedAudio = true
        pthread_mutex_unlock(mutex)
    }

    // Only turn and job boundaries publish changes to shared heap usage.
    package func noteHeap(delta: Int, peakDelta: Int) {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        buffer.noteHeap(delta: delta, peakDelta: peakDelta)
        gauges.heap(live: buffer.rocLiveBytes, peak: buffer.rocPeakBytes)
    }

    func heapUsage() -> (live: Int64, peak: Int64) {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return (buffer.rocLiveBytes, buffer.rocPeakBytes)
    }

    func recorderMemory() -> (bytes: Int64, backlog: Int64) {
        (Int64(buffer.reservedBytes + samples.reservedBytes + samples.cpuBytes
               + buffer.observedSampleBytes.load(ordering: .relaxed) + (detailLane?.reservedBytes ?? 0)),
         Int64(buffer.observedBacklogBytes.load(ordering: .relaxed) + samples.backlogBytes
               + (detailLane?.backlogBytes ?? 0)))
    }

    /// Queue messages in the same critical section that decides their
    /// order. The output queue owns only the byte write. It cannot block
    /// the writer, take the stdio lock or delay shutdown beyond its budget.
    private func enqueue(_ message: String, summary: Bool = false) {
        guard let report else { return }
        reportsPending += 1
        if summary { summaryPending = true }
        output.async { [self] in
            var send = true
            if summary {
                pthread_mutex_lock(mutex)
                send = !crashRequested
                pthread_mutex_unlock(mutex)
            }
            if send { report.write(message) }
            pthread_mutex_lock(mutex)
            // A crash can still queue the path while a summary write is blocked.
            if summary { summaryPending = false }
            reportsPending -= 1
            pthread_cond_broadcast(condition)
            pthread_mutex_unlock(mutex)
        }
    }

    // Record the first exit boundary without waiting for the writer.
    // Teardown can still produce raw rows while the writer drains.
    func endAllocationWorkload(at cutoff: Int64) {
        _ = allocationWorkloadCutoff.compareExchange(expected: -1, desired: cutoff, ordering: .relaxed)
    }

    /// A second exit request keeps the first count.
    func endNodes(_ count: RemovedNodes.Count) {
        nodes.withLock { $0 = $0 ?? count }
    }

    /// A single monotonic budget includes notices, the summary and byte
    /// writes. Reserve the last 20 ms for an incomplete diagnostic.
    @discardableResult
    func stop(crashed: Bool = false, diagnostic: String? = nil) -> ObserveWriterState? {
        let start = clock.now()
        let deadline = crashed ? clock.notice : clock.deadline
        let drain = deadline - min(20_000_000, deadline / 20)
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        samples.close()
        registry.close()
        buffer.stop(crashed: crashed)
        detailLane?.close()
        pthread_cond_broadcast(condition)
        if let diagnostic { enqueue(diagnostic) }
        let replaceSummary = crashed && !crashRequested && summaryPending
        if crashed { crashRequested = true }
        if quit.begin(crashed: crashed) || replaceSummary, let report {
            enqueue("roc-native-macos: observatory capture at \(report.path)\n")
        }
        var expired = false
        while (!expired && completion == nil) || reportsPending != 0 {
            let elapsed = clock.now() &- start
            if !crashed, elapsed >= clock.notice, quit.stillWriting() {
                let mib = (buffer.pendingBytes + (detailLane?.backlogBytes ?? 0) + (1 << 20) - 1) >> 20
                enqueue("roc-native-macos: observatory still writing about \(mib) MiB of records\n")
            }
            if !crashed, elapsed >= drain, quit.quitting {
                expired = true
                if quit.publicationUnknown() {
                    if let report {
                        enqueue("roc-native-macos: observatory quit deadline expired, check final_state in \(report.path)\n")
                    }
                } else if quit.giveUp() {
                    buffer.giveUp()
                    if let report {
                        enqueue(ObserveSummary.incomplete(report.path, status: "recorder_failed (quit deadline expired)"))
                    }
                }
                pthread_cond_broadcast(condition)
                if reportsPending == 0 { break }
            }
            if elapsed >= deadline { break }
            let wake = quit.quitting ? (quit.noticed ? drain : min(clock.notice, drain)) : deadline
            waitForChange(wake - elapsed)
        }
        if lossless && limitReached && completion == nil { return .outputLimit }
        return expired ? nil : completion
    }

    /// Read the committed rows on roc-observe. A slow SELECT leaves the
    /// durable state at "recording" until we know the caller still wants
    /// the result. Only the final, short publication can expose success.
    private func summarize(_ sink: any ObserveSink, _ state: ObserveWriterState) throws -> ObserveWriterState {
        pthread_mutex_lock(mutex)
        let read = report != nil && !quit.pathPrinted && state != .recorderFailed && state != .appCrashed
        pthread_mutex_unlock(mutex)
        let summary = read ? try? sink.summary() : nil
        pthread_mutex_lock(mutex)
        if state == .complete && report != nil && quit.beginPublication() {
            pthread_mutex_unlock(mutex)
            try sink.publishCompletion()
            pthread_mutex_lock(mutex)
            quit.endPublication()
        }
        let interrupted = state == .complete && quit.pathPrinted && !quit.publicationUnconfirmed
        let interruption: ObserveWriterState = quit.gaveUp ? .recorderFailed : .appCrashed
        if state != .appCrashed && quit.summarize(), let report {
            let fallback = state == .recorderFailed ? state.rawValue : "\(state.rawValue) (summary unavailable)"
            enqueue(summary ?? ObserveSummary.incomplete(report.path, status: fallback), summary: true)
        }
        pthread_mutex_unlock(mutex)
        if interrupted {
            try? sink.markIncomplete(interruption)
            return interruption
        }
        return state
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
        var boosted = lossless
        func priority(_ boost: Bool) {
            guard boost != boosted else { return }
            let qos = boost ? QOS_CLASS_USER_INITIATED : QOS_CLASS_UTILITY
            if pthread_set_qos_class_self_np(qos, 0) == 0 { boosted = boost }
        }
        do {
            while true {
                if buffer.hasBatch || samples.hasPending || registry.hasPendingExits || detailLane?.hasPending == true {
                    let boost = lossless || detailLane?.underPressure == true
                    let taken = HostClock.now()
                    let queued = samples.take()
                    let retired = registry.takeExits()
                    let discarding = buffer.ending == .outputLimit
                    buffer.drop(.samples, count: queued.dropped + (discarding ? queued.samples.count : 0))
                    buffer.drop(.threads, count: retired.dropped + (discarding ? retired.exits.count : 0))
                    let takeSummary = {
                        self.buffer.swapBatch(samples: discarding ? [] : queued.samples,
                                              exits: discarding ? [] : retired.exits)
                    }
                    var detached: ObserveBatch
                    if let detailLane {
                        var summary: ObserveBatch?
                        let detail = detailLane.takeBatch { summary = takeSummary() }
                        detached = summary!
                        buffer.attachDetail(detail, to: &detached)
                    } else {
                        detached = takeSummary()
                    }
                    pthread_cond_broadcast(condition)
                    pthread_mutex_unlock(mutex)

                    priority(boost)
                    writing = true
                    let limited = try sink.write(detached)
                    writing = false
                    zl_recorded(taken)

                    pthread_mutex_lock(mutex)
                    buffer.didCommit()
                    detailLane?.commit(detached.detail)
                    if limited, buffer.ending != .appCrashed {
                        reachedLimit = true
                        limitReached = true
                        samples.close()
                        registry.close()
                        buffer.outputLimit()
                        detailLane?.close(discard: true)
                        pthread_cond_broadcast(condition)
                    }
                } else if buffer.ending != nil, waiting == 0 {
                    var final = buffer.seal()
                    pthread_mutex_unlock(mutex)
                    priority(lossless)
                    addDetailFinalization(&final)
                    try sink.finish(final, deferCompletion: report != nil && final.state == .complete)
                    return (try summarize(sink, final.state), nil, reachedLimit)
                } else {
                    priority(lossless)
                    waitForChange(50_000_000)
                }
            }
        } catch is ObserveFinalOutputLimit where !writing {
            pthread_mutex_lock(mutex)
            quit.endPublication()
            limitReached = true
            pthread_mutex_unlock(mutex)
            // A pre-publication summary described the tentative clean
            // state. Read the committed limit verdict instead.
            _ = try? summarize(sink, .outputLimit)
            return (.outputLimit, nil, true)
        } catch {
            pthread_mutex_lock(mutex)
            quit.endPublication()
            samples.close()
            registry.close()
            let queued = samples.take()
            let retired = registry.takeExits()
            buffer.drop(.samples, count: queued.dropped + queued.samples.count)
            buffer.drop(.threads, count: retired.dropped + retired.exits.count)
            buffer.fail()
            if let detailLane {
                detailLane.close(discard: true)
                let detail = detailLane.takeBatch()
                buffer.loseDetail(detail.losses)
            }
            pthread_cond_broadcast(condition)
            while waiting != 0 { pthread_cond_wait(condition, mutex) }
            var final = buffer.seal()
            pthread_mutex_unlock(mutex)
            addDetailFinalization(&final)
            // The SQL error may be transient. Preserve the failure in the
            // capture when SQLite can still accept the closing transaction.
            if writing { try? sink.finish(final, deferCompletion: false) }
            else { try? sink.markIncomplete(.recorderFailed) }
            _ = try? summarize(sink, .recorderFailed)
            return (.recorderFailed, String(describing: error), reachedLimit)
        }
    }

    private func addDetailFinalization(_ final: inout ObserveFinal) {
        let cutoff = allocationWorkloadCutoff.load(ordering: .relaxed)
        if cutoff >= 0 { final.allocationWorkloadCutoff = cutoff }
        final.nodes = nodes.withLock { $0 }
        // A waiter may be signaling the writer before it notices close.
        // Let it acquire the writer mutex without blocking finalization.
        guard let detailLane else { return }
        let time = detailLane.waitTime()
        final.waits += time.count
        final.waitNanoseconds += time.nanoseconds
    }

    #if HOST_TEST
    var hasPendingSummary: Bool {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return summaryPending
    }

    var waitingProducers: Int {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return waiting
    }
    #endif
}
