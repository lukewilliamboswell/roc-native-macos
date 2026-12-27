@testable import HostCore
@testable import HostTestSupport
import Synchronization

@MainActor
enum WorkTests {
    static let cases: [Case] = [
        Case("WorkTests.generatedDeltas") {
            let names = specWorkCounterNames
            let ops = WorkOp.allCases
            // AppKit chooses when to draw and the system when to wake the app, so a spec cannot bound either.
            try check(ops.filter { $0 != .textDraw && $0 != .wakeWithoutTurn }.map(\.name) == names, "The native counter names or order changed.")
            try check(MemoryLayout<WorkCounters>.size == ops.count * MemoryLayout<Int64>.size,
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
        // A spec bounds a request's work in a run that records nothing.
        Case("WorkTests.requestWorkNeedsNoRecording") {
            let requests = Requests(pending: Pending()), total = RequestCounts(), known = RequestCounts()
            (requests.specWork, requests.knownWork) = (total, known)
            var reads: Int64 = 0
            let payload = Wire.serviceAnswer(tag: 18, [], handleCount: 0, last: true)
            let ends: [(name: String, end: @MainActor (ServiceRequest) -> Void)] = [
                ("answered", { requests.answered($0, .last(.ok), bytes: payload.count); requests.finish($0) }),
                ("cancelled", { requests.cancel($0.id, cancelHeld: { _ in false }, drop: { _ in }) }),
                ("torn down", { _ in requests.teardown() }),
            ]
            // The step of a spec that has a read can't depend on when it was made.
            for (id, (name, end)) in zip(UInt64(1)..., ends) {
                requests.begin(id, kind: 13, handler: nil, allowsUpdates: false)
                let request = try require(requests[id]?.request, "The request did not start.")
                var work = requests[id]?.work
                let moments: [(String, @MainActor () -> Void)] = [
                    ("woke the main thread", { work?.count(.mainWake) }), ("was \(name)", { end(request) }), ("let go of its work", { work = nil }),
                ]
                for (moment, hear) in moments {
                    work?.count(.fileRead)
                    try check(known.read().fileRead == reads && total.read().fileRead == reads + 1, "Before its request \(moment), a read must be in the total alone.")
                    hear()
                    reads += 1
                    try check(known.read().fileRead == reads, "A step lacks a read once its request \(moment).")
                }
            }
        },
        Case("WorkTests.workWithoutAnEndBelongsToTheRequest") {
            for ends in [true, false] {
                let found = Mutex<[String]>([])
                var work: RequestWork? = RequestWork { part, counts in found.withLock { $0.append("\(part.rawValue) \(counts.fileRead)") } }
                work?.count(.fileRead)
                if ends { work?.end() }
                work?.count(.fileRead, by: 2)
                work = nil
                let lines = found.withLock { $0 }
                try check(lines == (ends ? ["request 1", "after-end 2"] : ["request 3"]), "The counts went to \(lines).")
            }
        },
        // Each read of a request is in one measurement, or in the end's.
        Case("WorkTests.requestWorkAfterAMeasurementIsNotLost") {
            let steps = SpecSteps("roc-spec 1")
            func measured() -> Int64 { steps.measure(WorkCounters()).fileRead }
            func read(_ count: Int) { RequestWork(total: steps.requestWork, known: steps.knownWork).count(.fileRead, by: count) }
            read(1)
            try check(measured() == 1, "The mount's read was not measured.")
            read(2)
            try check(measured() == 1 && steps.unmeasuredWork().fileRead == 2, "A second assertion saw other work than the first.")
            steps.beginAction(WorkCounters())
            read(4)
            try check(steps.unmeasuredWork().fileRead == 2, "The work of an action that nothing measures was judged.")
            steps.beginAction(WorkCounters())
            read(8)
            try check(measured() == 10, "The next measurement lacks the reads after the last one.")
            read(16)
            steps.measureAgain()
            try check(measured() == 26 && steps.unmeasuredWork().isZero, "Measuring again lost or repeated a read.")
            read(32)
            try check(steps.unmeasuredWork().fileRead == 32, "The end of the spec lacks the last read.")
        },
        // A job that never answers can't pass unseen, also after another action.
        Case("WorkTests.unfinishedWorkCountsAtTheEnd") {
            for later in [false, true] {
                let steps = SpecSteps("roc-spec 1")
                let work = RequestWork(total: steps.requestWork, known: steps.knownWork)
                steps.beginAction(WorkCounters())
                work.count(.fileRead)
                try check(steps.measure(WorkCounters()).fileRead == 0, "A step has a read that depends on time.")
                if later { steps.beginAction(WorkCounters()) }
                try check(steps.unmeasuredWork().fileRead == 1, "The end of the spec lacks the read of a request that never answered.")
                work.count(.mainWake)
                steps.measureAgain()
                try check(steps.measure(WorkCounters()).fileRead == 1 && steps.unmeasuredWork().isZero, "The answer's step lacks the read, or it counts twice.")
            }
        },
        Case("WorkTests.judgesEveryCounter") {
            let exempt: Set<WorkOp> = [.rocTurn, .commandBytes, .layoutPass, .textLayout, .displayForced, .analysisWake, .textDraw, .inputIgnored, .gestureOverdue,
                                       .fileOpen, .fileRead, .fileReadBytes, .updateSent, .updateGiven, .updateWait, .progressMade, .progressGiven, .mainWake, .wakeWithoutTurn, .windowClose, .queueVisit, .readersTested, .pictureDecode, .markDraw, .requestBytes, .shortcutVisit, .rowHeight,
                                       .databaseStep, .databasePrepare, .databaseRow, .tcpReceive, .tcpReceiveBytes, .tcpSend, .tcpSendBytes,
                                       .lineCopyBytes, .lineSearchBytes, .entryScan, .pasteboardRead, .printWord, .printPage]
            var seed: UInt64 = 0x51ac
            for index in 0..<2048 {
                seed = seed &* 6364136223846793005 &+ 1
                let changed = Int64((seed >> 24) % 64)
                let limit = max(256, changed * 16)
                var work = WorkCounters()
                var expected: [WorkBudget.Finding] = []
                for op in WorkOp.allCases where !WorkBudget.layout.contains(op) {
                    seed = seed &* 6364136223846793005 &+ 1
                    let allowance = op == .attrApply ? max(256, changed * 8) : limit
                    let value = allowance + Int64((seed >> 20) % 5) - 2
                    work[op] = value
                    if !exempt.contains(op) && value > allowance {
                        expected.append(.init(op: op, value: value, allowance: allowance))
                    }
                }
                let mount = index % 4 == 0
                let removed = changed / 3
                let result = WorkBudget.judge(work, changed: changed - removed, removed: removed, views: 0, mount: mount)
                try check(result == (mount ? [] : expected), "Incorrect budget findings at case \(index).")
            }
            var all = WorkCounters()
            for op in WorkOp.allCases { all[op] = Int64.max }
            try check(WorkBudget.judge(all, changed: .max, views: .max, mount: false).isEmpty, "The allowance overflowed.")
            all.viewRemove = 1000
            try check(WorkBudget.judge(all, changed: 0, views: 0, mount: false).count == 14,
                      "A relayout without changed nodes did not check every budget.")
            // Both of AppKit's counters follow the window. Only size
            // requests also follow the number of changes.
            var passes = WorkCounters()
            passes.constraintPass = 307
            passes.sizeRequest = 1801
            let found = WorkBudget.judge(passes, changed: 100, views: 50, mount: false)
            try check(found == [.init(op: .constraintPass, value: 307, allowance: 306),
                                .init(op: .sizeRequest, value: 1801, allowance: 1800)], "Incorrect layout findings: \(found).")
            // A removed node counts as a changed one.
            let removed = WorkBudget.judge(passes, changed: 60, removed: 40, views: 50, mount: false)
            try check(removed == found, "Removed nodes were not counted: \(removed).")
            // A value equal to its allowance is not over it.
            passes.constraintPass = 306
            passes.sizeRequest = 1800
            let equal = WorkBudget.judge(passes, changed: 100, views: 50, mount: false)
            try check(equal.isEmpty, "Work equal to its allowance was reported: \(equal).")
            try check(WorkBudget.judge(passes, changed: 0, views: 0, mount: true).isEmpty, "A mount was judged.")
        },
        // Counts that specs recorded, and a larger removal at the same rate.
        Case("WorkTests.judgesRecordedLayout") {
            func judge(changed: Int64, removed: Int64 = 0, views: Int64, viewsRemoved: Int64 = 0,
                       passes: Int64, sizes: Int64) -> [WorkBudget.Finding] {
                var work = WorkCounters()
                work.constraintPass = passes
                work.sizeRequest = sizes
                work.viewRemove = viewsRemoved
                return WorkBudget.judge(work, changed: changed, removed: removed, views: views, mount: false)
            }
            let sort = judge(changed: 101, views: 62, passes: 162, sizes: 864)
            try check(sort.isEmpty, "Sorting rows was reported: \(sort).")
            let screen = judge(changed: 164, views: 101, passes: 227, sizes: 673)
            try check(screen.isEmpty, "Opening a full screen was reported: \(screen).")
            let closed = judge(changed: 1, removed: 260, views: 1, viewsRemoved: 141, passes: 202, sizes: 938)
            try check(closed.isEmpty, "Closing a page was reported: \(closed).")
            let large = judge(changed: 1, removed: 460, views: 1, viewsRemoved: 250, passes: 358, sizes: 1663)
            try check(large.isEmpty, "Closing a large page was reported: \(large).")
            let wasteful = judge(changed: 1, removed: 460, views: 1, viewsRemoved: 250, passes: 2104, sizes: 14_712)
            try check(wasteful == [.init(op: .constraintPass, value: 2104, allowance: 507),
                                   .init(op: .sizeRequest, value: 14_712, allowance: 8380)], "A wasteful removal gave \(wasteful).")
            let stalled = judge(changed: 1, views: 25, passes: 2104, sizes: 14_712)
            try check(stalled == [.init(op: .constraintPass, value: 2104, allowance: 281),
                                  .init(op: .sizeRequest, value: 14_712, allowance: 356)], "A stalled update gave \(stalled).")
        },
        // Checksum's list drew twelve rows in one update. The larger count is
        // from a host that set every attribute of a built row three times.
        Case("WorkTests.repeatedAttributesOfBuiltRows") {
            func judge(_ writes: Int64) -> [WorkBudget.Finding] {
                var work = WorkCounters()
                work.attrApply = writes
                return WorkBudget.judge(work, changed: 187, removed: 4, views: 170, mount: false)
            }
            try check(judge(623).isEmpty, "Building twelve rows was reported: \(judge(623)).")
            let repeated = judge(1847)
            try check(repeated == [.init(op: .attrApply, value: 1847, allowance: 1528)],
                      "Setting each attribute three times gave \(repeated).")
        },
        // Every judged counter, at three sizes: work in proportion to the
        // nodes that an update adds or removes passes, and work that grows
        // with their square does not. A mount is never judged.
        Case("WorkTests.largeUpdatesKeepEveryRule") {
            for op in WorkBudget.judged + WorkBudget.layout {
                for size in [300, 3_000, 30_000] as [Int64] {
                    for removes in [false, true] {
                        func judge(_ value: Int64, mount: Bool = false) -> [WorkBudget.Finding] {
                            var work = WorkCounters()
                            if removes { work.viewRemove = size }
                            work[op] = value
                            return WorkBudget.judge(work, changed: removes ? 1 : size, removed: removes ? size : 0,
                                                    views: removes ? 1 : size, mount: mount)
                        }
                        let label = "\(op.name) for \(size) nodes \(removes ? "removed" : "added")"
                        // The host gives the views of a page no constraints.
                        let usual = op == .constraintPass ? size : 2 * size
                        try check(judge(usual).isEmpty, "A healthy update was reported: \(label).")
                        try check(judge(size * size).contains { $0.op == op }, "A quadratic update was not reported: \(label).")
                        try check(judge(size * size, mount: true).isEmpty, "A mount was reported: \(label).")
                    }
                }
            }
        },
        Case("WorkTests.heldAfterOneLine") {
            var limiter = WorkBudget.Limiter()
            try check(limiter.report(at: 0, count: 2) == 0, "Lost the first budget line.")
            try check(limiter.report(at: 1_000_000_000, count: 3) == 1, "Lost the finding that the first line left out.")
            try check(limiter.report(at: 1_000_000_001, count: 2) == nil, "Printed two lines.")
            try check(limiter.report(at: 2_000_000_000, count: 1) == 4, "Lost held findings.")
        },
        Case("WorkTests.heldFindings") {
            var limiter = WorkBudget.Limiter()
            var last: UInt64?
            var time: UInt64 = 0
            var held = 0
            for index in 0..<2048 {
                time += UInt64(index % 9) * 50_000_000
                let count = index % 12
                let line = limiter.report(at: time, count: count)
                let due = last.map { time >= $0 + 1_000_000_000 } ?? true
                if count > 0 && due {
                    try check(line == held, "The next budget line lost findings at \(index).")
                    last = time
                    held = count - 1
                } else {
                    try check(line == nil, "Budget lines were closer than one second at \(index).")
                    held += count
                }
            }
        },
        Case("WorkTests.removedNodesCountOnceTheirPassEnds") {
            var tally = RemovedNodes.Tally()
            let first = tally.remove(), second = tally.remove()
            tally.free(first)
            try check(tally.count == .init(), "A node counted in the pass that removed it.")
            tally.settle()
            try check(tally.count == .init(removed: 2, kept: 1), "The node still in memory was not counted.")
            let third = tally.remove()
            try check(third != second && first != 0, "Nodes of two passes have one mark.")
            tally.free(third)
            try check(tally.count.kept == 1, "A node of the running pass took one off the earlier ones.")
            tally.free(second)
            tally.settle()
            tally.settle()
            try check(tally.count == .init(removed: 3, kept: 0), "A freed node still counts as kept.")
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
