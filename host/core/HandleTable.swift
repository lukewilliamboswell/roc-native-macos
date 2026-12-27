import Foundation
import Synchronization

/// The slots in one instance's table, across all kinds: the page's, and
/// each worker's.
package let pageHandleCapacity = 4096
let workerHandleCapacity = 256

package enum HandleKind: UInt8, CaseIterable {
    case file = 1
    case connection = 24
    case process = 83
    case database = 84
    case rows = 87
    case kept = 88
    case folder = 89
    case listing = 90
    case place = 91

    package var name: String {
        switch self {
        case .file: return "file"
        case .connection: return "connection"
        case .process: return "process"
        case .database: return "database"
        case .rows: return "rows"
        case .kept: return "kept"
        case .folder: return "folder"
        case .listing: return "listing"
        case .place: return "place"
        }
    }

    /// The most that one job can hold.
    package var perJob: Int { HandleLimits.job.inTable(self) }

    /// The most that all instances can hold together.
    package var perApp: Int { HandleLimits.page.inApp(self) }

    /// What a handle sent in a message gives the other side.
    package enum Sending {
        /// Access to the same resource.
        case copies
        /// The resource itself.
        case moves
        /// Nothing: the resource stays in its instance.
        case stays
    }

    /// Whether a resource has one holder at a time, which closes it.
    package var isExclusive: Bool { sending != .copies }

    package var sending: Sending {
        switch self {
        case .file, .kept, .folder: return .copies
        case .database: return .moves
        case .rows, .connection, .process, .listing, .place: return .stays
        }
    }

    /// How many resources of this kind close now. They still count as open.
    package var closing: Int { count.closing.load(ordering: .sequentiallyConsistent) }

    /// How many have closed so far.
    package var closed: Int { count.closed.load(ordering: .sequentiallyConsistent) }

    /// The open handles of this kind in every instance.
    package var open: Int { count.open.load(ordering: .relaxed) }

    fileprivate var count: HandleCount {
        switch self {
        case .file: return HandleCount.file
        case .connection: return HandleCount.connection
        case .process: return HandleCount.process
        case .database: return HandleCount.database
        case .rows: return HandleCount.rows
        case .kept: return HandleCount.kept
        case .folder: return HandleCount.folder
        case .listing: return HandleCount.listing
        case .place: return HandleCount.place
        }
    }

    package static func of(_ token: UInt64) -> HandleKind? {
        HandleKind(rawValue: HandleToken.kindRaw(of: token))
    }
}

private enum HandleToken {
    static let maxGeneration: UInt64 = 1 << 40

    @inline(__always)
    static func make(index: Int, kind: HandleKind, generation: UInt64) -> UInt64 {
        (generation << 24) | (UInt64(kind.rawValue) << 16) | UInt64(index + 1)
    }

    @inline(__always)
    static func index(of token: UInt64) -> Int { Int(token & 0xffff) - 1 }

    @inline(__always)
    static func kindRaw(of token: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: token >> 16) }

    @inline(__always)
    static func generation(of token: UInt64) -> UInt64 { token >> 24 }
}

/// How many handles one table can hold, and how many of a kind.
package struct HandleLimits: Sendable {
    /// The slots of a table, across all kinds.
    let capacity: Int
    let databases: Int
    let rows: Int
    let kept: Int
    let connections: Int
    let processes: Int
    let listings: Int
    /// Drops that wait for a file.
    let places: Int
    /// The most that all tables can hold together.
    let databasesInApp: Int
    /// What each costs is in docs/architecture-services.adoc ("TCP connections").
    let connectionsInApp = 256
    let processesInApp = 256

    /// One number for the page and each job, because they share the databases.
    private static let sharedDatabases = 16

    /// The rows of a statement stay in the job that reads them. A request says how
    /// many inputs the page may keep, and a job has none.
    package static let page = HandleLimits(capacity: pageHandleCapacity, databases: 16, rows: 0, kept: pageHandleCapacity, connections: 0, processes: 0, listings: 0, places: 256, databasesInApp: sharedDatabases)
    package static let job = HandleLimits(capacity: workerHandleCapacity, databases: 4, rows: 16, kept: 0, connections: workerHandleCapacity, processes: 16, listings: 16, places: 0, databasesInApp: sharedDatabases)

    func inTable(_ kind: HandleKind) -> Int {
        switch kind {
        case .file, .folder: return capacity
        case .listing: return listings
        case .place: return places
        case .connection: return connections
        case .process: return processes
        case .database: return databases
        case .rows: return rows
        case .kept: return kept
        }
    }

    func inApp(_ kind: HandleKind) -> Int {
        switch kind {
        case .file, .folder, .rows, .kept, .place: return .max
        // All folders and listings share the places of `FolderDescriptor`.
        case .listing: return .max
        case .database: return databasesInApp
        case .connection: return connectionsInApp
        case .process: return processesInApp
        }
    }
}

