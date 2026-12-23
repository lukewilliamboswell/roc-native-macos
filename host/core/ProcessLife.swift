/// How a program ended.
package enum ProcessExit: Equatable, Sendable {
    case exited(UInt8), signalled(UInt8)
}

/// What the host may do with the number of a program that it started. macOS gives the
/// number to another program once the host has taken the end of this one, so nothing may
/// signal it then. The job, the watch and a quit ask here under one lock, and act before
/// they let it go (models/cmd_process.qnt).
package struct ProcessLife: Equatable, Sendable {
    /// A program that has ended keeps its number until the host closes it, so that what
    /// it started can still be ended with it.
    package private(set) var exit: ProcessExit?
    package private(set) var isStarted = false
    package private(set) var isClosed = false
    package private(set) var isReaped = false
    /// The program was told to end, and some of its group can still run. A signal misses a
    /// process that the group starts at that moment, so the host repeats it until macOS
    /// finds nobody to signal.
    package private(set) var isEnding = false
    /// Signals after the end that still found somebody. A process that waits in the system
    /// ends when it leaves it, and may not for long, so the host stops asking.
    private var misses = 0
    package static let mostMisses = 10

    /// The milliseconds until the next signal, which grow with each, or nil for none.
    package var pause: Int? { isEnding && misses > 0 ? 1 << (misses - 1) : nil }

    package init() {}

    // Each of these says whether to signal the group before the lock goes. `signalled`
    // follows with what macOS answered.

    /// The system started it. `isEnding`: the app quits, so it ends at once.
    package mutating func start(isEnding: Bool) -> Bool {
        isStarted = true
        self.isEnding = isEnding
        return isEnding
    }

    /// The watch found that it has ended, or looks again. The first answer stays.
    package mutating func found(_ exit: ProcessExit) -> Bool {
        guard isStarted, !isReaped else { return false }
        if self.exit == nil { self.exit = exit }
        return isEnding
    }

    /// `kill!`, or the app quits.
    package mutating func kill() -> Bool {
        guard isStarted, !isReaped else { return false }
        (isEnding, misses) = (true, 0)
        return true
    }

    /// Nobody has it any more.
    package mutating func close() -> Bool {
        guard !isClosed else { return false }
        isClosed = true
        return kill()
    }

    /// Whether to take the end of the program now, which frees its number.
    package mutating func signalled(noneIsLeft: Bool) -> Bool {
        guard exit != nil else { return false }
        if !noneIsLeft { misses += 1 }
        guard noneIsLeft || misses > Self.mostMisses else { return false }
        isEnding = false
        isReaped = isClosed
        return isReaped
    }
}
