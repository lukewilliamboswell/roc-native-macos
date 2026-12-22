import Foundation
@testable import HostCore
@testable import HostTestSupport

/// The pool's schedule against models/worker_pool.qnt, against a schedule
/// that looks through everything, and at two sizes.
@MainActor
enum WorkerPoolModelTests {
    static let model = "worker_pool"
    typealias Command = WorkerSchedule.Command

    nonisolated private static func key(_ n: Int) -> PrepKey? {
        n == 0 ? nil : PrepKey(name: "\(n)", initBytes: [], ranges: [UInt64(n), 0, 0])
    }

    /// A schedule and the commands of its last step, as the model names them.
    private struct Run {
        var schedule = WorkerSchedule(limit: 2)
        var out: [Command] = []

        mutating func submit(_ id: UInt64, _ key: Int = 0, finish: Bool = false) {
            schedule.submit(id, key: WorkerPoolModelTests.key(key), finish: finish)
            out = []
        }
        mutating func pump() { out = schedule.pump() }
        mutating func answer(_ id: UInt64, by worker: Int, held: Bool = false, lost: Bool = false) -> WorkerSchedule.Verdict {
            let (verdict, commands) = schedule.answered(id, by: worker, held: held, lost: lost)
            out = commands
            return verdict
        }
        mutating func end(_ end: (inout WorkerSchedule) -> (WorkerSchedule.Departure, [Command])?) throws -> WorkerSchedule.Departure {
            let (from, commands) = try require(end(&schedule), "The job could not end.")
            out = commands
            return from
        }

        mutating func perform(_ step: ItfTrace.State, threads: ItfValue?) throws {
            func number(_ name: String) throws -> Int { try require(step.picks[name]?.int, "Missing \(name).") }
            func job() throws -> UInt64 { UInt64(try number("j")) }
            switch step.action {
            case "init": break
            // The model numbers its jobs from 1, and does not pick the number.
            case "submit":
                guard case .bool(let finish)? = step.picks["finish"],
                      case .record(let values) = step.values, case .map(let answers)? = values["answers"] else {
                    throw ItfProblem("Invalid submission")
                }
                submit(UInt64(answers.count), try number("key"), finish: finish)
            case "pump": pump()
            case "cancel": let id = try job(); _ = try end { $0.cancel(id) }
            case "timedOut": let id = try job(); _ = try end { $0.timedOut(id) }
            case "overran": let id = try job(); _ = try end { $0.overran(id) }
            case "release": out = schedule.release([UInt64(try number("key"))])
            case "teardown": out = schedule.teardown()
            case "deliver":
                let id = try number("w")
                guard case .map(let all)? = threads, case .record(let thread)? = all[.int(id)],
                      let job = thread["job"]?.int, let holds = thread["holds"]?.int else {
                    throw ItfProblem("Invalid worker \(id)")
                }
                let live = schedule.view.workers.contains { $0.id == id }
                out = []
                if thread["mode"] == .text("forget") {
                    schedule.forgot(id)
                } else {
                    let verdict = answer(UInt64(job), by: id, held: holds != 0, lost: thread["lost"] == .bool(true))
                    try check((verdict == .stale) == !live, "A stopped worker's answer was not stale.")
                }
            case "admit", "finished", "faulted", "postAnswer", "retired": break
            default: throw ItfProblem("Unknown worker-pool action \(step.action)")
            }
        }

