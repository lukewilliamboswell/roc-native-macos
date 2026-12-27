import Foundation

/// What macOS reported for a failure of a connection.
package enum TcpCause: Equatable, Sendable {
    case posix(Int32), dns(Int32), tls(Int32), noFixture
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
    case untrusted(TcpDistrust)
    case unavailable(TcpCause)

    /// The other side went away before the connection was open.
    package static let left = TcpRefusal.unavailable(.posix(ECONNRESET))

    package init(_ cause: TcpCause) {
        switch cause {
        case .posix(ECONNREFUSED): self = .refused
        case .posix(ENETUNREACH), .posix(EHOSTUNREACH), .posix(ENETDOWN): self = .unreachable
        case .posix(ETIMEDOUT): self = .timedOut
        // No such name, and a name with no address (DNSServiceErrorType).
        case .dns(-65538), .dns(-65554): self = .nameNotFound
        // macOS names one end during a handshake by what it met first: the reset, a write after it, or
        // that TLS was over (errSSLClosedGraceful, errSSLClosedAbort and errSSLClosedNoNotify).
        case .posix(ECONNRESET), .posix(EPIPE), .tls(-9805), .tls(-9806), .tls(-9816): self = .left
        case .tls(let code): self = .untrusted(.handshakeFailed(code))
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
    /// for a person to allow the local network. A refusal, an unknown name and a failed
    /// handshake don't change by waiting.
    package mutating func stopped(_ refusal: TcpRefusal?, forGood: Bool) {
        guard case .underWay(let before) = self else { return }
        let isOver = switch refusal {
        case .refused, .nameNotFound, .untrusted: true
        default: forGood
        }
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
    /// The most bytes of one read, and of one line before its `\n`.
    package static let mostRead = 1 << 20
    private let mostLine: Int

    package private(set) var isClosed = false
    /// Received and not read. It is the rest of one receive, never more.
    package private(set) var kept = 0
    /// What line reads put into one piece and nobody has read. It comes before `kept`.
    package private(set) var held = 0
    /// How many of these have no `\n`. No line read looks at them again.
    package private(set) var searched = 0
    package private(set) var isReceiving = false
    package private(set) var sending = 0
    /// macOS could not take a piece, so the write that it was of is not whole.
    package private(set) var isUnsent = false
    /// macOS has no more bytes: a receive was the last, or brought none. The peer can
    /// still read, unless the connection failed.
    package private(set) var isDrained = false
    package private(set) var failure: TcpEnd?

    package init(piece: Int = Self.piece, mostLine: Int = Self.mostRead) {
        self.piece = piece
        self.mostLine = mostLine
    }

    package enum Read: Equatable, Sendable {
        /// Take this many of the bytes kept.
        case take(Int)
        /// Take this many of the bytes held.
        case takeHeld(Int)
        /// Ask macOS for bytes, and wait.
        case receive
        /// Bytes were asked for before.
        case wait
        case end(TcpEnd)
    }

    /// A job wants at most `most` bytes, more than none.
    package mutating func read(most: Int) -> Read {
        if isClosed { return .end(.closed) }
        if held > 0 {
            let count = min(held, most)
            held -= count
            searched = max(0, searched - count)
            return .takeHeld(count)
        }
        if kept > 0 {
            let count = min(kept, most)
            kept -= count
            return .take(count)
        }
        if isReceiving { return .wait }
        // Bytes that came before a failure can still be with macOS.
        if isDrained { return .end(failure ?? .closed) }
        isReceiving = true
        return .receive
    }

    package enum Line: Equatable, Sendable {
        /// Take this many of the bytes held, up to and with the `\n`.
        case take(Int)
        /// Take the bytes held. The peer ended without a `\n`.
        case last(Int)
        case receive, wait
        case tooLarge
        case end(TcpEnd)
    }

    /// A job wants the next line. The caller holds what was kept by now. `ending` finds
    /// the first `\n` in a range of the bytes held, and says where the next line starts.
    package mutating func line(ending: (Range<Int>) -> Int?) -> Line {
        if isClosed { return .end(.closed) }
        held += kept
        kept = 0
        let unsearched = searched..<max(searched, min(held, mostLine + 1))
        if let next = unsearched.isEmpty ? nil : ending(unsearched) {
            held -= next
            searched = 0
            return .take(next)
        }
        searched = unsearched.upperBound
        if held > mostLine { return .tooLarge }
        if isReceiving { return .wait }
        if isDrained {
            guard held > 0, failure == nil else { return .end(failure ?? .closed) }
            defer { (held, searched) = (0, 0) }
            return .last(held)
        }
        isReceiving = true
        return .receive
    }

    /// The receive ended. With a failure it can bring bytes from before, and more of
    /// them can come with the next. False when nobody can read it any more.
    package mutating func received(_ count: Int, isLast: Bool, failure: TcpEnd? = nil) -> Bool {
        precondition(isReceiving && kept == 0 && count <= piece)
        isReceiving = false
        if isClosed { return false }
        kept = count
        if isLast || count == 0 { isDrained = true }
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
        // A failure after macOS took the last piece is for the next read: the peer can have
        // answered before it cut the connection off.
        if let failure, left > 0 || sending > 0 || isUnsent { return .end(failure) }
        if sending > 0 { return .wait }
        if left == 0 { return .done }
        sending = min(left, piece)
        return .send(sending)
    }

    /// macOS took the piece, or could not.
    package mutating func sent(failure: TcpEnd? = nil) {
        precondition(sending > 0)
        sending = 0
        guard !isClosed, let failure else { return }
        isUnsent = true
        fail(failure)
    }

    /// The connection failed. The first reason stays.
    package mutating func fail(_ reason: TcpEnd?) {
        if failure == nil { failure = reason }
    }

    /// Whether this is what closes it. What was kept is dropped.
    package mutating func close() -> Bool {
        if isClosed { return false }
        isClosed = true
        (kept, held, searched) = (0, 0, 0)
        return true
    }

    /// The limits and the state in the order of a recorded state.
    package var numbers: [Int] {
        [piece, mostLine, kept, held, searched, isReceiving ? 1 : 0, sending,
         isDrained ? 1 : 0, failure == nil ? 0 : 1, isClosed ? 1 : 0, isUnsent ? 1 : 0]
    }
}
