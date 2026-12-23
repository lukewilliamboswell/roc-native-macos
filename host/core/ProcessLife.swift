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

    package init() {}

    /// What to do before the lock goes.
    package struct Step: Equatable, Sendable {
        /// End the program and what it started.
        package var signals = false
        /// Take the end of the program, which frees its number.
        package var reaps = false
    }

    /// The system started it. `isEnding`: the app quits, so it ends at once.
    package mutating func start(isEnding: Bool) -> Step {
        isStarted = true
        return Step(signals: isEnding)
    }

    /// The watch found that it has ended. The first answer stays.
    package mutating func found(_ exit: ProcessExit) -> Step {
        guard isStarted, !isReaped else { return Step() }
        if self.exit == nil { self.exit = exit }
        isReaped = isClosed
        return Step(reaps: isClosed)
    }

    /// `kill!`, or the app quits.
    package func kill() -> Step { Step(signals: isStarted && !isReaped) }

    /// Nobody has it any more. One that has yet to end is taken when it has.
    package mutating func close() -> Step {
        guard !isClosed else { return Step() }
        isClosed = true
        guard isStarted else { return Step() }
        isReaped = exit != nil
        return Step(signals: true, reaps: isReaped)
    }
}