/// Instances on different threads mint and release handles of a kind.
private final class HandleCount: Sendable {
    let open = Atomic<Int>(0), closing = Atomic<Int>(0), closed = Atomic<Int>(0)

    static let file = HandleCount(), database = HandleCount(), rows = HandleCount(), kept = HandleCount(), connection = HandleCount(), process = HandleCount()
    static let folder = HandleCount(), listing = HandleCount(), place = HandleCount()

    /// Count one more, unless `limit` are open.
    func take(limit: Int) -> Bool {
        var current = open.load(ordering: .relaxed)
        while current < limit {
            let (exchanged, original) = open.weakCompareExchange(expected: current, desired: current + 1, ordering: .acquiring)
            if exchanged { return true }
            current = original
        }
        return false
    }

    func give() { open.subtract(1, ordering: .releasing) }
}

/// Something that the host opened and a handle stands for. A kind that copies
/// has nothing more: its holders share the object, and what it opened ends in
/// its `deinit`, with the last of them.
package protocol HostResource: AnyObject {}

/// A resource of a kind that moves or stays, so it has one holder at a time.
package protocol ExclusiveResource: HostResource {
    /// Give the resource back to the system. This runs once, away from the main
    /// thread, with no operation in flight and no lock held. It can take its
    /// time: a worker closes on its own coroutine, and `HandleClosing` closes
    /// what the page or a message had.
    func close()

    /// A job gives the resource away in its answer. End what cannot leave the
    /// job with it. A resource that cannot leave closes with the job, which is lost.
    func leaveJob() -> Leaving
}

/// Whether a resource leaves its job, or a sentence that says why it cannot.
package enum Leaving: Equatable {
    case leaves
    /// The app gave it away too soon.
    case notYet(String)
    /// The host could not end what the resource was doing.
    case failed(String)
}

extension ExclusiveResource {
    package func leaveJob() -> Leaving { .leaves }
}

extension HandleKind {
    /// Close what was the last holder's, and only then let the app open another.
    fileprivate func close(_ resource: HostResource) {
        count.closing.add(1, ordering: .relaxed)
        finishClosing(resource)
    }

    fileprivate func finishClosing(_ resource: HostResource) {
        exclusive(resource).close()
        count.give()
        count.closed.add(1, ordering: .sequentiallyConsistent)
        // Two kinds can end together, and the later one must see that it is the last.
        count.closing.subtract(1, ordering: .sequentiallyConsistent)
        HandleClosing.ended()
    }

    fileprivate func exclusive(_ resource: HostResource) -> ExclusiveResource {
        guard let resource = resource as? ExclusiveResource else { fatal("a handle of kind \(name) moves, and its resource has no close") }
        return resource
    }
}

