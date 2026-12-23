import Synchronization

/// How far a transfer or a job has come.
package struct ProgressReport: Sendable, Equatable {
    package enum Direction: UInt8, Sendable { case sending = 1, receiving = 2 }
    /// The tag of an answer with a report. It is never a request's last one.
    package static let tag: UInt16 = 26

    package let direction: Direction
    package let done: UInt64
    package let total: UInt64?

    package init(_ direction: Direction = .receiving, done: UInt64, total: UInt64?) {
        (self.direction, self.done, self.total) = (direction, done, total)
    }

    /// `direction:u8 done:u64 known:u8 total:u64`
    package var body: [UInt8] {
        var bytes = [direction.rawValue]
        Wire.putU64(&bytes, done)
        bytes.append(total == nil ? 0 : 1)
        Wire.putU64(&bytes, total ?? 0)
        return bytes
    }
}

/// The newest report of one request (models/job_progress.qnt). Its producer puts
/// one in as often as it likes, and the main thread takes it when it is due. The
/// lock is held for a few instructions and never across a call.
package struct ProgressSlot: ~Copyable, Sendable {
    /// The newest report, and how many its producer made since the last one was
    /// taken. `time` is what the job knew of the clock.
    package struct Newest: Sendable {
        package let report: ProgressReport
        package let time: JobTime?
        package let made: Int
    }
    /// Whether the main thread must hear of a report: it has read every one before.
    /// `closed` means that the request has gone, and that its producer works on.
    package enum Put { case first, later, closed }

    // Swift 6.2 crashes on the class of another module that holds a slot when this is private.
    package struct State {
        var unread: Newest?
        var isClosed = false
    }
    private let state = Mutex(State())

    package init() {}

    package func put(_ report: ProgressReport, at time: JobTime? = nil) -> Put {
        state.withLock { state in
            if state.isClosed { return .closed }
            let before = state.unread?.made ?? 0
            state.unread = Newest(report: report, time: time, made: before + 1)
            return before == 0 ? .first : .later
        }
    }

    /// The newest report that the main thread has yet to read.
    package func take() -> Newest? {
        state.withLock { state in
            defer { state.unread = nil }
            return state.unread
        }
    }

    /// The same when the request ends or goes. What comes later goes nowhere, and no
    /// report can come between the two.
    @discardableResult
    package func finish() -> Newest? {
        state.withLock { state in
            defer { state = State(isClosed: true) }
            return state.unread
        }
    }

    #if HOST_TEST
    var unread: ProgressReport? { state.withLock { $0.unread?.report } }
    var isClosed: Bool { state.withLock { $0.isClosed } }
    #endif
}
