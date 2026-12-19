import Foundation

/// The total number of slots in one instance, across all kinds.
let handleCapacity = 64

enum HandleKind: UInt8 {
    case file = 1
    #if HOST_TEST
    case testOnly = 2
    #endif

    var name: String {
        switch self {
        case .file: return "file"
        #if HOST_TEST
        case .testOnly: return "test"
        #endif
        }
    }

    var cap: Int {
        switch self {
        case .file: return 64
        #if HOST_TEST
        case .testOnly: return 2
        #endif
        }
    }

    static func of(_ token: UInt64) -> HandleKind? {
        HandleKind(rawValue: UInt8(truncatingIfNeeded: token >> 16))
    }
}

protocol HeldResource: AnyObject {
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
final class HandleTable {
    private struct Slot {
        var generation: UInt64 = 0
        var token: UInt64 = 0
        var resource: HeldResource? = nil
        var retired = false
    }

    private let table: UnsafeMutableRawPointer
    private let capacity: Int
    private var entries: [Slot]
    private var freeSlots: [Int]
    private var retiredSlots: [Int] = []
    private var counts = Array(repeating: 0, count: 256)

    init(capacity: Int = handleCapacity) {
        precondition((1...handleCapacity).contains(capacity))
        self.capacity = capacity
        entries = Array(repeating: Slot(), count: capacity)
        freeSlots = Array((0..<capacity).reversed())
        retiredSlots.reserveCapacity(capacity)
        var raw: UnsafeMutableRawPointer? = nil
        let bytes = RocBoxU64.stride * capacity
        if posix_memalign(&raw, max(RocBoxU64.alignment, 16), bytes) != 0 || raw == nil { fatal("cannot allocate a handle table") }
        memset(raw!, 0, bytes)
        table = raw!
    }

    deinit {
        discard()
        Darwin.free(table)
    }

    var liveCount: Int { capacity - freeSlots.count }

    func liveCount(of kind: HandleKind) -> Int { counts[Int(kind.rawValue)] }

    func free(of kind: HandleKind) -> Int {
        min(freeSlots.count, kind.cap - liveCount(of: kind))
    }

    var slots: UnsafeMutableRawPointer { table }
    var slotBytes: Int { RocBoxU64.stride * capacity }

    /// Mint a unique box Roc will own, if both the kind and table have room.
    func mint(_ value: HeldResource, as kind: HandleKind) -> UnsafeMutableRawPointer? {
        guard liveCount(of: kind) < kind.cap, let index = freeSlots.popLast() else { return nil }
        let generation = entries[index].generation + 1
        guard generation < 1 << 40 else { fatal("handle slot \(index) ran out of generations") }
        let token = (generation << 24) | (UInt64(kind.rawValue) << 16) | UInt64(index + 1)
        entries[index] = Slot(generation: generation, token: token, resource: value)
        counts[Int(kind.rawValue)] += 1
        return RocBoxU64.initialize(at: table + index * RocBoxU64.stride, token)
    }

    /// Whether `ptr` lies among this table's slots.
    func contains(_ ptr: UnsafeMutableRawPointer) -> Bool {
        let offset = ptr - table
        return offset >= 0 && offset < slotBytes
    }

    /// Offer an address `roc_dealloc` is freeing. An address in the table
    /// must be aligned to the start of a live box with its expected token.
    func route(_ ptr: UnsafeMutableRawPointer) -> Bool {
        guard contains(ptr) else { return false }
        let offset = ptr - table
        let index = offset / RocBoxU64.stride
        let slot = entries[index]
        guard offset % RocBoxU64.stride == 0, slot.resource != nil, !slot.retired,
              RocBoxU64.value(of: ptr + RocBoxU64.headerBytes) == slot.token
        else { fatal("roc_dealloc of a handle that is not live (offset \(offset))") }
        entries[index].retired = true
        retiredSlots.append(index)
        return true
    }

    private func slot(_ token: UInt64, as kind: HandleKind) -> Int? {
        let index = Int(token & 0xffff) - 1
        guard token != 0, index >= 0, index < capacity, HandleKind.of(token) == kind,
              entries[index].token == token else { return nil }
        return index
    }

    func held(_ token: UInt64, as kind: HandleKind) -> HeldResource? {
        guard let index = slot(token, as: kind), !entries[index].retired else { return nil }
        return entries[index].resource
    }

    /// Resolve tokens emitted in the current batch or worker answer. Roc
    /// can drop the last box before returning the batch that names it.
    func batchResource(_ token: UInt64) -> HeldResource? {
        guard let kind = HandleKind.of(token), let index = slot(token, as: kind) else { return nil }
        return entries[index].resource
    }

    func batchFileResource(_ token: UInt64) -> HeldResource? {
        guard HandleKind.of(token) == .file else { return nil }
        return batchResource(token)
    }

    /// The host minted this box for a frame that never entered Roc. Free
    /// that slot now, leaving Roc's batch-retired boxes for the batch drain.
    func releaseUnsent(_ box: UnsafeMutableRawPointer) {
        let ptr = RocBoxU64.allocation(of: box)
        let offset = ptr - table
        guard contains(ptr), offset % RocBoxU64.stride == 0 else { fatal("cannot release an unsent handle outside the page table") }
        let index = offset / RocBoxU64.stride
        let slot = entries[index]
        guard slot.resource != nil, !slot.retired, RocBoxU64.value(of: box) == slot.token else {
            fatal("cannot release an unsent handle that is not live")
        }
        _ = release(index)
    }

    /// Replace the resource owned by a live slot without changing the token.
    @discardableResult
    func update(_ token: UInt64, with value: HeldResource, as kind: HandleKind) -> Bool {
        guard let index = slot(token, as: kind), !entries[index].retired,
              let previous = entries[index].resource else { return false }
        if previous !== value {
            entries[index].resource = value
            previous.released()
        }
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
    func drainReleased() -> [UInt64] {
        let tokens = retiredSlots.map { release($0) }
        retiredSlots.removeAll(keepingCapacity: true)
        return tokens
    }

    /// Release every resource. Keep the last generations so a reused table
    /// never resolves a token from before the discard.
    func discard() {
        for index in entries.indices where entries[index].resource != nil {
            _ = release(index)
        }
        retiredSlots.removeAll(keepingCapacity: true)
        freeSlots = Array((0..<capacity).reversed())
    }
}
