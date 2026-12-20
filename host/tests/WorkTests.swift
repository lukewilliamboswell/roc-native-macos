@MainActor
enum WorkTests {
    static let cases = [
        Case("WorkTests.generatedDeltas") {
            let names = [
                "roc-turn", "command-bytes", "view-create", "view-remove", "attr-apply",
                "refresh", "arrange", "layout-pass", "fitting-size", "window-resize",
                "list-reload", "list-row-reload", "row-materialize", "display-forced",
            ]
            let ops = WorkOp.allCases
            try check(ops.map(\.name) == names, "The native counter names or order changed.")
            try check(MemoryLayout<WorkCounters>.size == names.count * MemoryLayout<Int64>.size,
                      "The counters must fit in one inline value.")
            var state: UInt64 = 0x419
            var cumulative = WorkCounters()
            for length in 0...200 {
                let before = cumulative
                var expected: [WorkOp: Int64] = [:]
                for _ in 0..<length {
                    state = state &* 6364136223846793005 &+ 1
                    let op = ops[Int((state >> 32) % UInt64(ops.count))]
                    let amount = Int64(state >> 56)
                    cumulative[op] += amount
                    expected[op, default: 0] += amount
                }
                let forward = WorkCounters.delta(from: before, to: cumulative)
                let backward = WorkCounters.delta(from: cumulative, to: before)
                var combined = before
                combined.add(forward)
                for op in ops {
                    try check(forward[op] == expected[op, default: 0] && combined[op] == cumulative[op],
                              "Wrong \(op.name) delta for a sequence of \(length) increments.")
                    try check(backward[op] == 0, "A decreasing \(op.name) did not saturate.")
                }
            }
        },
        Case("WorkTests.judgesEveryCounter") {
            let exempt: Set<WorkOp> = [.rocTurn, .commandBytes, .layoutPass, .displayForced]
            var seed: UInt64 = 0x51ac
            for index in 0..<2048 {
                seed = seed &* 6364136223846793005 &+ 1
                let changed = Int64((seed >> 24) % 64)
                let limit = max(256, changed * 16)
                let duration = 16_000_000 + Int64(seed % 3) - 1
                var work = WorkCounters()
                var expected: [WorkBudget.Finding] = []
                for op in WorkOp.allCases {
                    seed = seed &* 6364136223846793005 &+ 1
                    let value = limit + Int64((seed >> 20) % 5) - 2
                    work[op] = value
                    if !exempt.contains(op) && value > limit {
                        expected.append(.init(op: op, value: value, allowance: limit))
                    }
                }
                if duration > 16_000_000 {
                    expected.append(.init(op: nil, value: duration, allowance: 16_000_000))
                }
                let mount = index % 4 == 0
                let result = WorkBudget.judge(work, changed: changed, duration: duration, mount: mount)
                try check(result == (mount ? [] : expected), "Incorrect budget findings at case \(index).")
            }
            var all = WorkCounters()
            for op in WorkOp.allCases { all[op] = Int64.max }
            try check(WorkBudget.judge(all, changed: .max, duration: 0, mount: false).isEmpty, "The allowance overflowed.")
            try check(WorkBudget.judge(all, changed: 0, duration: 16_000_001, mount: false).count == 11,
                      "A relayout without changed nodes did not check every budget.")
        },
        Case("WorkTests.slowAndCounterOnOneLine") {
            var limiter = WorkBudget.Limiter()
            try check(limiter.report(at: 0, count: 2, slow: true) == 0, "Lost the first budget line.")
            try check(limiter.report(at: 1_000_000_000, count: 3, slow: true) == 0, "Counted a visible slow finding.")
            try check(limiter.report(at: 1_000_000_001, count: 2, slow: true) == nil, "Printed two lines.")
            try check(limiter.report(at: 2_000_000_000, count: 1, slow: true) == 3, "Lost held findings.")
        },
        Case("WorkTests.heldFindings") {
            var limiter = WorkBudget.Limiter()
            var last: UInt64?
            var time: UInt64 = 0
            var held = 0
            for index in 0..<2048 {
                time += UInt64(index % 9) * 50_000_000
                let count = index % 12
                let slow = index % 5 < 2 && count > 0
                let line = limiter.report(at: time, count: count, slow: slow)
                let due = last.map { time >= $0 + 1_000_000_000 } ?? true
                if count > 0 && due {
                    try check(line == held, "The next budget line lost findings at \(index).")
                    last = time
                    held = max(0, count - (slow ? 2 : 1))
                } else {
                    try check(line == nil, "Budget lines were closer than one second at \(index).")
                    held += count
                }
            }
        },
        Case("WorkTests.saturationIsPerCounter") {
            var before = WorkCounters()
            before[.viewRemove] = Int64.max
            var after = WorkCounters()
            after[.viewCreate] = Int64.max
            let change = WorkCounters.delta(from: before, to: after)
            try check(change[.viewRemove] == 0 && change[.viewCreate] == Int64.max, "Counters must saturate independently.")
            try check(before.liveViews == 0 && after.liveViews == Int64.max, "The live view count must saturate at zero.")
        },
    ]
}
