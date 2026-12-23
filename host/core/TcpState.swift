import Foundation

/// What macOS reported for a failure of a connection.
package enum TcpCause: Equatable, Sendable {
    case posix(Int32), dns(Int32), noFixture
}

/// Why a read or a write has no more to do.
package enum TcpEnd: Equatable, Sendable {
    case closed, reset, timedOut
    case unavailable(TcpCause)

    package init(_ cause: TcpCause) {
        switch cause {
        case .posix(ECONNRESET), .posix(EPIPE): self = .reset
        case .posix(ETIMEDOUT): self = .timedOut
        default: self = .unavailable(cause)
        }
    }
}

/// Why a connection did not open.
package enum TcpRefusal: Equatable, Sendable {
    case nameNotFound, refused, unreachable, localNetworkDenied, timedOut
    case unavailable(TcpCause)

    package init(_ cause: TcpCause) {
        switch cause {
        case .posix(ECONNREFUSED): self = .refused
        case .posix(ENETUNREACH), .posix(EHOSTUNREACH), .posix(ENETDOWN): self = .unreachable
        case .posix(ETIMEDOUT): self = .timedOut
        // No such name, and a name with no address (DNSServiceErrorType).
        case .dns(-65538), .dns(-65554): self = .nameNotFound
        default: self = .unavailable(cause)
        }
    }
}

/// How far a connection is on its way to being open.
package enum TcpOpening: Equatable, Sendable {
    /// With what macOS last said about it.
    case underWay(TcpRefusal?)
    case open
    case failed(TcpRefusal)

    /// macOS found no way to the peer. Unless it gave up, it waits for one, such as
    /// for a person to allow the local network. A refusal and an unknown name don't
    /// change by waiting.
    package mutating func stopped(_ refusal: TcpRefusal?, forGood: Bool) {
        guard case .underWay(let before) = self else { return }
        let isOver = forGood || refusal == .refused || refusal == .nameNotFound
        self = isOver ? .failed(refusal ?? .timedOut) : .underWay(refusal ?? before)
    }

    /// What to tell the job, or nil while it waits. `isLate`: the time to connect is over.
    package func answer(isLate: Bool, isDeniedLocally: @autoclosure () -> Bool) -> TcpOpening? {
        guard case .underWay(let said) = self else { return self }
        guard isLate else { return nil }
        return .failed(isDeniedLocally() ? .localNetworkDenied : said ?? .timedOut)
    }
}

/// One open connection without its transport: what a job may take of what came,
/// and what the host asks macOS for next. The host changes it under a lock that
/// is never held during a wait. Reading and writing share only the end.
package struct TcpState: Equatable, Sendable {
    /// The most bytes of one receive and of one send.
    package static let piece = 64 << 10
    private let piece: Int
    /// The most bytes of one read.
    package static let mostRead = 1 << 20

    package private(set) var isClosed = false
    /// Received and not read. It is the rest of one receive, never more.
    package private(set) var kept = 0
    package private(set) var isReceiving = false
    package private(set) var sending = 0
    /// The peer sends no more. It can still read.
    package private(set) var peerEnded = false
    package private(set) var failure: TcpEnd?

    package init(piece: Int = Self.piece) { self.piece = piece }

    package enum Read: Equatable, Sendable {
        /// Take this many of the bytes kept.
        case take(Int)
        /// Ask macOS for bytes, and wait.
        case receive
        /// Bytes were asked for before.
        case wait
        case end(TcpEnd)
    }

    /// A job wants at most `most` bytes, more than none.
    package mutating func read(most: Int) -> Read {
        if isClosed { return .end(.closed) }
        if kept > 0 {
            let count = min(kept, most)
            kept -= count
            return .take(count)
        }
        // It can still bring bytes that came before a failure.
        if isReceiving { return .wait }
        if let failure { return .end(failure) }
        if peerEnded { return .end(.closed) }
        isReceiving = true
        return .receive
    }

    /// The receive ended. What came before a failure or the peer's end is still
    /// there to read. False when nobody can read it any more.
    package mutating func received(_ count: Int, isLast: Bool, failure: TcpEnd? = nil) -> Bool {
        precondition(isReceiving && kept == 0 && count <= piece)
        isReceiving = false
        if isClosed { return false }
        kept = count
        if isLast { peerEnded = true }
        fail(failure)
        return true
    }

    package enum Write: Equatable, Sendable {
        /// Give macOS this many of the bytes left, and wait.
        case send(Int)
        case wait
        case done
        case end(TcpEnd)
    }

    /// A job has `left` bytes to send.
    package mutating func write(left: Int) -> Write {
        if isClosed { return .end(.closed) }
        if let failure { return .end(failure) }
        if sending > 0 { return .wait }
        if left == 0 { return .done }
        sending = min(left, piece)
        return .send(sending)
    }

    /// macOS took the piece, or could not.
    package mutating func sent(failure: TcpEnd? = nil) {
        precondition(sending > 0)
        sending = 0
        if !isClosed { fail(failure) }
    }

    /// The connection failed. The first reason stays.
    package mutating func fail(_ reason: TcpEnd?) {
        if failure == nil { failure = reason }
    }

    /// Whether this is what closes it. What was kept is dropped.
    package mutating func close() -> Bool {
        if isClosed { return false }
        isClosed = true
        kept = 0
        return true
    }
}