        var state: ItfValue {
            let view = schedule.view, counts = schedule.counts
            func key(_ group: WorkerSchedule.GroupID) -> ItfValue { .int(schedule.key(of: group).flatMap { Int($0.name) } ?? 0) }
            func command(_ mode: String, _ worker: Int, _ job: UInt64?) -> ItfValue {
                .record(["mode": .text(mode), "worker": .int(worker), "job": .int(Int(job ?? 0))])
            }
            return .record([
                "limit": .int(schedule.limit),
                "jobs": .map(Dictionary(uniqueKeysWithValues: view.jobs.map { job in
                    (.int(Int(job.id)), .record(["key": key(job.group), "finish": .bool(job.finish),
                                                 "finishing": .bool(job.finishing), "worker": .int(job.worker ?? 0)]))
                })),
                "queue": .list(view.jobs.filter { $0.worker == nil }.map { .int(Int($0.id)) }),
                "workers": .map(Dictionary(uniqueKeysWithValues: view.workers.map { worker in
                    (.int(worker.id), .record(["job": .int(Int(worker.job ?? 0)), "key": key(worker.group),
                                               "forgetting": .bool(worker.forgetting)]))
                })),
                "idle": .list(view.idle.map(ItfValue.int)), "holders": .list(view.holders.map(ItfValue.int)),
                "revoked": .set(Set(view.revoked.map(key))), "closed": .bool(schedule.closed),
                "counts": .record([
                    "started": .int(counts.started), "answered": .int(counts.answered), "lost": .int(counts.lost),
                    "stopped": .int(counts.stopped), "timedOut": .int(counts.timedOut), "dropped": .int(counts.dropped),
                ]),
                "out": .set(Set(out.map {
                    switch $0 {
                    case .start(let worker): command("start", worker, nil)
                    case .run(let job, let worker, let mode): command(mode.name, worker, job)
                    case .forget(let worker): command("forget", worker, nil)
                    case .stop(let worker, let job): command("stop", worker, job)
                    }
                })),
            ])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Run()
        var threads: ItfValue?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard (step.action == "init") == (index == 0) else { throw ItfProblem("Expected init only at step 0") }
                guard case .record(let values) = step.values, let pool = values["pool"] else { throw ItfProblem("Missing pool") }
                expected = pool.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state, stopped: true).description))
                try run.perform(step, threads: threads)
                threads = values["threads"]
                // A worker's own step leaves the pool, and its last commands, alone.
                guard run.state == pool else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.state)
            }
        }
        return trace.states.count - 1
    }

    /// The same rules without an index: each step looks through every job and
    /// worker.
    private struct Scan {
        struct Job { let id: UInt64, key: Int, finish: Bool; var finishing = false, worker: Int? }
        struct Worker { let id: Int; var job: UInt64?, key = 0, forgetting = false, idleSince = 0 }
        let limit: Int
        var jobs: [Job] = [], workers: [Worker] = [], revoked: Set<Int> = []
        var started = 0, clock = 0

        func holder(_ key: Int) -> Int? { key == 0 ? nil : workers.firstIndex { $0.key == key } }

        mutating func run(_ job: Int, _ worker: Int, _ mode: WorkerSchedule.Mode) -> Command {
            jobs[job].worker = workers[worker].id
            workers[worker].job = jobs[job].id
            if mode == .prepare { workers[worker].key = jobs[job].key }
            return .run(jobs[job].id, on: workers[worker].id, mode)
        }

        mutating func pump() -> [Command] {
            var out: [Command] = []
            for job in jobs.indices where jobs[job].worker == nil {
                if let worker = holder(jobs[job].key), workers[worker].job == nil { out.append(run(job, worker, .ask)) }
            }
            for job in jobs.indices where jobs[job].worker == nil && holder(jobs[job].key) == nil {
                let free = workers.indices.filter { workers[$0].job == nil && !workers[$0].forgetting }
                let mode: WorkerSchedule.Mode = jobs[job].key == 0 ? .work : .prepare
                if let worker = free.filter({ workers[$0].key == 0 }).max(by: { workers[$0].idleSince < workers[$1].idleSince }) {
                    out.append(run(job, worker, mode))
                } else if workers.count < limit {
                    started += 1
                    workers.append(Worker(id: started))
                    out.append(.start(started))
                    out.append(run(job, workers.count - 1, mode))
                } else if workers.contains(where: \.forgetting) {
                    break
                } else if let worker = free.min(by: { workers[$0].idleSince < workers[$1].idleSince }) {
                    out.append(run(job, worker, mode))
                }
            }
            tidy()
            return out
        }

        mutating func tidy() {
            revoked = revoked.filter { key in jobs.contains { $0.worker == nil && $0.key == key } || holder(key) != nil }
        }

        mutating func letGo() -> [Command] {
            var out: [Command] = []
            for at in workers.indices where workers[at].job == nil && revoked.contains(workers[at].key) {
                let key = workers[at].key
                if jobs.contains(where: { $0.worker == nil && $0.key == key }) { continue }
                workers[at].key = 0
                workers[at].forgetting = true
                out.append(.forget(workers[at].id))
            }
            tidy()
            return out
        }

        mutating func answered(_ worker: Int, held: Bool) -> [Command] {
            let at = workers.firstIndex { $0.id == worker }!
            let job = workers[at].job
            jobs.removeAll { $0.id == job }
            clock += 1
            workers[at].job = nil
            workers[at].idleSince = clock
            if !held { workers[at].key = 0 }
            return letGo()
        }

        mutating func forgot(_ worker: Int) {
            let at = workers.firstIndex { $0.id == worker }!
            clock += 1
            workers[at].forgetting = false
            workers[at].idleSince = clock
        }

        mutating func end(_ id: UInt64) -> [Command] {
            let job = jobs.remove(at: jobs.firstIndex { $0.id == id }!)
            guard let worker = job.worker else { return letGo() }
            workers.removeAll { $0.id == worker }
            tidy()
            return [.stop(worker, job: id)]
        }

        func matches(_ schedule: WorkerSchedule) -> Bool {
            let view = schedule.view
            func key(_ group: WorkerSchedule.GroupID) -> Int { schedule.key(of: group).flatMap { Int($0.name) } ?? 0 }
            func order(_ holds: Bool) -> [Int] {
                workers.filter { $0.job == nil && !$0.forgetting && ($0.key != 0) == holds }
                    .sorted { $0.idleSince < $1.idleSince }.map(\.id)
            }
            let sameJobs = view.jobs.elementsEqual(jobs) {
                $0.id == $1.id && key($0.group) == $1.key && $0.finishing == $1.finishing && $0.worker == $1.worker
            }
            let sameWorkers = view.workers.elementsEqual(workers) {
                $0.id == $1.id && $0.job == $1.job && key($0.group) == $1.key && $0.forgetting == $1.forgetting
            }
            return sameJobs && sameWorkers && view.idle == order(false) && view.holders == order(true)
                && Set(view.revoked.map(key)) == revoked && schedule.live == workers.count
                && schedule.waiting == jobs.filter { $0.worker == nil }.count
        }
    }

    private static func walk(seed: UInt64, limit: Int, keys: Int, crowd: Int) throws {
        var state = seed
        func draw(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int(state >> 33) % bound
        }
        var schedule = WorkerSchedule(limit: limit), scan = Scan(limit: limit), ends: [UInt64: UInt64] = [:]
        var next: UInt64 = 1, now: UInt64 = 0
        for step in 0..<2_500 {
            var got: [Command] = [], want: [Command] = [], action = "pump"
            let busy = scan.workers.filter { $0.job != nil }, live = scan.jobs.filter { !$0.finishing }
            switch draw(12) {
            case 0...3 where scan.jobs.count < crowd:
                action = "submit"
                let key = draw(keys + 1), finish = draw(2) == 0
                let deadline = draw(3) == 0 ? now + UInt64(1 + draw(60)) : nil
                schedule.submit(next, key: Self.key(key), finish: finish, deadline: deadline, lastEnd: now + 80)
                scan.jobs.append(.init(id: next, key: key, finish: finish))
                ends[next] = deadline
                next += 1
            case 4, 5:
                guard !busy.isEmpty else { continue }
                action = "answered"
                let worker = busy[draw(busy.count)], held = worker.key != 0 && draw(4) > 0
                let job = scan.jobs.first { $0.id == worker.job }!
                let (verdict, commands) = schedule.answered(job.id, by: worker.id, held: held, lost: !held && draw(5) == 0)
                try check(verdict == (job.finishing ? .drop : .deliver), "Wrong verdict at step \(step).")
                (got, want) = (commands, scan.answered(worker.id, held: held))
            case 6:
                guard let worker = scan.workers.first(where: \.forgetting) else { continue }
                action = "forgot"
                schedule.forgot(worker.id)
                scan.forgot(worker.id)
            case 7, 8:
                guard !live.isEmpty else { continue }
                action = "cancel"
                let job = live[draw(live.count)]
                got = try require(schedule.cancel(job.id), "Cancel failed at step \(step).").1
                if job.worker != nil, job.finish {
                    scan.jobs[scan.jobs.firstIndex { $0.id == job.id }!].finishing = true
                } else {
                    want = scan.end(job.id)
                }
            case 9:
                action = "release"
                let key = 1 + draw(keys)
                got = schedule.release([UInt64(key)])
                scan.revoked.insert(key)
                want = scan.letGo()
            case 10:
                action = "time"
                now += UInt64(draw(8))
                while let id = schedule.due(at: now) {
                    let commands = try require(schedule.timedOut(id) ?? schedule.overran(id), "A job outlived its deadline.").1
                    try check(commands == scan.end(id), "A job left the wrong worker at step \(step).")
                }
                try check(scan.jobs.allSatisfy { ends[$0.id].map { $0 > now } ?? true },
                          "A deadline passed unnoticed at step \(step).")
            default:
                (got, want) = (schedule.pump(), scan.pump())
            }
            try check(Set(got) == Set(want) && got.count == want.count, "Seed \(seed), step \(step): \(action) gave \(got), not \(want).")
            try check(scan.matches(schedule), "Seed \(seed), step \(step): the schedule differs after \(action).")
        }
        try check(schedule.teardown().count == scan.workers.count && schedule.live == 0 && schedule.waiting == 0 && schedule.nextDeadline == nil,
                  "Teardown left work behind.")
    }

    /// The entries that one transition of each kind reads, on average, with
    /// at least half of `n` jobs waiting.
    private static func reads(waiting n: Int, key: (Int) -> PrepKey?) throws -> [String: Double] {
        var schedule = WorkerSchedule(limit: 8), result: [String: Double] = [:]
        var before = 0
        func record(_ name: String, _ count: Int) {
            result[name] = Double(schedule.reads - before) / Double(count)
            before = schedule.reads
        }
        var running: [(job: UInt64, worker: Int, held: Bool)] = []
        func pump() {
            for case .run(let job, let worker, let mode) in schedule.pump() { running.append((job, worker, mode != .work)) }
        }
        for id in 1...n { schedule.submit(UInt64(id), key: key(id), finish: false, deadline: UInt64(4 * n - id)) }
        record("submit", n)
        pump()
        before = schedule.reads
        for _ in 0..<(n / 8) {
            let (job, worker, held) = running.removeFirst()
            try check(schedule.answered(job, by: worker, held: held, lost: false).0 == .deliver, "An answer was lost.")
            pump()
        }
        record("answer and pump", n / 8)
        let placed = Set(running.map(\.job))
        for id in (n / 2)..<(n / 2 + n / 8) where !placed.contains(UInt64(id)) {
            _ = try require(schedule.cancel(UInt64(id)), "A waiting job was lost.")
        }
        record("cancel", n / 8)
        for _ in 0..<(n / 8) {
            let end = try require(schedule.nextDeadline, "No deadline is left.")
            let id = try require(schedule.due(at: end), "No job is due.")
            _ = try require(schedule.timedOut(id), "A due job was lost.")
        }
        record("timeout", n / 8)
        for _ in 0..<100 { pump() }
        record("pump", 100)
        return result
    }

    static let cases: [Case] = [
        Case("WorkerPoolModelTests.replyRacesCancelTest") {
            var run = Run()
            run.submit(1)
            run.pump()
            try check(try run.end { $0.cancel(1) } == .running(1) && run.out == [.stop(1, job: 1)], "Cancel kept its worker.")
            try check(run.answer(1, by: 1) == .stale && run.schedule.counts.answered == 0, "A cancelled job was answered.")
        },
        Case("WorkerPoolModelTests.replyRacesTimeoutTest") {
            var run = Run()
            run.submit(1)
            run.pump()
            _ = try run.end { $0.timedOut(1) }
            try check(run.answer(1, by: 1) == .stale && run.schedule.counts.timedOut == 1, "A timed-out job was answered twice.")
        },
        Case("WorkerPoolModelTests.cancelQueuedNeverStartsTest") {
            var run = Run()
            run.submit(1)
            try check(try run.end { $0.cancel(1) } == .waiting, "The job had a worker before a pump.")
            run.pump()
            try check(run.out.isEmpty && run.schedule.counts.started == 0, "A cancelled job started a worker.")
        },
        Case("WorkerPoolModelTests.finishJobCancelledThenOverrunsTest") {
            var schedule = WorkerSchedule(limit: 2)
            schedule.submit(1, key: nil, finish: true, deadline: nil, lastEnd: 600)
            _ = schedule.pump()
            try check(schedule.nextDeadline == nil, "A job without a timeout had a deadline.")
            _ = schedule.cancel(1)
            try check(schedule.isFinishing(1) && schedule.live == 1 && schedule.due(at: 599) == nil && schedule.due(at: 600) == 1,
                      "A finishing job had no end.")
            try check(schedule.timedOut(1) == nil && schedule.overran(1)?.1 == [.stop(1, job: 1)] && schedule.nextDeadline == nil,
                      "An overrun did not stop its worker.")
        },
        Case("WorkerPoolModelTests.preparedJobWaitsForBusyHolderTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 1)
            run.submit(3)
            run.pump()
            try check(run.out == [.start(1), .run(1, on: 1, .prepare), .start(2), .run(3, on: 2, .work)] && run.schedule.hasWaited(2),
                      "A second worker prepared a state that one held.")
            _ = run.answer(1, by: 1, held: true)
            run.pump()
            try check(run.out == [.run(2, on: 1, .ask)] && run.schedule.hasWaited(2), "The holder did not take the job.")
        },
        Case("WorkerPoolModelTests.longestIdleHolderIsReplacedTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 2)
            run.pump()
            _ = run.answer(2, by: 2, held: true)
            _ = run.answer(1, by: 1, held: true)
            run.submit(3, 3)
            run.pump()
            try check(run.out == [.run(3, on: 2, .prepare)], "The wrong state was replaced.")
        },
        Case("WorkerPoolModelTests.lostWorkerIsReplacedTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 1)
            run.pump()
            try check(run.answer(1, by: 1, lost: true) == .deliver, "A fault was not delivered.")
            run.pump()
            try check(run.out == [.run(2, on: 1, .prepare)] && run.schedule.counts.lost == 1, "The lost state was asked.")
        },
        Case("WorkerPoolModelTests.stopBeforeStartThenReuseTest") {
            var run = Run()
            for id in 1...3 { run.submit(UInt64(id)) }
            run.pump()
            _ = try run.end { $0.cancel(1) }
            run.pump()
            try check(run.out == [.start(3), .run(3, on: 3, .work)], "A stopped worker's place was not reused.")
        },
        Case("WorkerPoolModelTests.releasedFileLetsStateGoTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 1)
            run.pump()
            try check(run.schedule.release([1]).isEmpty, "A busy worker was asked to let go.")
            _ = run.answer(1, by: 1, held: true)
            run.pump()
            try check(run.out == [.run(2, on: 1, .ask)], "A waiting job lost its state.")
            _ = run.answer(2, by: 1, held: true)
            try check(run.out == [.forget(1)], "The state outlived its file.")
            run.submit(3)
            run.submit(4)
            run.pump()
            try check(run.out == [.start(2), .run(3, on: 2, .work)],
                      "A job waited for a worker that was letting go while there was room for another.")
            run.schedule.forgot(1)
            run.pump()
            try check(run.out == [.run(4, on: 1, .work)], "The worker did not come back.")
        },
        Case("WorkerPoolModelTests.releasedStateGoesWithItsLastJobTest") {
            var run = Run()
            run.submit(1, 1)
            run.pump()
            _ = run.answer(1, by: 1, held: true)
            run.submit(2, 1)
            try check(run.schedule.release([1]).isEmpty, "A state went while a job waited for it.")
            try check(try run.end { $0.cancel(2) } == .waiting && run.out == [.forget(1)], "Nothing let the released state go.")
        },
        Case("WorkerPoolModelTests.seededWalk") {
            for (seed, limit, keys, crowd) in [(1, 1, 1, 6), (2, 2, 2, 12), (3, 3, 5, 40), (4, 8, 12, 200)] as [(UInt64, Int, Int, Int)] {
                try walk(seed: seed, limit: limit, keys: keys, crowd: crowd)
            }
        },
        // The canary: with eight times the jobs waiting, a transition may read
        // a few more entries, as a heap grows, and never eight times as many.
        // No spec can hold this many: an app's `max_inflight` bounds them, by
        // default 32.
        Case("WorkerPoolModelTests.waitingJobsCostNothing") {
            let kinds: [(String, (Int) -> PrepKey?)] = [
                ("plain", { _ in nil }), ("one preparation", { _ in key(1) }), ("many preparations", { key(1 + $0) }),
            ]
            for (name, key) in kinds {
                let few = try reads(waiting: 1_000, key: key), many = try reads(waiting: 8_000, key: key)
                for (step, count) in many.sorted(by: { $0.key < $1.key }) {
                    let base = few[step]!
                    print("worker schedule, \(name), \(step): \(base) entries with 1000 waiting, \(count) with 8000")
                    try check(count <= base * 1.5 + 4, "One \(step) (\(name)) reads \(base) entries with 1000 jobs waiting, and \(count) with 8000.")
                }
            }
        },
    ]
}
