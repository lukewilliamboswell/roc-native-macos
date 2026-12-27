/// Events or answers in the order in which they came. It counts each one that
/// it hands out or looks at, as `queue-visit`, so whoever searches it for each
/// of its entries shows in a spec and in a recording.
///
/// It isn't generic, because a generic type links runtime symbols that the
/// catalog doesn't have.
package struct CountedQueue {
    private var entries: [QueuedEvent?] = []
    /// The first entry that has not left.
    private var head = 0
    private var visits: Int64 = 0

    package init() {}

    package var count: Int { entries.count - head }
    package var isEmpty: Bool { count == 0 }
    /// The next to leave. Looking at it is free, as taking it counts.
    package var first: QueuedEvent? { isEmpty ? nil : entries[head] }

    package mutating func append(_ entry: QueuedEvent) { entries.append(entry) }

    /// Before all others.
    package mutating func prepend(_ entry: QueuedEvent) {
        if head > 0 {
            head -= 1
            entries[head] = entry
        } else {
            // `insert` links a runtime symbol that the catalog doesn't have.
            entries.replaceSubrange(0..<0, with: [entry])
        }
    }

    /// Before all others, in this order.
    package mutating func prepend(_ older: [QueuedEvent]) {
        guard !older.isEmpty else { return }
        visits += Int64(older.count)
        entries.replaceSubrange(0..<head, with: older)
        head = 0
    }

    /// Before all others, and in the order that they have.
    package mutating func prepend(_ older: CountedQueue) {
        visits += older.visits
        if isEmpty {
            (entries, head) = (older.entries, older.head)
        } else if !older.isEmpty {
            var older = older
            prepend(older.all())
        }
    }

    /// Behind this many others.
    package mutating func insert(_ entry: QueuedEvent, at place: Int) {
        entries.replaceSubrange((head + place)..<(head + place), with: [entry])
    }

    package mutating func removeFirst() -> QueuedEvent {
        let entry = entries[head]!
        entries[head] = nil
        head += 1
        visits += 1
        // An entry moves at most once for each one that has left.
        if head * 2 >= entries.count {
            entries.removeFirst(head)
            head = 0
        }
        return entry
    }

    /// Take out every entry for which `leaves` holds.
    package mutating func removeAll(where leaves: (QueuedEvent) -> Bool) -> [QueuedEvent] {
        var removed: [QueuedEvent] = [], kept: [QueuedEvent?] = []
        for entry in all() {
            if leaves(entry) { removed.append(entry) } else { kept.append(entry) }
        }
        entries = kept
        head = 0
        return removed
    }

    package mutating func all() -> [QueuedEvent] {
        visits += Int64(count)
        var all: [QueuedEvent] = []
        all.reserveCapacity(count)
        for index in head..<entries.count { all.append(entries[index]!) }
        return all
    }

    /// What it has counted since the last call.
    package mutating func takeVisits() -> Int64 {
        defer { visits = 0 }
        return visits
    }
}