/// Closes resources away from the main thread. They run side by side, so one
/// that hangs holds up no other. Each still counts for the app.
/// The system has 64 threads for work that blocks. Closes of all kinds together
/// take at most half of them, and the rest wait in order.
package enum HandleClosing {
    /// The last holder gave the resource up, so the queue is its only owner. Or
    /// it is of a kind that copies, which any thread can hold.
    fileprivate struct Closing: @unchecked Sendable { let kind: HandleKind, resource: HostResource }

    private static let queue = DispatchQueue(label: "roc-native-macos.handles.closing", qos: .userInitiated, attributes: .concurrent)
    private static let jobs = FileJobs(on: queue, places: 24, spares: 8)

    /// Closes the files that the main thread lets go. On a network volume, closing
    /// a file can wait for the server. There can be thousands, so add them as one
    /// list. Each has a job of its own, so one whose server is gone holds back no
    /// other. Keep no other reference to them, or the main thread can be the last
    /// holder.
    package static let files = FileJobs(on: DispatchQueue(label: "roc-native-macos.files.closing", qos: .userInitiated, attributes: .concurrent), places: 1)

    /// What is still to be let go of, by its place in the list.
    private final class Leaving: Sendable {
        private let items: Mutex<[Closing?]>

        init(_ items: consuming [Closing?]) { self.items = Mutex(items) }

        func take(_ place: Int) -> Closing? { items.withLock { $0[place].take() } }
    }

    /// Let go of what the page shared, in `files`.
    fileprivate static func letGo(_ items: consuming [Closing?]) {
        let count = items.count
        guard count > 0 else { return }
        let leaving = Leaving(items)
        files.add(count: count) { place, _ in _ = leaving.take(place) }
    }

    fileprivate static func close(_ resource: HostResource, _ kind: HandleKind) {
        let closing = Closing(kind: kind, resource: resource)
        // Counted before the caller goes on, so no wait can miss it.
        kind.count.closing.add(1, ordering: .relaxed)
        jobs.add { _ in closing.kind.finishClosing(closing.resource) }
    }

    /// Whether anything closes now. `await-work` waits for it.
    package static var isIdle: Bool { HandleKind.allCases.allSatisfy { $0.closing == 0 } }

    /// How many resources have closed so far, of every kind.
    package static var closed: Int { HandleKind.allCases.reduce(0) { $0 + $1.closed } }

    @MainActor private static var waiting: [@MainActor () -> Void] = []

    /// Call this once, when nothing closes any more.
    @MainActor static func whenIdle(_ body: @escaping @MainActor () -> Void) {
        guard !isIdle else { return body() }
        waiting.append(body)
    }

    fileprivate static func ended() {
        guard isIdle else { return }
        MainActorHop.post {
            guard isIdle else { return }
            let ready = waiting
            waiting = []
            for body in ready { body() }
        }
    }

    /// How many closes have a place now, and how many wait for one.
    static var load: (running: Int, waiting: Int) {
        let load = jobs.load
        return (load.running, load.waiting)
    }
}

/// The handles of one message between the page and a job, in order. A table
/// fills it (`send`) and another one empties it (`receive`). It owns what
/// moves. So if no table takes it, whatever the reason, the resources close
/// when the message goes.
package final class SentHandles: @unchecked Sendable {
    fileprivate typealias Item = (kind: HandleKind, resource: HostResource)

    package static let none = SentHandles([])

    package let count: Int
    /// Only the table that receives the message changes this, once.
    fileprivate private(set) var items: [Item]

    fileprivate init(_ items: [Item]) {
        self.items = items
        count = items.count
    }

    fileprivate var kinds: [HandleKind] { items.map(\.kind) }

    /// The same handles for one more table. All of them must be of kinds that copy.
    package func again() -> SentHandles {
        guard items.count == count, !items.contains(where: { $0.kind.isExclusive }) else { fatal("a message that moves handles was sent twice") }
        return SentHandles(items)
    }

    /// Close what moves here and now, on a worker's coroutine.
    fileprivate func closeHere() {
        for item in take() where item.kind.isExclusive { item.kind.close(item.resource) }
    }

    fileprivate func take() -> [Item] {
        guard items.count == count else { fatal("a message's handles were received twice") }
        defer { items = [] }
        return items
    }

    deinit {
        for item in items where item.kind.isExclusive {
            HandleClosing.close(item.resource, item.kind)
        }
    }
}

