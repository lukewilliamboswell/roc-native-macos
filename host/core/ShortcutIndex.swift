/// The document key handlers of one window or sheet, by the chords that they
/// hear. A handler is known by its order, which is higher the later it was
/// mounted. `visits` counts the handlers that any use of it went over.
package struct ShortcutIndex {
    /// A handler's place under its chords.
    package final class Filing {
        fileprivate let order: UInt64
        fileprivate let chords: [Keymap.Chord]
        fileprivate var live = true

        fileprivate init(_ order: UInt64, chords: [Keymap.Chord]) {
            self.order = order
            self.chords = chords
        }
    }

    /// Filings by rising order. Those that left stay until they are half of
    /// it, so that taking all of them out costs in proportion to their number.
    /// The last one is always live.
    fileprivate struct Stack {
        var filings: [Filing] = []
        var gone = 0
    }

    private var stacks: [Keymap.Chord: Stack] = [:]
    package private(set) var visits: Int64 = 0

    package init() {}

    package var isEmpty: Bool { stacks.isEmpty }

    /// A handler keeps its order when its chords change.
    package mutating func file(_ order: UInt64, chords: Set<Keymap.Chord>) -> Filing {
        let filing = Filing(order, chords: Array(chords))
        for chord in filing.chords { visits += Int64(stacks[chord, default: Stack()].insert(filing)) }
        return filing
    }

    package mutating func remove(_ filing: Filing) {
        guard filing.live else { return }
        filing.live = false
        for chord in filing.chords {
            guard var stack = stacks.removeValue(forKey: chord) else { continue }
            visits += Int64(stack.removeOne())
            if !stack.filings.isEmpty { stacks[chord] = stack }
        }
    }

    /// The newest handler of these chords for which `hears` is true. A
    /// handler of several of them is asked once.
    package mutating func newest(of chords: [Keymap.Chord], hears: (UInt64) -> Bool) -> UInt64? {
        let found = chords.map { stacks[$0]?.filings ?? [] }
        var left = found.map { $0.count }
        while true {
            var next: Filing?
            for i in found.indices where left[i] > 0 {
                let last = found[i][left[i] - 1]
                if last.order > next?.order ?? 0 { next = last }
            }
            guard let next else { return nil }
            for i in found.indices where left[i] > 0 && found[i][left[i] - 1] === next { left[i] -= 1 }
            visits += 1
            if next.live, hears(next.order) { return next.order }
        }
    }

    /// Every handler of these chords. One of several of them can come twice.
    package mutating func all(of chords: [Keymap.Chord]) -> [UInt64] {
        var orders: [UInt64] = []
        for chord in chords {
            for filing in stacks[chord]?.filings ?? [] {
                visits += 1
                if filing.live { orders.append(filing.order) }
            }
        }
        return orders
    }
}

extension ShortcutIndex.Stack {
    /// Gives how many filings it went over: the new one and those behind it.
    fileprivate mutating func insert(_ filing: ShortcutIndex.Filing) -> Int {
        guard let last = filings.last, last.order > filing.order else {
            filings.append(filing)
            return 1
        }
        var low = 0, high = filings.count
        while low < high {
            let middle = (low + high) / 2
            if filings[middle].order < filing.order { low = middle + 1 } else { high = middle }
        }
        filings.insert(filing, at: low)
        return filings.count - low
    }

    /// One filing has left. Gives how many it went over to take out what left.
    fileprivate mutating func removeOne() -> Int {
        gone += 1
        var visited = 1
        while let last = filings.last, !last.live {
            _ = filings.popLast()
            gone -= 1
            visited += 1
        }
        if gone * 2 > filings.count {
            visited += filings.count
            filings = filings.filter { $0.live }
            gone = 0
        }
        return visited
    }
}
