import Foundation
import HostCore
import Synchronization

/// Kept on the producing thread. A partial chunk is handed off on swap,
/// on exit, or when the writer closes the lane.
package struct ObserveDetailProducer {
    let thread: Int64
    fileprivate var chunk: ObserveDetailChunk?
    var hasChunk: Bool { chunk != nil }

    package init(thread: Int64) { self.thread = thread }
}

struct ObserveDetailLoss {
    let thread: Int64
    let family: ObserveFamily
    let count: Int
}

fileprivate final class ObserveDetailChunk {
    static let size = 64 << 10
    static let header = 5
    // 17 bits hold the byte length and each family has 14 count bits:
    // even empty payloads need five bytes of framing.
    static let byteMask: UInt64 = (1 << 17) - 1
    static let allocation: UInt64 = 1 << 17
    static let command: UInt64 = 1 << 31
    static let sealed: UInt64 = 1 << 63

    let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    let extent = Atomic<UInt64>(0)
    var thread: Int64 = 0 // Changed under the pool lock when claimed.

    deinit { storage.deallocate() }

    func append(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer) -> Bool {
        // Publish the bytes and both counters with one release operation.
        // Closing may seal the extent while we copy a frame. In that case
        // the writer only reads the previously published, disjoint prefix.
        let previous = extent.load(ordering: .relaxed)
        guard previous & Self.sealed == 0 else { return false }
        let offset = Int(previous & Self.byteMask)
        let size = Self.header + payload.count
        guard size <= Self.size - offset else { return false }
        let frame = storage + offset
        var length = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &length) { frame.copyMemory(from: $0.baseAddress!, byteCount: 4) }
        frame.storeBytes(of: family.rawValue, toByteOffset: 4, as: UInt8.self)
        if !payload.isEmpty { (frame + Self.header).copyMemory(from: payload.baseAddress!, byteCount: payload.count) }
        let count = family == .allocations ? Self.allocation : Self.command
        return extent.compareExchange(expected: previous, desired: previous + UInt64(size) + count,
                                      ordering: .releasing).exchanged
    }

    func detach() -> ObserveDetailBatch.Chunk {
        let previous = extent.bitwiseOr(Self.sealed, ordering: .acquiring).oldValue
        return ObserveDetailBatch.Chunk(chunk: self, extent: previous, thread: thread)
    }
}

struct ObserveDetailBatch {
    fileprivate struct Chunk {
        let chunk: ObserveDetailChunk
        let extent: UInt64
        let thread: Int64
        var bytes: Int { Int(extent & ObserveDetailChunk.byteMask) }
        var allocations: Int { Int((extent >> 17) & 0x3FFF) }
        var commands: Int { Int((extent >> 31) & 0x3FFF) }
        var count: Int { allocations + commands }
    }

    fileprivate var chunks: [Chunk] = []
    var losses: [ObserveDetailLoss] = []
    var chunkCount: Int { chunks.count }
    var byteCount: Int { chunks.reduce(0) { $0 + $1.bytes } }
    var recordCount: Int { chunks.reduce(0) { $0 + $1.count } }

    // From each chunk, the writer can reserve sequence numbers and track
    // a failed transaction without re-reading all the payloads.
    func forEachChunk(_ visit: (Int64, Int, Int) -> Void) {
        for entry in chunks { visit(entry.thread, entry.allocations, entry.commands) }
    }

    func forEachRecord(_ visit: (ObserveFamily, UnsafeRawBufferPointer) throws -> Void) rethrows {
        try forEachSequencedRecord(start: 0) { family, _, payload in try visit(family, payload) }
    }

    func forEachSequencedRecord(start: Int64, _ visit: (ObserveFamily, Int64, UnsafeRawBufferPointer) throws -> Void) rethrows {
        var first = start
        for entry in chunks {
            var sequence = first
            var commandSequence = first + Int64(entry.allocations)
            first += Int64(entry.count)
            let base = entry.chunk.storage
            var offset = 0
            while offset < entry.bytes {
                let length = Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                let family = ObserveFamily(rawValue: base.load(fromByteOffset: offset + 4, as: UInt8.self))!
                let payload = UnsafeRawBufferPointer(start: base + offset + ObserveDetailChunk.header, count: length)
                if family == .allocations {
                    try visit(family, sequence, payload)
                    sequence += 1
                } else {
                    try visit(family, commandSequence, payload)
                    commandSequence += 1
                }
                offset += ObserveDetailChunk.header + length
            }
        }
    }
}

