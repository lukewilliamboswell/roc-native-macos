import Synchronization

/// The network that jobs reach.
package enum JobNetwork {
    /// A spec has none, unless its connections are live.
    package static let isAbsent = Atomic(false)
}
