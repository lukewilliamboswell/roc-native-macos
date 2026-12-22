import Foundation

/// The slots in one instance's table, across all kinds: the page's, and
/// each worker's.
package let pageHandleCapacity = 4096
let workerHandleCapacity = 64

package enum HandleKind: UInt8 {
    case file = 1
    #if HOST_TEST
    case testOnly = 2
    #endif

    package var name: String {
        switch self {
        case .file: return "file"
        #if HOST_TEST
        case .testOnly: return "test"
        #endif
        }
    }

    /// The most live handles of this kind in a table of `capacity` slots.
    func cap(in capacity: Int) -> Int {
        switch self {
        case .file: return capacity
        #if HOST_TEST
        case .testOnly: return 2
        #endif
        }
    }

    package static func of(_ token: UInt64) -> HandleKind? {
        HandleKind(rawValue: UInt8(truncatingIfNeeded: token >> 16))
    }
}

package protocol HeldResource: AnyObject {
    /// Called once when this slot gives up ownership. Runs on the table's
    /// owner thread. Release callbacks must not reenter the table.
    func released()
}

/// One instance's `Box(U64)` handles. Each slot has the layout reported by
/// `RocBoxU64`: a refcount word followed by the token. Roc frees the box
/// with `roc_dealloc`, which retires its slot. The table owns the resource
/// until `drainReleased` after the batch, or until the instance is discarded.
///
/// The page's table is owned by the main thread and each worker's table
/// by that worker. Only the address range is read from another thread.
package final class HandleTable {
    private struct Slot {
        var generation: UInt64 = 0
        var token: UInt64 = 0
        var resource: HeldResource? = nil
        var retired = false
    }

    /// Every access goes through here, so a test can count the slots that an
    /// operation looks at.
    private struct Slots {
        private var stored: [Slot] = []
        #if HOST_TEST
        private(set) var visits = 0
        #endif

        var count: Int { stored.count }
        var indices: Range<Int> { stored.indices }

        mutating func append(_ slot: Slot) { stored.append(slot) }

        subscript(index: Int) -> Slot {
            mutating get {
                visit()
                return stored[index]
            }
            _modify {
                visit()
                yield &stored[index]
            }
        }

        private mutating func visit() {
            #if HOST_TEST
            visits += 1
            #endif
        }
    }

    #if HOST_TEST
    /// How many times an operation has looked at a slot.
    var slotVisits: Int { entries.visits }
    #endif

    private let table: UnsafeMutableRawPointer
    private let capacity: Int
    /// The slots minted so far. The first `fresh` of them are in use or in
    /// `freeSlots`. A discard starts again at the first slot, and keeps the
    /// generation of each. So the work of a table follows the handles it
    /// has held, whatever its capacity.
    private var entries = Slots()
    private var fresh = 0
    private var freeSlots: [Int] = []
    private var retiredSlots: [Int] = []
    private var counts = Array(repeating: 0, count: 256)

    package typealias Record = (_ action: String, _ args: [Int64], _ mayWait: Bool) -> Void
    private let record: Record?
    private var stepsSinceSnapshot: Int?
    private var tracedRetirements = 0

    package init(capacity: Int = workerHandleCapacity, record: Record? = nil) {
        precondition((1...pageHandleCapacity).contains(capacity))
        self.capacity = capacity
        self.record = record
        retiredSlots.reserveCapacity(capacity)
        var raw: UnsafeMutableRawPointer? = nil
        let bytes = RocBoxU64.stride * capacity
        if posix_memalign(&raw, max(RocBoxU64.alignment, 16), bytes) != 0 || raw == nil { fatal("cannot allocate a handle table") }
        table = raw!
    }

    deinit {
        if liveCount != 0 { discard() }
        Darwin.free(table)
    }

    var liveCount: Int { fresh - freeSlots.count }

    package func liveCount(of kind: HandleKind) -> Int { counts[Int(kind.rawValue)] }

    package func free(of kind: HandleKind) -> Int {
        min(capacity - liveCount, kind.cap(in: capacity) - liveCount(of: kind))
    }

    package var slots: UnsafeMutableRawPointer { table }
    package var slotBytes: Int { RocBoxU64.stride * capacity }

    /// Mint a unique box Roc will own, if both the kind and table have room.
    package func mint(_ value: HeldResource, as kind: HandleKind) -> UnsafeMutableRawPointer? {
        flushRouteTraces()
        guard free(of: kind) > 0 else {
            trace("mint", [Int64(kind.rawValue), -1, 0])
            return nil
        }
        let index: Int
        if let free = freeSlots.popLast() {
            index = free
        } else {
            index = fresh
            fresh += 1
            if index == entries.count { entries.append(Slot()) }
        }
        let generation = entries[index].generation + 1
        guard generation < 1 << 40 else { fatal("handle slot \(index) ran out of generations") }
        let token = (generation << 24) | (UInt64(kind.rawValue) << 16) | UInt64(index + 1)
        entries[index] = Slot(generation: generation, token: token, resource: value)
        counts[Int(kind.rawValue)] += 1
        let box = RocBoxU64.initialize(at: table + index * RocBoxU64.stride, token)
        trace("mint", [Int64(kind.rawValue), Int64(index), Int64(generation)])
        return box
    }

    /// Whether `ptr` lies among this table's slots.
    func contains(_ ptr: UnsafeMutableRawPointer) -> Bool {
        let offset = ptr - table
        return offset >= 0 && offset < slotBytes
    }

    /// Offer an address `roc_dealloc` is freeing. An address in the table
    /// must be aligned to the start of a live box with its expected token.
    package func route(_ ptr: UnsafeMutableRawPointer) -> Bool {
        guard contains(ptr) else { return false }
        let offset = ptr - table
        let index = offset / RocBoxU64.stride
        guard index < entries.count, offset % RocBoxU64.stride == 0,
              entries[index].resource != nil, !entries[index].retired,
              RocBoxU64.value(of: ptr + RocBoxU64.headerBytes) == entries[index].token
        else { fatal("roc_dealloc of a handle that is not live (offset \(offset))") }
        entries[index].retired = true
        // This queue is preallocated at table capacity. The allocator only
        // retires slots, leaving capture writes to the owning instance.
        retiredSlots.append(index)
        return true
    }

    /// Record retirements in order before another traced operation changes
    /// the table or the owner leaves the turn or job.
    package func flushRouteTraces(mayWait: Bool = true) {
        guard record != nil else { return }
        while tracedRetirements < retiredSlots.count {
            let index = retiredSlots[tracedRetirements]
            tracedRetirements += 1
            trace("route", Self.traceToken(entries[index].token), mayWait: mayWait)
        }
    }

    private func slot(_ token: UInt64, as kind: HandleKind) -> Int? {
        let index = Int(token & 0xffff) - 1
        guard token != 0, index >= 0, index < entries.count, HandleKind.of(token) == kind,
              entries[index].token == token else { return nil }
        return index
    }

    package func held(_ token: UInt64, as kind: HandleKind) -> HeldResource? {
        flushRouteTraces()
        let resource = slot(token, as: kind).flatMap { entries[$0].retired ? nil : entries[$0].resource }
        trace("held", Self.traceToken(token) + [Int64(kind.rawValue), resource == nil ? 0 : 1])
        return resource
    }

    /// Resolve tokens emitted in the current batch or worker answer. Roc
    /// can drop the last box before returning the batch that names it.
    package func batchResource(_ token: UInt64) -> HeldResource? {
        guard let kind = HandleKind.of(token), let index = slot(token, as: kind) else { return nil }
        return entries[index].resource
    }

    package func batchFileResource(_ token: UInt64) -> HeldResource? {
        guard HandleKind.of(token) == .file else { return nil }
        return batchResource(token)
    }

    /// The host minted this box for a frame that never entered Roc. Free
    /// that slot now, leaving Roc's batch-retired boxes for the batch drain.
    package func releaseUnsent(_ box: UnsafeMutableRawPointer) {
        flushRouteTraces()
        let ptr = RocBoxU64.allocation(of: box)
        let offset = ptr - table
        guard contains(ptr), offset % RocBoxU64.stride == 0, offset / RocBoxU64.stride < entries.count else { fatal("cannot release an unsent handle outside the page table") }
        let index = offset / RocBoxU64.stride
        let slot = entries[index]
        guard slot.resource != nil, !slot.retired, RocBoxU64.value(of: box) == slot.token else {
            fatal("cannot release an unsent handle that is not live")
        }
        _ = release(index)
        trace("releaseUnsent", Self.traceToken(slot.token))
    }

    /// Replace the resource owned by a live slot without changing the token.
    @discardableResult
    package func update(_ token: UInt64, with value: HeldResource, as kind: HandleKind) -> Bool {
        flushRouteTraces()
        guard let index = slot(token, as: kind), !entries[index].retired,
              let previous = entries[index].resource else {
            trace("update", Self.traceToken(token) + [Int64(kind.rawValue), 0, 0])
            return false
        }
        let replaced = previous !== value
        if replaced {
            entries[index].resource = value
            previous.released()
        }
        trace("update", Self.traceToken(token) + [Int64(kind.rawValue), 1, replaced ? 1 : 0])
        return true
    }

    private func release(_ index: Int) -> UInt64 {
        let slot = entries[index]
        slot.resource?.released()
        entries[index] = Slot(generation: slot.generation)
        counts[Int(HandleKind.of(slot.token)!.rawValue)] -= 1
        freeSlots.append(index)
        return slot.token
    }

    /// Release the slots Roc retired since the last drain, in retirement order.
    package func drainReleased() -> [UInt64] {
        flushRouteTraces()
        let tokens = retiredSlots.map { release($0) }
        retiredSlots.removeAll(keepingCapacity: true)
        tracedRetirements = 0
        trace("drainReleased", tokens.flatMap(Self.traceToken))
        return tokens
    }

    /// Release every resource. Keep the last generations so a reused table
    /// never resolves a token from before the discard.
    package func discard() {
        flushRouteTraces()
        for index in entries.indices where entries[index].resource != nil {
            _ = release(index)
        }
        retiredSlots.removeAll(keepingCapacity: true)
        tracedRetirements = 0
        freeSlots.removeAll(keepingCapacity: true)
        fresh = 0
        trace("discard", [], checkpoint: true)
    }

    // Snapshots encode the capacity, the number of slots minted so far and
    // each one's generation and kind, then the first fresh slot, the free
    // stack's length and entries, and the ordered retirement queue.
    private func trace(_ action: String, _ args: @autoclosure () -> [Int64], checkpoint: Bool = false, mayWait: Bool = true) {
        guard let record else { return }
        let steps = stepsSinceSnapshot ?? 0
        if stepsSinceSnapshot == nil {
            // The hook was installed at construction. This instance was empty
            // before its first action, which may already have mutated the table.
            record("", [Int64(capacity), 0, 0, 0], mayWait)
        }
        record(action, args(), mayWait)
        if steps + 1 == 200 || checkpoint {
            var state = [Int64(capacity), Int64(entries.count)]
            for index in entries.indices {
                let slot = entries[index]
                state.append(Int64(slot.generation))
                state.append(Int64(HandleKind.of(slot.token)?.rawValue ?? 0))
            }
            state.append(Int64(fresh))
            state.append(Int64(freeSlots.count))
            state.append(contentsOf: freeSlots.map(Int64.init))
            // The snapshot belongs to this trace step. Later retirements
            // in the queue have not yet been recorded.
            state.append(contentsOf: retiredSlots.prefix(tracedRetirements).map(Int64.init))
            record("", state, mayWait)
            stepsSinceSnapshot = 0
        } else {
            stepsSinceSnapshot = steps + 1
        }
    }

    private static func traceToken(_ token: UInt64) -> [Int64] {
        [Int64(token & 0xffff) - 1, Int64(token >> 24), Int64((token >> 16) & 0xff)]
    }
}