/// One instance's `Box(U64)` handles. Each slot has the layout reported by
/// `RocBoxU64`: a refcount word followed by the token. Roc frees the box
/// with `roc_dealloc`, which retires its slot. The table owns the resource
/// until `drainReleased` after the batch, or until the instance is discarded.
///
/// A resource that moved away leaves its slot behind, with the token and no
/// resource, until Roc drops the old box.
///
/// The page's table is owned by the main thread and each worker's table
/// by that worker. Only the address range is read from another thread.
package final class HandleTable {
    private struct Slot {
        var generation: UInt64 = 0
        var token: UInt64 = 0
        var resource: HostResource? = nil
        var retired = false
        /// Operations that began and have not ended (`pin`).
        var inFlight = 0

        /// Its resource went to another table in a message.
        var hasMoved: Bool { token != 0 && resource == nil }

        /// Roc dropped it, and no operation uses it. A file waits for the
        /// job's next mint or the end of the call, because the call's answer
        /// can name it.
        var isClosable: Bool { retired && inFlight == 0 && HandleKind.of(token)?.isExclusive == true }
    }

    /// Every access goes through here, so `visits` counts the slots that an
    /// operation looks at.
    private struct Slots {
        private var stored: [Slot] = []
        private(set) var visits = 0

        var count: Int { stored.count }
        var indices: Range<Int> { stored.indices }

        mutating func append(_ slot: Slot) { stored.append(slot) }

        subscript(index: Int) -> Slot {
            mutating get {
                visits += 1
                return stored[index]
            }
            _modify {
                visits += 1
                yield &stored[index]
            }
        }
    }

    /// How many times an operation has looked at a slot.
    var slotVisits: Int { entries.visits }

    private let table: UnsafeMutableRawPointer
    private let limits: HandleLimits
    /// The page's table belongs to the main thread, which never waits.
    private let closesElsewhere: Bool
    /// The slots minted so far. The first `fresh` of them are in use or in
    /// `freeSlots`. A discard starts again at the first slot, and keeps the
    /// generation of each. So the work of a table follows the handles it
    /// has held, whatever its capacity.
    private var entries = Slots()
    private var fresh = 0
    private var freeSlots: [Int] = []
    private var retiredSlots: [Int] = []
    /// Retired slots that need not wait for the end of the call.
    private var retiredMoving = 0
    /// Operations in flight on all slots.
    private var operations = 0
    private var counts = Array(repeating: 0, count: 256)

    package typealias Record = (_ action: String, _ args: [Int64], _ mayWait: Bool) -> Void
    private let record: Record?
    private var stepsSinceSnapshot: Int?
    private var tracedRetirements = 0

    package init(_ limits: HandleLimits = .job, closesElsewhere: Bool = false, record: Record? = nil) {
        precondition((1...pageHandleCapacity).contains(limits.capacity))
        self.closesElsewhere = closesElsewhere
        self.limits = limits
        self.record = record
        retiredSlots.reserveCapacity(limits.capacity)
        var raw: UnsafeMutableRawPointer? = nil
        let bytes = RocBoxU64.stride * limits.capacity
        if posix_memalign(&raw, max(RocBoxU64.alignment, 16), bytes) != 0 || raw == nil { fatal("cannot allocate a handle table") }
        table = raw!
    }

    deinit {
        if liveCount != 0 { discard() }
        Darwin.free(table)
    }

    var liveCount: Int { fresh - freeSlots.count }

    package func liveCount(of kind: HandleKind) -> Int { counts[Int(kind.rawValue)] }

    /// Whether an open handle here is of a kind that moves.
    package var holdsExclusive: Bool {
        HandleKind.allCases.contains { $0.isExclusive && liveCount(of: $0) > 0 }
    }

    package func free(of kind: HandleKind) -> Int {
        min(limits.capacity - liveCount, limits.inTable(kind) - liveCount(of: kind), limits.inApp(kind) - kind.open)
    }

    package var slots: UnsafeMutableRawPointer { table }
    package var slotBytes: Int { RocBoxU64.stride * limits.capacity }

    /// Mint a unique box Roc will own, if the table, its kind and the app have room.
    /// Nil leaves `value` with the caller.
    package func mint(_ value: HostResource, as kind: HandleKind) -> UnsafeMutableRawPointer? {
        if kind.isExclusive { _ = kind.exclusive(value) }
        flushRouteTraces()
        guard hasRoom(for: kind) else {
            trace("mint", [Int64(kind.rawValue), -1, 0])
            return nil
        }
        guard kind.count.take(limit: limits.inApp(kind)) else {
            trace("mintRefused", [Int64(kind.rawValue)])
            return nil
        }
        return place(value, as: kind, action: "mint")
    }

    /// Put a resource that the app has counted in the next slot.
    private func place(_ value: HostResource, as kind: HandleKind, action: String) -> UnsafeMutableRawPointer {
        let index: Int
        if let free = freeSlots.popLast() {
            index = free
        } else {
            index = fresh
            fresh += 1
            if index == entries.count { entries.append(Slot()) }
        }
        let generation = entries[index].generation + 1
        guard generation < HandleToken.maxGeneration else { fatal("handle slot \(index) ran out of generations") }
        let token = HandleToken.make(index: index, kind: kind, generation: generation)
        entries[index] = Slot(generation: generation, token: token, resource: value)
        counts[Int(kind.rawValue)] += 1
        let box = RocBoxU64.initialize(at: table + index * RocBoxU64.stride, token)
        trace(action, [Int64(kind.rawValue), Int64(index), Int64(generation)])
        return box
    }

    // MARK: Messages

    /// Whether this open box's resource went away in a message.
    package func hasMoved(_ token: UInt64) -> Bool {
        HandleKind.of(token).flatMap { slot(token, as: $0) }.map { entries[$0].hasMoved } == true
    }

    /// Whether these tokens are of open handles, and no two of the same one.
    package func holdsEach(of tokens: [UInt64]) -> Bool {
        var seen = Set<Int>()
        return tokens.allSatisfy { token in
            guard let kind = HandleKind.of(token), let index = slot(token, as: kind) else { return false }
            return entries[index].resource != nil && seen.insert(index).inserted
        }
    }

    /// Whether these handles can leave the job that has them. The job is over
    /// when one cannot, whatever the others ended before.
    package func leaving(_ tokens: [UInt64]) -> Leaving {
        for token in tokens {
            guard let kind = HandleKind.of(token), kind.sending == .moves, let resource = batchResource(token) else { continue }
            let leaving = kind.exclusive(resource).leaveJob()
            if leaving != .leaves { return leaving }
        }
        return .leaves
    }

    /// Put handles in a message, all or none. A file gives access and stays
    /// here. Any other resource leaves this table. Nil means that one moved
    /// away before, comes twice, or has an operation in flight. Roc can have
    /// dropped a box by now, in the batch or answer that names it.
    package func send(_ tokens: [UInt64]) -> SentHandles? { give(tokens, closing: false) }

    private func give(_ tokens: [UInt64], closing: Bool) -> SentHandles? {
        guard !tokens.isEmpty else { return SentHandles.none }
        flushRouteTraces()
        var items: [SentHandles.Item] = []
        items.reserveCapacity(tokens.count)
        var moving = Set<Int>()
        for token in tokens {
            guard let kind = HandleKind.of(token), let index = slot(token, as: kind), let resource = entries[index].resource,
                  closing || kind.sending != .stays, kind.sending == .copies || entries[index].inFlight == 0 && moving.insert(index).inserted
            else {
                trace("sendRefused", Self.traceMoving(tokens))
                return nil
            }
            items.append((kind, resource))
        }
        for index in moving {
            entries[index].resource = nil
            counts[Int(HandleKind.of(entries[index].token)!.rawValue)] -= 1
        }
        if !moving.isEmpty { trace("send", Self.traceMoving(tokens)) }
        return SentHandles(items)
    }

    package func hasRoom(for kind: HandleKind) -> Bool {
        liveCount < limits.capacity && liveCount(of: kind) < limits.inTable(kind)
    }

    package func hasRoom(for message: SentHandles) -> Bool {
        let kinds = message.kinds
        var wanted: [HandleKind: Int] = [:]
        for kind in kinds { wanted[kind, default: 0] += 1 }
        return kinds.count <= limits.capacity - liveCount
            && wanted.allSatisfy { liveCount(of: $0.key) + $0.value <= limits.inTable($0.key) }
    }

    /// Take a message's handles, with a new box for each in the same order.
    /// Nil means that there is no room for all of them. The message then
    /// keeps them.
    package func receive(_ message: SentHandles) -> [UnsafeMutableRawPointer]? {
        guard message.count > 0 else { return [] }
        flushRouteTraces()
        guard hasRoom(for: message) else {
            trace("receiveRefused", message.kinds.map { Int64($0.rawValue) })
            return nil
        }
        return message.take().map { kind, resource in
            switch kind.sending {
            case .moves:
                return place(resource, as: kind, action: "receive")
            case .stays: fatal("a handle of kind \(kind.name) came in a message")
            case .copies:
                guard let box = mint(resource, as: kind) else { fatal("a shared handle has a limit for the app") }
                return box
            }
        }
    }

    /// The box of a handle that the host minted for a frame that is still in
    /// Roc. Nil means that no handle of this kind has the token.
    package func box(_ token: UInt64, as kind: HandleKind) -> UnsafeMutableRawPointer? {
        guard let index = slot(token, as: kind), entries[index].resource != nil, !entries[index].retired else { return nil }
        return table + index * RocBoxU64.stride + RocBoxU64.headerBytes
    }

    /// The job closes this handle, whose box Roc still has. The box then finds
    /// nothing, as after a message that took the resource away.
    package func close(_ token: UInt64) {
        guard let kind = HandleKind.of(token), let index = slot(token, as: kind), entries[index].resource != nil else { return }
        guard kind.isExclusive else { fatal("a handle of kind \(kind.name) is shared, so no job closes it") }
        guard let closing = give([token], closing: true) else { fatal("cannot close a handle during an operation") }
        closing.closeHere()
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
              entries[index].token != 0, !entries[index].retired,
              RocBoxU64.value(of: ptr + RocBoxU64.headerBytes) == entries[index].token
        else { fatal("roc_dealloc of a handle that is not live (offset \(offset))") }
        entries[index].retired = true
        // This queue is preallocated at table capacity. The allocator only
        // retires slots, leaving capture writes to the owning instance.
        retiredSlots.append(index)
        if HandleKind.of(entries[index].token)?.isExclusive == true { retiredMoving += 1 }
        return true
    }

    /// Record retirements in order before another traced operation changes
    /// the table or the owner leaves the turn or job.
    package func flushRouteTraces(mayWait: Bool = true) {
        guard record != nil else { return }
        let dropped = retiredSlots[tracedRetirements...]
        guard !dropped.isEmpty else { return }
        // One step for all of them. A snapshot follows a number of steps, and its
        // size follows the table, so a step for each would cost more in a large one.
        tracedRetirements = retiredSlots.count
        trace("route", Self.traceTokens(dropped.lazy.map { [self] in entries[$0].token }), mayWait: mayWait)
    }

    private func slot(_ token: UInt64, as kind: HandleKind) -> Int? {
        let index = HandleToken.index(of: token)
        guard token != 0, index >= 0, index < entries.count, HandleKind.of(token) == kind,
              entries[index].token == token else { return nil }
        return index
    }

    package func held(_ token: UInt64, as kind: HandleKind) -> HostResource? {
        flushRouteTraces()
        let resource = slot(token, as: kind).flatMap { entries[$0].retired ? nil : entries[$0].resource }
        trace("held", Self.traceToken(token) + [Int64(kind.rawValue), resource == nil ? 0 : 1])
        return resource
    }

    /// Start an operation on an open handle. Until `unpin`, its resource stays
    /// open. Roc can drop the box as it reads the token for this call, so a
    /// dropped handle counts as open until the table closes it. Nil means that
    /// the token is stale, or that the resource moved away (`hasMoved`). A job
    /// that is stopped in between never unpins, and the discard closes the
    /// resource.
    package func pin(_ token: UInt64, as kind: HandleKind) -> HostResource? {
        flushRouteTraces()
        let index = slot(token, as: kind).flatMap { entries[$0].hasMoved ? nil : $0 }
        if let index {
            entries[index].inFlight += 1
            operations += 1
        }
        trace("pin", Self.traceToken(token) + [Int64(kind.rawValue), index == nil ? 0 : 1])
        return index.flatMap { entries[$0].resource }
    }

    /// The operation ended. This closes the resource if Roc dropped its box
    /// meanwhile.
    package func unpin(_ token: UInt64, as kind: HandleKind) {
        flushRouteTraces()
        guard let index = slot(token, as: kind), entries[index].inFlight > 0 else { fatal("cannot end an operation that did not begin") }
        entries[index].inFlight -= 1
        operations -= 1
        let closes = entries[index].isClosable
        if closes { _ = releaseRetired { $0.token == token } }
        trace("unpin", Self.traceToken(token) + [closes ? 1 : 0])
    }

    /// The job calls the host. Close what Roc has dropped since the last
    /// call, so that a long job gives a connection back while it runs.
    package func closeDropped() {
        guard retiredMoving > 0 else { return }
        flushRouteTraces()
        let tokens = releaseRetired { $0.isClosable }
        if !tokens.isEmpty { trace("closeDropped", Self.traceTokens(tokens)) }
    }

    /// Release the retired slots that `ready` accepts, in retirement order.
    private func releaseRetired(_ ready: (Slot) -> Bool) -> [UInt64] {
        var indexes: [Int] = []
        var moving = 0
        retiredSlots.removeAll { index in
            let slot = entries[index]
            let isReady = ready(slot)
            if isReady {
                indexes.append(index)
            } else if HandleKind.of(slot.token)?.isExclusive == true {
                moving += 1
            }
            return isReady
        }
        guard !indexes.isEmpty else { return [] }
        tracedRetirements = retiredSlots.count
        retiredMoving = moving
        let shared = closesElsewhere ? sharedResources(at: indexes) : []
        let tokens = indexes.map { release($0) }
        // The slots have let go, so this list is all that the page holds.
        HandleClosing.letGo(consume shared)
        return tokens
    }

    /// The resources in these slots that others can hold too. The files of a kept
    /// input follow it, so that each of them also closes in a job of its own.
    private func sharedResources(at indexes: [Int]) -> [HandleClosing.Closing?] {
        var shared: [HandleClosing.Closing?] = []
        for index in indexes {
            guard let resource = entries[index].resource, let kind = HandleKind.of(entries[index].token), !kind.isExclusive else { continue }
            shared.append(HandleClosing.Closing(kind: kind, resource: resource))
            guard let input = resource as? KeptPreparationInput else { continue }
            for file in input.files.items { shared.append(HandleClosing.Closing(kind: file.kind, resource: file.resource)) }
        }
        return shared
    }

    /// Resolve tokens emitted in the current batch or worker answer. Roc
    /// can drop the last box before returning the batch that names it.
    package func batchResource(_ token: UInt64) -> HostResource? {
        guard let kind = HandleKind.of(token), let index = slot(token, as: kind) else { return nil }
        return entries[index].resource
    }

    package func batchFileResource(_ token: UInt64) -> HostResource? {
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
        guard slot.inFlight == 0 else { fatal("cannot release an unsent handle during an operation") }
        _ = release(index)
        trace("releaseUnsent", Self.traceToken(slot.token))
    }

    /// Replace the resource owned by a live slot without changing the token.
    /// The app counts the new one instead of the old one.
    @discardableResult
    package func update(_ token: UInt64, with value: HostResource, as kind: HandleKind) -> Bool {
        if kind.isExclusive { _ = kind.exclusive(value) }
        flushRouteTraces()
        guard let index = slot(token, as: kind), !entries[index].retired,
              let previous = entries[index].resource else {
            trace("update", Self.traceToken(token) + [Int64(kind.rawValue), 0, 0])
            return false
        }
        guard entries[index].inFlight == 0 else { fatal("cannot replace a handle's resource during an operation") }
        let replaced = previous !== value
        if replaced {
            entries[index].resource = value
            _ = kind.count.take(limit: .max)
            letGo(previous, kind)
        }
        trace("update", Self.traceToken(token) + [Int64(kind.rawValue), 1, replaced ? 1 : 0])
        return true
    }

    private func release(_ index: Int) -> UInt64 {
        let slot = entries[index]
        let kind = HandleKind.of(slot.token)!
        entries[index] = Slot(generation: slot.generation)
        freeSlots.append(index)
        if let resource = slot.resource {
            counts[Int(kind.rawValue)] -= 1
            letGo(resource, kind)
        }
        return slot.token
    }

    private func letGo(_ resource: HostResource, _ kind: HandleKind) {
        switch kind.sending {
        case .copies: kind.count.give()
        case .moves where closesElsewhere, .stays where closesElsewhere: HandleClosing.close(resource, kind)
        case .moves, .stays: kind.close(resource)
        }
    }

    /// The call returned. Release the slots Roc has retired, in retirement
    /// order. No operation outlives its call.
    package func drainReleased() -> [UInt64] {
        flushRouteTraces()
        guard operations == 0 else { fatal("a hosted function returned without ending its operation on a handle") }
        let tokens = releaseRetired { _ in true }
        trace("drainReleased", Self.traceTokens(tokens))
        return tokens
    }

    /// Release every resource. Keep the last generations so a reused table
    /// never resolves a token from before the discard.
    package func discard() {
        flushRouteTraces()
        for index in entries.indices where entries[index].token != 0 {
            _ = release(index)
        }
        retiredSlots.removeAll(keepingCapacity: true)
        retiredMoving = 0
        operations = 0
        tracedRetirements = 0
        freeSlots.removeAll(keepingCapacity: true)
        fresh = 0
        trace("discard", [], checkpoint: true)
    }

    // Snapshots encode the capacity, the number of slots minted so far and
    // each one's generation, kind, operations and whether it has a resource,
    // then the first fresh slot,
    // the free stack's length and entries, and the ordered retirement queue.
    private func trace(_ action: String, _ args: @autoclosure () -> [Int64], checkpoint: Bool = false, mayWait: Bool = true) {
        guard let record else { return }
        let steps = stepsSinceSnapshot ?? 0
        if stepsSinceSnapshot == nil {
            // The hook was installed at construction. This instance was empty
            // before its first action, which may already have mutated the table.
            record("", [Int64(limits.capacity), 0, 0, 0], mayWait)
        }
        record(action, args(), mayWait)
        if steps + 1 == 200 || checkpoint {
            var state = [Int64(limits.capacity), Int64(entries.count)]
            for index in entries.indices {
                let slot = entries[index]
                state.append(Int64(slot.generation))
                state.append(Int64(HandleKind.of(slot.token)?.rawValue ?? 0))
                state.append(Int64(slot.inFlight))
                state.append(slot.resource == nil ? 0 : 1)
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

    /// A file in a message changes nothing here, so the records leave it out.
    private static func traceMoving(_ tokens: [UInt64]) -> [Int64] {
        traceTokens(tokens.filter { HandleKind.of($0)?.isExclusive == true })
    }

    /// In one list, because a batch can release every handle of the page.
    private static func traceTokens(_ tokens: some Collection<UInt64>) -> [Int64] {
        var args: [Int64] = []
        args.reserveCapacity(tokens.count * 3)
        for token in tokens { args += traceToken(token) }
        return args
    }

    @inline(__always)
    private static func traceToken(_ token: UInt64) -> [Int64] {
        [Int64(HandleToken.index(of: token)), Int64(HandleToken.generation(of: token)), Int64(HandleToken.kindRaw(of: token))]
    }
}