/// The pool lock only protects ownership and accounting. SQLite reads a
/// detached batch without holding it. Waiting producers own no chunk.
package final class ObserveDetailLane: @unchecked Sendable {
    static let chunkBytes = ObserveDetailChunk.size
    static let batchBytes = 4 << 20

    private struct Losses {
        var allocations = 0
        var commands = 0
    }

    private let condition = NSCondition()
    private let capacity: Int
    private let lossless: Bool
    private let watch: MainThreadWatch
    private let wake: @Sendable () -> Void
    private let closed = Atomic(false)
    private var allocated = 0
    private var free: [ObserveDetailChunk] = []
    private var owned: [ObjectIdentifier: ObserveDetailChunk] = [:]
    private var full: [ObserveDetailBatch.Chunk] = []
    private var firstFull = 0
    private var queuedChunks: Int { full.count - firstFull }
    private var losses: [Int64: Losses] = [:]
    private var waiting = 0
    private var queuedBytes = 0
    private var writingBytes = 0
    private var waits: Int64 = 0
    private var waitNanoseconds: Int64 = 0

    init(capacity: Int, lossless: Bool, watch: MainThreadWatch = MainThreadWatch(),
         wake: @escaping @Sendable () -> Void = {}) {
        precondition(capacity > 0 && capacity.isMultiple(of: Self.chunkBytes))
        self.capacity = capacity / Self.chunkBytes
        self.lossless = lossless
        self.watch = watch
        self.wake = wake
    }

    var isOpen: Bool { !closed.load(ordering: .relaxed) }
    var reservedBytes: Int { read { allocated * Self.chunkBytes } }
    var backlogBytes: Int { read { queuedBytes + writingBytes } }
    var waitingProducers: Int { read { waiting } }
    var hasPending: Bool { read { queuedChunks > 0 || !losses.isEmpty } }
    var underPressure: Bool { read { queuedChunks * Self.chunkBytes > Self.batchBytes } }

    private func read<T>(_ body: () -> T) -> T {
        condition.lock()
        defer { condition.unlock() }
        return body()
    }

    @discardableResult
    func record(_ family: ObserveFamily, _ payload: UnsafeRawBufferPointer,
                producer: inout ObserveDetailProducer, mayWait: Bool = true) -> Bool {
        assert(family == .allocations || family == .commands)
        precondition(payload.count <= Self.chunkBytes - ObserveDetailChunk.header)
        if producer.chunk?.append(family, payload) == true { return true }

        condition.lock()
        var notify = enqueue(&producer)
        var before: UInt64?
        defer {
            if let before {
                waitNanoseconds += Int64(HostClock.now() - before)
                waiting -= 1
                condition.broadcast()
            }
            condition.unlock()
            if notify { wake() }
        }
        while isOpen {
            if let chunk = claim(producer.thread) {
                producer.chunk = chunk
                let recorded = chunk.append(family, payload)
                // Keep one slot drainable in lossless mode. With every
                // slot held as a partial chunk, an idle owner could keep
                // another producer waiting with nothing for SQLite to do.
                if lossless, owned.count == capacity {
                    enqueue(&producer)
                    notify = true
                }
                return recorded
            }
            guard lossless && mayWait else {
                notify = notify || losses.isEmpty
                countLoss(family, thread: producer.thread, count: 1)
                return false
            }
            if before == nil {
                waits += 1
                waiting += 1
                before = HostClock.now()
                notify = false
                condition.unlock()
                wake()
                condition.lock()
            } else {
                watch.waitForRecorder { condition.wait() }
            }
        }
        return false
    }

    private func claim(_ thread: Int64) -> ObserveDetailChunk? {
        let chunk: ObserveDetailChunk
        if let reused = free.popLast() {
            chunk = reused
        } else {
            guard allocated < capacity else { return nil }
            allocated += 1
            chunk = ObserveDetailChunk()
        }
        chunk.thread = thread
        chunk.extent.store(0, ordering: .relaxed)
        owned[ObjectIdentifier(chunk)] = chunk
        return chunk
    }

    @discardableResult
    private func enqueue(_ producer: inout ObserveDetailProducer) -> Bool {
        guard let chunk = producer.chunk else { return false }
        producer.chunk = nil
        guard owned.removeValue(forKey: ObjectIdentifier(chunk)) != nil else { return false }
        enqueue(chunk)
        return true
    }

    private func enqueue(_ chunk: ObserveDetailChunk) {
        let entry = chunk.detach()
        if entry.bytes == 0 {
            free.append(chunk)
            condition.signal()
        } else {
            full.append(entry)
            queuedBytes += entry.bytes
        }
    }

    package func flush(_ producer: inout ObserveDetailProducer) {
        guard producer.hasChunk else { return }
        condition.lock()
        let queued = enqueue(&producer)
        condition.unlock()
        if queued { wake() }
    }

    // The writer holds the pool lock across the summary swap so a command
    // cannot enter this batch after the swap that passed over its turn.
    func takeBatch(after takeSummary: () -> Void = {}) -> ObserveDetailBatch {
        condition.lock()
        defer { condition.unlock() }
        takeSummary()
        // The transaction budget counts whole chunk storage. A short
        // chunk still occupies one slot while SQLite owns the batch.
        let end = firstFull + min(queuedChunks, Self.batchBytes / Self.chunkBytes)
        let batch = ObserveDetailBatch(chunks: Array(full[firstFull..<end]), losses: takeLosses())
        firstFull = end
        // Compact only after consuming at least half the queue. A large
        // backlog then costs linear time to drain across many transactions.
        if firstFull > 0 && firstFull >= queuedChunks {
            full.removeFirst(firstFull)
            firstFull = 0
        }
        writingBytes = batch.byteCount
        queuedBytes -= writingBytes
        return batch
    }

    func commit(_ batch: ObserveDetailBatch) {
        condition.lock()
        // After close a producer may still hold a reference to a sealed
        // chunk, so its storage cannot be handed out again.
        if isOpen { free.append(contentsOf: batch.chunks.map(\.chunk)) }
        writingBytes = 0
        condition.broadcast()
        condition.unlock()
    }

    func close(discard: Bool = false) {
        condition.lock()
        defer { condition.unlock() }
        closed.store(true, ordering: .relaxed)
        for chunk in owned.values { enqueue(chunk) }
        owned.removeAll()
        free.removeAll()
        if discard {
            for entry in full[firstFull...] {
                countLoss(.allocations, thread: entry.thread, count: entry.allocations)
                countLoss(.commands, thread: entry.thread, count: entry.commands)
            }
            full.removeAll()
            firstFull = 0
            queuedBytes = 0
        }
        condition.broadcast()
    }

    private func countLoss(_ family: ObserveFamily, thread: Int64, count: Int) {
        guard count > 0 else { return }
        if family == .allocations { losses[thread, default: Losses()].allocations += count }
        else { losses[thread, default: Losses()].commands += count }
    }

    private func takeLosses() -> [ObserveDetailLoss] {
        var result: [ObserveDetailLoss] = []
        for (thread, lost) in losses {
            if lost.allocations > 0 { result.append(ObserveDetailLoss(thread: thread, family: .allocations, count: lost.allocations)) }
            if lost.commands > 0 { result.append(ObserveDetailLoss(thread: thread, family: .commands, count: lost.commands)) }
        }
        losses.removeAll(keepingCapacity: true)
        return result
    }

    func waitTime() -> (count: Int64, nanoseconds: Int64) {
        condition.lock()
        defer { condition.unlock() }
        while waiting != 0 { condition.wait() }
        return (waits, waitNanoseconds)
    }
}

