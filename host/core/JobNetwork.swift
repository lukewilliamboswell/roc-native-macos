import Synchronization

/// The network that jobs reach.
package enum JobNetwork {
    /// A spec has none, unless its connections are live.
    package static let isAbsent = Atomic(false)
}

/// The programs that jobs start.
package enum JobPrograms {
    /// A spec has none, unless they are live.
    package static let isAbsent = Atomic(false)
}
