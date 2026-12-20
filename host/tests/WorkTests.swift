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
