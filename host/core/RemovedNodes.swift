import Synchronization

/// Counts the engine's nodes that the host removed and that are still in
/// memory. A node can be let go of on any thread, so a lock guards the count.
package enum RemovedNodes {
    package struct Count: Equatable, Sendable {
        /// How many were removed before the main thread last slept.
        package var removed: Int64 = 0
        /// How many of those are still in memory.
        package var kept: Int64 = 0
    }

    package struct Tally: Sendable {
        private var settled = Count()
        private var recent = Count()
        private var pass: UInt32 = 1

        package init() {}

        /// The mark that the node keeps until it is freed. It is never zero.
        package mutating func remove() -> UInt32 {
            recent.removed += 1
            recent.kept += 1
            return pass
        }

        package mutating func free(_ mark: UInt32) {
            if mark == pass { recent.kept -= 1 } else { settled.kept -= 1 }
        }

        /// What was removed so far has had its time: an autorelease pool of
        /// the pass that removed it has drained.
        package mutating func settle() {
            guard recent.removed > 0 else { return }
            settled.removed += recent.removed
            settled.kept += recent.kept
            recent = Count()
            pass = pass == .max ? 1 : pass + 1
        }

        package var count: Count { settled }
    }

    private static let tally = Mutex(Tally())

    package static func remove() -> UInt32 { tally.withLock { $0.remove() } }
    package static func free(_ mark: UInt32) { tally.withLock { $0.free(mark) } }
    package static func settle() { tally.withLock { $0.settle() } }
    package static var count: Count { tally.withLock { $0.count } }
}
