import HostCore
import Synchronization

/// The updates of one stream that the page has yet to read
/// (models/stream_delivery.qnt). The job adds one at
/// a time and the main thread takes all of them at once. They stay unread until
/// the page's turn with them has ended, so a stream never has more than its limit
/// in the host. The lock is held for one of these steps, never across a wait.
final class StreamQueue: Sendable {
    /// What a job may have unread before it waits. One update always fits.
    static let mostUpdates = 256, mostBytes = 64 << 10

    /// Takes an action and its numbers, or no action and the state.
    typealias Record = @Sendable (String, [Int64]) -> Void

    enum Offer { case queued(isFirst: Bool), full }

    struct Frame {
        /// `count:u32 (length:u32 bytes)*count`
        let payload: [UInt8]
        let count: Int
        /// The job's time under a given clock when it sent the newest of them.
        let time: JobTime?
    }

    private struct State {
        var framed: [UInt8] = []
        var queued = Load()
        var time: JobTime?
        /// The frames that the page took, oldest first, until its turn with each
        /// has ended. A run loop inside a turn can let a second one in.
        var reading: [Load] = []
        /// The size of the update that the job waits with.
        var wanted: Int?
        var isClosed = false
        /// The steps since the last recorded state. Nil before the first.
        var steps: Int?

        func fits(_ size: Int) -> Bool {
            let unread = reading.reduce(queued, +)
            return unread.count == 0 || unread.count < StreamQueue.mostUpdates && unread.bytes + size <= StreamQueue.mostBytes
        }
    }
    private struct Load {
        var count = 0, bytes = 0
        static func + (a: Load, b: Load) -> Load { Load(count: a.count + b.count, bytes: a.bytes + b.bytes) }
    }

    private let state = Mutex(State())
    /// Set when the update that the job waits with fits.
    let room = ZlEvent()
    private let record: Record?

    init(record: Record? = nil) {
        self.record = record
        state.withLock { save(&$0) }
    }

    /// Record a step once it has made all its changes, with the state now and then. A frame and a wait each have a
    /// step, and a single update has none, so a recording doesn't grow with those.
    private func note(_ state: inout State, _ action: String, _ args: [Int]) {
        guard let record else { return }
        record(action, args.map(Int64.init))
        state.steps = (state.steps ?? 0) + 1
        if state.steps == 64 { save(&state) }
    }

    private func save(_ state: inout State) {
        guard let record else { return }
        let frames = state.reading.flatMap { [$0.count, $0.bytes] }
        record("", ([Self.mostUpdates, Self.mostBytes, state.queued.count, state.queued.bytes,
                     state.wanted ?? -1, state.isClosed ? 1 : 0] + frames).map(Int64.init))
        state.steps = 0
    }

    /// Add an update, or leave it with the job, which waits for `room` and offers
    /// it again. `work` counts it before the page can take it.
    func offer(_ update: UnsafeRawBufferPointer, at time: JobTime? = nil, counting work: RequestWork? = nil) -> Offer {
        state.withLock { state in
            // The page has gone. The job is about to be stopped, or saves.
            if state.isClosed {
                work?.count(.updateSent)
                return .queued(isFirst: false)
            }
            guard state.fits(update.count) else {
                state.wanted = update.count
                note(&state, "full", [update.count, state.queued.count, state.queued.bytes])
                return .full
            }
            work?.count(.updateSent)
            state.wanted = nil
            if state.framed.isEmpty { Wire.putU32(&state.framed, 0) }
            Wire.putU32(&state.framed, UInt32(update.count))
            state.framed.append(contentsOf: update)
            state.queued.count += 1
            state.time = time
            state.queued.bytes += update.count
            return .queued(isFirst: state.queued.count == 1)
        }
    }

    /// All queued updates, or nil when there are none.
    func take() -> Frame? {
        state.withLock { state in
            guard state.queued.count > 0 else { return nil }
            let frame = state.queued
            var payload: [UInt8] = []
            swap(&payload, &state.framed)
            withUnsafeBytes(of: UInt32(frame.count).littleEndian) { payload.replaceSubrange(0..<4, with: $0) }
            state.reading.append(frame)
            state.queued = Load()
            note(&state, "take", [frame.count, frame.bytes])
            return Frame(payload: payload, count: frame.count, time: state.time)
        }
    }

    /// The page's turn with the oldest frame that it took has ended.
    func finishReading() {
        let hasRoom = state.withLock { state in
            guard !state.reading.isEmpty else { return false }
            state.reading.removeFirst()
            let hasRoom = state.wanted.map(state.fits) ?? false
            if hasRoom { state.wanted = nil }
            note(&state, "finishReading", [state.queued.count, state.queued.bytes, hasRoom ? 1 : 0])
            return hasRoom
        }
        if hasRoom { room.set() }
    }

    /// Nobody reads the rest. The job's stop ends its wait.
    func close() {
        state.withLock { state in
            guard !state.isClosed else { return }
            state.framed = []
            state.queued = Load()
            state.isClosed = true
            note(&state, "close", [])
        }
    }

    /// The page has gone and its job goes on to its end, also if it waits.
    func stopReading() {
        close()
        room.set()
    }

    var unread: (queued: Int, reading: [Int]) { state.withLock { ($0.queued.count, $0.reading.map(\.count)) } }
    var isClosed: Bool { state.withLock { $0.isClosed } }

    var hasUnread: Bool { state.withLock { $0.queued.count > 0 || !$0.reading.isEmpty } }
    /// The job waits until the page has read more.
    var isFull: Bool { state.withLock { $0.wanted != nil } }
}