package struct ObserveAllocationSampler: Sendable {
    package enum Kind: Int64 { case alloc, realloc, free }

    static let alwaysBytes = 64 << 10
    private let rate: Int64
    private let threshold: UInt64

    init(rate: UInt32) {
        precondition((1...1_000_000).contains(rate))
        self.rate = Int64(rate)
        self.threshold = (1 << 32) / UInt64(rate)
    }

    func weight(address: UInt, bytes: Int) -> Int64 {
        if bytes >= Self.alwaysBytes { return 1 }
        let hash = UInt64(address >> 4) &* 0x9e37_79b9_7f4a_7c15
        return hash >> 32 < threshold ? rate : 0
    }

    package func record(_ kind: Kind, address: UInt, bytes: Int, prior: UInt = 0, priorBytes: Int = -1,
                turn: Int64, origin: UInt64, lane: ObserveDetailLane, producer: inout ObserveDetailProducer) {
        guard lane.isOpen else { return }
        let currentWeight = kind == .free ? 0 : weight(address: address, bytes: bytes)
        let priorWeight = priorBytes < 0 ? 0 : weight(address: kind == .free ? address : prior, bytes: priorBytes)
        guard currentWeight != 0 || priorWeight != 0 else { return }
        // All fields have the same alignment and are encoded inline. A
        // sampled allocator call does not allocate an array of its own.
        var row = (producer.thread.littleEndian, Int64(HostClock.now() - origin).littleEndian,
                   turn.littleEndian, kind.rawValue.littleEndian, Int64(bitPattern: UInt64(address)).littleEndian,
                   Int64(bitPattern: UInt64(prior)).littleEndian, Int64(bytes).littleEndian, Int64(priorBytes).littleEndian,
                   currentWeight.littleEndian, priorWeight.littleEndian)
        _ = withUnsafeBytes(of: &row) { lane.record(.allocations, $0, producer: &producer) }
    }
}
