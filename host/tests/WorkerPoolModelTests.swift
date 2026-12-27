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
        n == 0 ? nil : PrepKey(name: "\(n)", input: .value([], ranges: [UInt64(n), 0, 0]))
    }

    /// Its number in the model, where a state of its own has the key's and 100 more.
    private nonisolated static func number(of group: WorkerSchedule.GroupID, in schedule: WorkerSchedule) -> Int {
        guard let key = schedule.key(of: group).flatMap({ Int($0.name) }) else { return 0 }
        return schedule.isOwn(group) ? key + 100 : key
    }

    /// A schedule and the commands of its last step, as the model names them.
    private struct Run {
        var schedule: WorkerSchedule
        var out: [Command] = []
        /// The model's stop at a teardown has the number of the worker's run.
        private var ended: [Int: UInt64] = [:]

        init(limit: Int = 2, slices: Bool = true, waitingCap: Int = 1) {
            schedule = WorkerSchedule(limit: limit, slices: slices, waitingCap: waitingCap)
        }

        func turn(of worker: Int) -> UInt64 { schedule.view.workers.first { $0.id == worker }?.turn ?? 0 }
        mutating func hear(_ at: WorkerSchedule.Note.Place, turn: UInt64, from worker: Int) {
            out = schedule.heard(.init(at, turn: turn), from: worker)
        }
        mutating func park(_ worker: Int) { hear(.parked, turn: turn(of: worker), from: worker) }
        mutating func resume(_ worker: Int) { hear(.resumed, turn: turn(of: worker) + 1, from: worker) }
        /// Its slice is over.
        mutating func pass(_ worker: Int) { hear(.past, turn: turn(of: worker), from: worker) }
        /// A job of a task that has no other, unless `task` is one.
        mutating func submit(_ id: UInt64, _ key: Int = 0, task: Int? = nil, finish: Bool = false) {
            schedule.submit(id, task: "\(task ?? Int(id))", key: WorkerPoolModelTests.key(key), finish: finish)
            out = []
        }
        mutating func pump() { out = schedule.pump() }
        mutating func answer(_ id: UInt64, by worker: Int, held: Bool = false, lost: Bool = false, failed: Bool = false) -> WorkerSchedule.Verdict {
            let (verdict, commands) = schedule.answered(id, by: worker, held: held, lost: lost, failed: failed)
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
                submit(UInt64(answers.count), try number("key"), task: try number("task"), finish: finish)
            case "pump": pump()
            case "cancel": let id = try job(); _ = try end { $0.cancel(id) }
            case "timedOut": let id = try job(); _ = try end { $0.timedOut(id) }
            case "goesFirst": out = schedule.goFirst(try job())
            case "quits": let id = try job(); _ = try end { $0.quit(id).map { (.running($0.0), $0.1) } }
            case "overran": let id = try job(); _ = try end { $0.overran(id) }
            case "release": out = schedule.release([UInt64(try number("key"))])
            case "teardown":
                ended = Dictionary(uniqueKeysWithValues: schedule.view.workers.map { ($0.id, $0.turn) })
                out = schedule.teardown()
            case "deliver":
                let id = try number("w")
                guard case .map(let all)? = threads, case .record(let thread)? = all[.int(id)],
                      let job = thread["job"]?.int, let holds = thread["holds"]?.int else {
                    throw ItfProblem("Invalid worker \(id)")
                }
                let live = schedule.view.workers.contains { $0.id == id }
                out = []
                if thread["mode"] == .text("forget") {
                    out = schedule.forgot(id)
                } else {
                    let verdict = answer(UInt64(job), by: id, held: holds != 0, lost: thread["lost"] == .bool(true))
                    try check((verdict == .stale) == !live, "A stopped worker's answer was not stale.")
                }
            case "deliverWait":
                let id = try number("w")
                guard case .map(let all)? = threads, case .record(let thread)? = all[.int(id)],
                      case .list(let mail)? = thread["mail"], case .record(let note)? = mail.first,
                      let turn = note["turn"]?.int else {
                    throw ItfProblem("Invalid worker \(id)")
                }
                let at: WorkerSchedule.Note.Place = switch note["at"] {
                case .text("parked"): .parked
                case .text("past"): .past
                case .text("resumed"): .resumed
                default: throw ItfProblem("Unknown note of worker \(id)")
                }
                hear(at, turn: UInt64(turn), from: id)
            case "left":
                schedule.left()
                out = []
            case "admit", "finished", "faulted", "refused", "postAnswer", "retired", "park", "yields", "wake", "pass", "say": break
            default: throw ItfProblem("Unknown worker-pool action \(step.action)")
            }
        }

        /// Whether each job that has begun and is not parked counts once for its task.
        var countsAgree: Bool {
            var found: [String: [Int]] = [:]
            for worker in schedule.view.workers where worker.wait != .parked {
                guard let job = schedule.view.jobs.first(where: { $0.id == worker.job }) else { continue }
                let was = found[schedule.name(of: job.task)] ?? [0, 0]
                found[schedule.name(of: job.task)] = [was[0] + 1, was[1] + (job.isFirst ? 1 : 0)]
            }
            return schedule.begun == found
        }

        var state: ItfValue {
            let view = schedule.view, counts = schedule.counts
            func key(_ group: WorkerSchedule.GroupID) -> ItfValue { .int(WorkerPoolModelTests.number(of: group, in: schedule)) }
            func command(_ mode: String, _ worker: Int, _ job: UInt64?, _ turn: UInt64 = 0) -> ItfValue {
                .record(["mode": .text(mode), "worker": .int(worker), "job": .int(Int(job ?? 0)), "turn": .int(Int(turn))])
            }
            return .record([
                "limit": .int(schedule.limit), "cap": .int(schedule.waitingCap),
                "slices": .bool(schedule.slices), "leaving": .int(schedule.leaving),
                "jobs": .map(Dictionary(uniqueKeysWithValues: view.jobs.map { job in
                    (.int(Int(job.id)), .record(["task": .int(Int(schedule.name(of: job.task))!), "key": key(job.group), "first": .bool(job.isFirst), "finish": .bool(job.finish),
                                                 "finishing": .bool(job.finishing), "worker": .int(job.worker ?? 0)]))
                })),
                "queue": .list(view.jobs.filter { $0.worker == nil }.map { .int(Int($0.id)) }),
                "workers": .map(Dictionary(uniqueKeysWithValues: view.workers.map { worker in
                    (.int(worker.id), .record(["job": .int(Int(worker.job ?? 0)), "key": key(worker.group),
                                               "forgetting": .bool(worker.forgetting),
                                               "wait": .int(Int(worker.wait.rawValue)), "turn": .int(Int(worker.turn))]))
                })),
                "idle": .list(view.idle.map(ItfValue.int)), "holders": .list(view.holders.map(ItfValue.int)),
                "revoked": .set(Set(view.revoked.map(key))), "closed": .bool(schedule.closed),
                "counts": .record([
                    "started": .int(counts.started), "answered": .int(counts.answered), "lost": .int(counts.lost),
                    "stopped": .int(counts.stopped), "timedOut": .int(counts.timedOut), "dropped": .int(counts.dropped),
                    "retired": .int(counts.retired),
                ]),
                "out": .set(Set(out.map {
                    switch $0 {
                    case .start(let worker): command("start", worker, nil)
                    case .run(let job, let worker, let mode, let turn): command(mode.name, worker, job, turn)
                    case .forget(let worker, let turn): command("forget", worker, nil, turn)
                    case .stop(let worker, let job): command("stop", worker, job, ended[worker] ?? 0)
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
                if index == 0 {
                    guard case .record(let fields) = pool, let limit = fields["limit"]?.int, let cap = fields["cap"]?.int,
                          case .bool(let slices)? = fields["slices"] else {
                        throw ItfProblem("Missing limit")
                    }
                    run = Run(limit: limit, slices: slices, waitingCap: cap)
                }
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state, stopped: true).description))
                try run.perform(step, threads: threads)
                threads = values["threads"]
                // A worker's own step leaves the pool, and its last commands, alone.
                guard run.state == pool else { throw ItfProblem("State differs after \(step.action)") }
                guard run.countsAgree else { throw ItfProblem("The jobs of a task are counted wrong after \(step.action): \(run.schedule.begun)") }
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
        struct Job { let id: UInt64, task: Int; var key: Int; let finish: Bool; var isFirst = false, finishing = false, worker: Int? }
        struct Worker {
            let id: Int
            var job: UInt64?, key = 0, forgetting = false, idleSince = 0, wait = WorkerSchedule.Wait.never, turn: UInt64 = 0
            var isAsleep: Bool { wait == .parked || wait == .crowded }
        }
        let limit: Int, cap: Int, slices: Bool
        var leaving = 0
        var jobs: [Job] = [], workers: [Worker] = [], revoked: Set<Int> = []
        var started = 0, clock = 0

        func holder(_ key: Int) -> Int? { key == 0 ? nil : workers.firstIndex { $0.key == key } }

        func busy(_ waits: WorkerSchedule.Wait...) -> Int { workers.filter { $0.job != nil && waits.contains($0.wait) }.count }
        var parked: Int { busy(.parked) }
        /// The workers that count towards the limit.
        var active: Int { workers.filter { $0.wait != .parked && $0.wait != .past }.count }
        var mayStart: Bool {
            let lettingGo = workers.filter { $0.forgetting && $0.wait != .past }.count
            let computing = slices ? busy(.never) : busy(.never, .woken) + lettingGo
            let runnable = busy(.never, .crowded, .woken, .past)
            return computing + leaving < 2 * limit + 1
                && (runnable < limit || busy(.never) == 0 && (slices || runnable < limit + 1))
        }
        /// The jobs of each task that have begun and are not parked, and those of them that go first.
        struct Begun: Equatable {
            var all = 0, first = 0
            mutating func count(_ job: Job) {
                all += 1
                if job.isFirst { first += 1 }
            }
        }
        var begun: [Int: Begun] {
            let running = Set(workers.filter { $0.wait != .parked }.map(\.id))
            var found: [Int: Begun] = [:]
            for job in jobs {
                if let worker = job.worker, running.contains(worker) { found[job.task, default: Begun()].count(job) }
            }
            return found
        }
        func wanted(_ key: Int) -> Bool { jobs.contains { $0.worker == nil && $0.key == key } }
        /// The holder that rests longest with a state that no job waits for.
        var unwanted: Int? {
            workers.indices.filter { workers[$0].job == nil && workers[$0].key != 0 && !wanted(workers[$0].key) }
                .min { workers[$0].idleSince < workers[$1].idleSince }
        }
        var idle: Int? {
            workers.indices.filter { workers[$0].job == nil && workers[$0].key == 0 && !workers[$0].forgetting }
                .max { workers[$0].idleSince < workers[$1].idleSince }
        }

        mutating func run(_ job: Int, _ worker: Int, _ mode: WorkerSchedule.Mode) -> Command {
            jobs[job].worker = workers[worker].id
            workers[worker].job = jobs[job].id
            workers[worker].wait = .never
            workers[worker].turn += 1
            if mode == .prepare { workers[worker].key = jobs[job].key }
            return .run(jobs[job].id, on: workers[worker].id, mode, turn: workers[worker].turn)
        }

        mutating func pump() -> [Command] {
            var out: [Command] = [], begun = begun
            func isFull(_ job: Job) -> Bool {
                let of = begun[job.task] ?? Begun()
                return (job.isFirst ? of.first : of.all) >= limit
            }
            // Whether one may start changes only when one does.
            var mayStart = mayStart
            for job in jobs.indices where jobs[job].worker == nil && !isFull(jobs[job]) {
                guard mayStart else { break }
                defer {
                    if jobs[job].worker != nil {
                        begun[jobs[job].task, default: Begun()].count(jobs[job])
                        mayStart = self.mayStart
                    }
                }
                let mode: WorkerSchedule.Mode = jobs[job].key == 0 ? .work : .prepare
                if let worker = holder(jobs[job].key) {
                    if workers[worker].job == nil { out.append(run(job, worker, .ask)) }
                } else if let worker = idle ?? (active >= limit ? unwanted : nil) {
                    out.append(run(job, worker, mode))
                } else {
                    started += 1
                    workers.append(Worker(id: started))
                    out.append(.start(started))
                    out.append(run(job, workers.count - 1, mode))
                }
            }
            return out + trim()
        }

        mutating func trim() -> [Command] {
            var out: [Command] = []
            while active > limit, let worker = idle ?? unwanted {
                leaving += 1
                out.append(.stop(workers.remove(at: worker).id, job: nil))
            }
            tidy()
            return out
        }

        mutating func heard(_ note: WorkerSchedule.Note, _ worker: Int) -> [Command] {
            guard let at = workers.firstIndex(where: { $0.id == worker }), note.turn >= workers[at].turn else { return [] }
            var out: [Command] = []
            if note.turn > workers[at].turn {
                (workers[at].wait, workers[at].turn) = (.woken, note.turn)
                out = trim()
            }
            // A worker with something to do is never let go, but others before it are.
            let now = workers.firstIndex { $0.id == worker }!
            switch note.at {
            case .resumed: break
            case .past: if !workers[now].isAsleep { workers[now].wait = .past }
            case .parked:
                workers[now].wait = parked < cap ? .parked : .crowded
                out += trim()
            }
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
                workers[at].wait = .never
                workers[at].turn += 1
                out.append(.forget(workers[at].id, turn: workers[at].turn))
            }
            return out + trim()
        }

        mutating func answered(_ worker: Int, held: Bool) -> [Command] {
            let at = workers.firstIndex { $0.id == worker }!
            let job = workers[at].job
            jobs.removeAll { $0.id == job }
            clock += 1
            workers[at].job = nil
            workers[at].wait = .never
            workers[at].idleSince = clock
            if !held { workers[at].key = 0 }
            return letGo()
        }

        mutating func forgot(_ worker: Int) -> [Command] {
            let at = workers.firstIndex { $0.id == worker }!
            clock += 1
            workers[at].forgetting = false
            workers[at].wait = .never
            workers[at].idleSince = clock
            return trim()
        }

        mutating func goFirst(_ id: UInt64) -> [Command] {
            var job = jobs.remove(at: jobs.firstIndex { $0.id == id }!)
            job.isFirst = true
            if job.worker == nil, job.key != 0 {
                job.key += 100
                revoked.insert(job.key)
            }
            jobs.insert(job, at: jobs.firstIndex { !$0.isFirst || $0.id > id } ?? jobs.count)
            return job.worker == nil ? letGo() : []
        }

        mutating func end(_ id: UInt64) -> [Command] {
            let job = jobs.remove(at: jobs.firstIndex { $0.id == id }!)
            guard let worker = job.worker else { return letGo() }
            workers.removeAll { $0.id == worker }
            leaving += 1
            tidy()
            return [.stop(worker, job: id)]
        }

        func matches(_ schedule: WorkerSchedule) -> Bool {
            let view = schedule.view
            var numbers: [WorkerSchedule.GroupID: Int] = [:]
            func key(_ group: WorkerSchedule.GroupID) -> Int {
                if let number = numbers[group] { return number }
                let number = WorkerPoolModelTests.number(of: group, in: schedule)
                numbers[group] = number
                return number
            }
            func order(_ holds: Bool) -> [Int] {
                workers.filter { $0.job == nil && !$0.forgetting && ($0.key != 0) == holds }
                    .sorted { $0.idleSince < $1.idleSince }.map(\.id)
            }
            let sameJobs = view.jobs.elementsEqual(jobs) {
                $0.id == $1.id && key($0.group) == $1.key && $0.isFirst == $1.isFirst && $0.finishing == $1.finishing && $0.worker == $1.worker
            }
            let sameWorkers = view.workers.elementsEqual(workers) {
                $0.id == $1.id && $0.job == $1.job && key($0.group) == $1.key && $0.forgetting == $1.forgetting
                    && $0.wait == $1.wait && $0.turn == $1.turn
            }
            return sameJobs && sameWorkers && view.idle == order(false) && view.holders == order(true)
                && Set(view.revoked.map(key)) == revoked && schedule.live == workers.count
                && schedule.waiting == jobs.filter { $0.worker == nil }.count
                && schedule.leaving == leaving && schedule.asleep == parked
                && schedule.begun == Dictionary(uniqueKeysWithValues: begun.map { ("\($0.key)", [$0.value.all, $0.value.first]) })
        }
    }

    /// Whether the pool has nothing to do however its running jobs wait and wake.
    private static func ignoresWaits(_ before: WorkerSchedule, _ workers: [Scan.Worker]) -> Bool {
        var schedule = before, commands: [Command] = []
        for worker in workers where worker.job != nil {
            func hear(_ at: WorkerSchedule.Note.Place, _ turn: UInt64) {
                commands += schedule.heard(.init(at, turn: turn), from: worker.id) + schedule.pump()
            }
            hear(.parked, worker.turn)
            hear(.resumed, worker.turn + 1)
            if before.slices { hear(.past, worker.turn + 1) }
        }
        return commands.isEmpty
    }

    /// How often a walk took the pool above its limit and let a worker go.
    private static var retired = 0

    private static func walk(seed: UInt64, limit: Int, slices: Bool, keys: Int, crowd: Int) throws {
        var state = seed
        func draw(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int(state >> 33) % bound
        }
        let cap = limit + 1
        var schedule = WorkerSchedule(limit: limit, slices: slices, waitingCap: cap), scan = Scan(limit: limit, cap: cap, slices: slices), ends: [UInt64: UInt64] = [:]
        var next: UInt64 = 1, now: UInt64 = 0
        var reached = Coverage()
        for step in 0..<1_000 {
            var got: [Command] = [], want: [Command] = [], action = "pump"
            func hear(_ at: WorkerSchedule.Note.Place, _ worker: Scan.Worker, _ turn: UInt64) {
                let note = WorkerSchedule.Note(at, turn: turn)
                (got, want) = (schedule.heard(note, from: worker.id), scan.heard(note, worker.id))
            }
            let busy = scan.workers.filter { $0.job != nil }, live = scan.jobs.filter { !$0.finishing }
            switch draw(22) {
            case 0...3 where scan.jobs.count < crowd:
                action = "submit"
                let key = draw(keys + 1), task = draw(3), finish = draw(2) == 0
                let deadline = draw(3) == 0 ? now + UInt64(1 + draw(60)) : nil
                schedule.submit(next, task: "\(task)", key: Self.key(key), finish: finish, deadline: deadline, lastEnd: now + 80)
                scan.jobs.append(.init(id: next, task: task, key: key, finish: finish))
                ends[next] = deadline
                next += 1
            case 4, 5:
                // A job answers once it is awake.
                let awake = busy.filter { !$0.isAsleep }
                guard !awake.isEmpty else { continue }
                action = "answered"
                let worker = awake[draw(awake.count)], held = worker.key != 0 && draw(4) > 0
                let job = scan.jobs.first { $0.id == worker.job }!
                let (verdict, commands) = schedule.answered(job.id, by: worker.id, held: held, lost: draw(5) == 0)
                try check(verdict == (job.finishing ? .drop : .deliver), "Wrong verdict at step \(step).")
                (got, want) = (commands, scan.answered(worker.id, held: held))
            case 6:
                guard let worker = scan.workers.first(where: \.forgetting) else { continue }
                action = "forgot"
                (got, want) = (schedule.forgot(worker.id), scan.forgot(worker.id))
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
            case 11, 12:
                guard let worker = busy.filter({ !$0.isAsleep }).randomElement(draw) else { continue }
                action = "parked"
                // Now and then the schedule has not heard of a wait before this one.
                hear(.parked, worker, worker.turn + UInt64(draw(4) / 3))
            case 13, 14:
                guard let worker = busy.filter(\.isAsleep).randomElement(draw) else { continue }
                action = "resumed"
                hear(.resumed, worker, worker.turn + 1)
            case 16, 17:
                guard slices, let worker = scan.workers.filter({ $0.job != nil || $0.forgetting }).randomElement(draw) else { continue }
                action = "past"
                // It can be late, and then the run is over or the job waits.
                hear(.past, worker, worker.turn - UInt64(draw(2)))
            case 20:
                guard let job = scan.jobs.filter({ !$0.isFirst }).randomElement(draw), draw(3) == 0 else { continue }
                action = "go first"
                (got, want) = (schedule.goFirst(job.id), scan.goFirst(job.id))
            case 21:
                guard let job = scan.jobs.filter({ $0.worker != nil && !$0.isFirst }).randomElement(draw), draw(8) == 0 else { continue }
                action = "quit"
                (got, want) = (try require(schedule.quit(job.id), "Quit failed at step \(step).").1, scan.end(job.id))
            case 15:
                guard scan.leaving > 0 else { continue }
                action = "left"
                schedule.left()
                scan.leaving -= 1
            default:
                let heeded = schedule.heedsWaits
                (got, want) = (schedule.pump(), scan.pump())
                try check(heeded || !schedule.heedsWaits, "Seed \(seed), step \(step): a pump made waits matter that did not before.")
                if !schedule.heedsWaits { try check(ignoresWaits(schedule, scan.workers), "Seed \(seed), step \(step): a wait mattered that the pool does not heed.") }
            }
            reached.reach(action)
            try check(Set(got) == Set(want) && got.count == want.count, "Seed \(seed), step \(step): \(action) gave \(got), not \(want).")
            try check(scan.matches(schedule), "Seed \(seed), step \(step): the schedule differs after \(action).")
        }
        try reached.requireAll(["pump", "submit", "answered", "forgot", "cancel", "release", "time", "parked", "resumed", "left", "go first", "quit"] + (slices ? ["past"] : []))
        retired += schedule.counts.retired
        try check(schedule.teardown().count == scan.workers.count && schedule.live == 0 && schedule.waiting == 0 && schedule.nextDeadline == nil,
                  "Teardown left work behind.")
    }

    /// The entries that one transition of each kind reads, on average, with
    /// at least half of `n` jobs waiting.
    private static func reads(waiting n: Int, key: (Int) -> PrepKey?) throws -> [String: Double] {
        var schedule = WorkerSchedule(limit: 8, slices: true), result: [String: Double] = [:]
        var before = 0
        func record(_ name: String, _ count: Int) {
            result[name] = Double(schedule.reads - before) / Double(count)
            before = schedule.reads
        }
        var running: [(job: UInt64, worker: Int, held: Bool)] = [], slept: [(job: UInt64, worker: Int)] = []
        func pump() {
            for case .run(let job, let worker, let mode, _) in schedule.pump() { running.append((job, worker, mode != .work)) }
        }
        for id in 1...n { schedule.submit(UInt64(id), task: "\(id % 4)", key: key(id), finish: false, deadline: UInt64(4 * n - id)) }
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
        for id in (n - n / 8)..<n { _ = schedule.goFirst(UInt64(id)) }
        record("go first", n / 8)
        for _ in 0..<(n / 8) {
            let end = try require(schedule.nextDeadline, "No deadline is left.")
            let id = try require(schedule.due(at: end), "No job is due.")
            _ = try require(schedule.timedOut(id), "A due job was lost.")
        }
        record("timeout", n / 8)
        for _ in 0..<100 { pump() }
        record("pump", 100)
        // Each round one more job sleeps and another takes its place.
        // With one preparation the sleeper holds the only state, so it is one round.
        for _ in 0..<(n / 8) where !running.isEmpty {
            let (job, worker, _) = running.removeFirst()
            _ = schedule.heard(.init(.parked, turn: 1), from: worker)
            slept.append((job, worker))
            pump()
        }
        record("park and pump", slept.count)
        for (_, worker) in slept { _ = schedule.heard(.init(.parked, turn: 99), from: worker) }
        record("resume", slept.count)
        return result
    }

    static let cases: [Case] = [
        // A capture has a snapshot after every 64 steps, of what the last of them left.
        Case("WorkerPoolModelTests.aSnapshotComesAfterItsStep") {
            var said: [(action: String, args: [Int64])] = []
            var schedule = WorkerSchedule(limit: 2, slices: true, waitingCap: 1)
            schedule.record = { said.append(($0, $1)) }
            schedule.submit(1, task: "1", key: nil, finish: false)
            for _ in 0..<62 { _ = schedule.pump() }
            _ = schedule.teardown()
            // The first is before the first step. No job and no worker is left.
            try check(said.count == 66 && said[64].action == "teardown" && said[65].action.isEmpty && said[65].args.suffix(5) == [0, 0, 0, 0, 0],
                      "The end of the pool and the snapshot after it are \(said.suffix(2)).")
        },
        // A state that comes free again and again is offered once to a task that is full.
        Case("WorkerPoolModelTests.aFullTaskIsOfferedAStateOnce") {
            let key = Self.key(1)
            var schedule = WorkerSchedule(limit: 1, slices: true), offers: Set<Int> = []
            func run() throws -> (job: UInt64, worker: Int, turn: UInt64) {
                for case .run(let job, let worker, _, let turn) in schedule.pump() { return (job, worker, turn) }
                throw ItfProblem("No job started.")
            }
            schedule.submit(1, task: "long", key: nil, finish: false)
            let long = try run()
            _ = schedule.heard(.init(.past, turn: long.turn), from: long.worker)
            schedule.submit(2, task: "long", key: key, finish: false)
            for id in UInt64(3)..<1_000 {
                schedule.submit(id, task: "short", key: key, finish: false)
                let short = try run()
                try check(short.job == id, "Job \(short.job) started, and not \(id).")
                try check(schedule.answered(id, by: short.worker, held: true, lost: false).0 == .deliver, "An answer was lost.")
                offers.insert(schedule.offers)
            }
            try check(offers.max()! <= 2, "The tasks have \(offers.max()!) entries for one job that waits.")
            _ = schedule.answered(1, by: long.worker, held: false, lost: false)
            try check(try run().job == 2, "The job that was held back did not start.")
        },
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
            var schedule = WorkerSchedule(limit: 2, slices: true)
            schedule.submit(1, task: "1", key: nil, finish: true, deadline: nil, lastEnd: 600)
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
            try check(run.out == [.start(1), .run(1, on: 1, .prepare, turn: 1), .start(2), .run(3, on: 2, .work, turn: 1)] && run.schedule.hasWaited(2),
                      "A second worker prepared a state that one held.")
            _ = run.answer(1, by: 1, held: true)
            run.pump()
            try check(run.out == [.run(2, on: 1, .ask, turn: 2)] && run.schedule.hasWaited(2), "The holder did not take the job.")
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
            try check(run.out == [.run(3, on: 2, .prepare, turn: 2)], "The wrong state was replaced.")
        },
        Case("WorkerPoolModelTests.lostWorkerIsReplacedTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 1)
            run.pump()
            try check(run.answer(1, by: 1, lost: true) == .deliver, "A fault was not delivered.")
            run.pump()
            try check(run.out == [.run(2, on: 1, .prepare, turn: 2)] && run.schedule.counts.lost == 1, "The lost state was asked.")
        },
        Case("WorkerPoolModelTests.stopBeforeStartThenReuseTest") {
            var run = Run()
            for id in 1...3 { run.submit(UInt64(id)) }
            run.pump()
            _ = try run.end { $0.cancel(1) }
            run.pump()
            try check(run.out == [.start(3), .run(3, on: 3, .work, turn: 1)], "A stopped worker's place was not reused.")
        },
        Case("WorkerPoolModelTests.releasedFileLetsStateGoTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 1)
            run.pump()
            try check(run.schedule.release([1]).isEmpty, "A busy worker was asked to let go.")
            _ = run.answer(1, by: 1, held: true)
            run.pump()
            try check(run.out == [.run(2, on: 1, .ask, turn: 2)], "A waiting job lost its state.")
            _ = run.answer(2, by: 1, held: true)
            try check(run.out == [.forget(1, turn: 3)], "The state outlived its file.")
            run.submit(3)
            run.submit(4)
            run.pump()
            try check(run.out == [.start(2), .run(3, on: 2, .work, turn: 1), .start(3), .run(4, on: 3, .work, turn: 1)],
                      "A job waited for a worker that was letting go: \(run.out)")
            try check(run.schedule.forgot(1) == [.stop(1, job: nil)], "The pool stayed above its limit.")
        },
        Case("WorkerPoolModelTests.releasedStateGoesWithItsLastJobTest") {
            var run = Run()
            run.submit(1, 1)
            run.pump()
            _ = run.answer(1, by: 1, held: true)
            run.submit(2, 1)
            try check(run.schedule.release([1]).isEmpty, "A state went while a job waited for it.")
            try check(try run.end { $0.cancel(2) } == .waiting && run.out == [.forget(1, turn: 2)], "Nothing let the released state go.")
        },
        // The error of a preparation is for the jobs that wait for it. A later job
        // prepares for the same key beside them, however the first group ends.
        Case("WorkerPoolModelTests.failedPreparationTest") {
            for ending in ["answered", "cancelled", "timed out", "lost"] {
                var run = Run()
                run.submit(1, 1)
                run.pump()
                run.submit(2, 1)
                _ = run.answer(1, by: 1, held: true, failed: true)
                run.submit(3, 1)
                run.pump()
                try check(run.out == [.run(2, on: 1, .ask, turn: 2), .start(2), .run(3, on: 2, .prepare, turn: 1)], "\(ending): the later job got the old error, or the waiting one did not: \(run.out)")
                switch ending {
                case "answered": _ = run.answer(2, by: 1, held: true, failed: true)
                case "cancelled": _ = try run.end { $0.cancel(2) }
                case "timed out": _ = try run.end { $0.timedOut(2) }
                default: _ = run.answer(2, by: 1, held: false, lost: true)
                }
                if ending == "answered" { try check(run.out == [.forget(1, turn: 3)], "The error stayed.") }
                _ = run.answer(3, by: 2, held: true)
                run.submit(4, 1)
                run.pump()
                try check(run.out == [.run(4, on: 2, .ask, turn: 2)], "\(ending): the state of the second preparation was lost: \(run.out)")
                try check(run.schedule.counts.prepared == 2, "\(ending): \(run.schedule.counts.prepared) preparations.")
            }
        },
        Case("WorkerPoolModelTests.queuedJobStartsWhileOtherSleepsTest") {
            var run = Run(limit: 1)
            run.submit(1)
            run.submit(2)
            run.pump()
            run.park(1)
            run.pump()
            try check(run.out == [.start(2), .run(2, on: 2, .work, turn: 1)], "A sleeping job kept its place.")
            run.resume(1)
            try check(run.out.isEmpty && run.schedule.live == 2, "A woken job was held back.")
            _ = run.answer(1, by: 1)
            try check(run.out == [.stop(1, job: nil)] && run.schedule.counts.retired == 1, "The pool stayed above its limit.")
            run.schedule.left()
            try check(run.schedule.leaving == 0, "A worker that ended still counted.")
        },
        Case("WorkerPoolModelTests.idleWorkerLeavesForWokenJobTest") {
            var run = Run(limit: 1)
            run.submit(1)
            run.pump()
            run.park(1)
            run.submit(2)
            run.pump()
            _ = run.answer(2, by: 2)
            try check(run.out.isEmpty && run.schedule.live == 2, "An idle worker left a pool with room.")
            run.resume(1)
            try check(run.out == [.stop(2, job: nil)], "The pool stayed above its limit.")
        },
        Case("WorkerPoolModelTests.parkedJobStoppedTest") {
            var run = Run(limit: 1)
            run.submit(1)
            run.pump()
            run.park(1)
            try check(try run.end { $0.cancel(1) } == .running(1) && run.out == [.stop(1, job: 1)], "Cancel kept a sleeping worker.")
            run.resume(1)
            try check(run.out.isEmpty && run.schedule.asleep == 0 && run.schedule.leaving == 1, "A stopped job came back.")
            run.schedule.left()
            try check(run.schedule.leaving == 0, "The stopped worker did not leave.")
        },
        Case("WorkerPoolModelTests.capFullKeepsCountingTest") {
            var run = Run()
            for id in 1...4 { run.submit(UInt64(id)) }
            run.pump()
            run.park(1)
            run.park(2)
            run.pump()
            try check(run.out == [.start(3), .run(3, on: 3, .work, turn: 1)] && run.schedule.asleep == 1 && run.schedule.waiting == 1,
                      "A sleeping job past the cap gave up its place.")
        },
        Case("WorkerPoolModelTests.longJobsHoldNothingUpTest") {
            var run = Run()
            for id in 1...4 { run.submit(UInt64(id)) }
            run.pump()
            run.pass(1)
            run.pump()
            try check(run.out.isEmpty, "A job started beside one in its first slice: \(run.out)")
            run.pass(2)
            run.pump()
            try check(run.out == [.start(3), .run(3, on: 3, .work, turn: 1)], "Jobs past their slice held one up: \(run.out)")
            _ = run.answer(3, by: 3)
            run.pump()
            try check(run.out == [.run(4, on: 3, .work, turn: 2)], "A short job started a worker for the next: \(run.out)")
        },
        Case("WorkerPoolModelTests.wokenJobsHoldNothingUpTest") {
            var run = Run(limit: 1, waitingCap: 3)
            for id in 1...2 {
                run.submit(UInt64(id))
                run.pump()
                run.park(id)
            }
            for id in 1...2 { run.resume(id) }
            run.submit(3)
            run.submit(4)
            run.pump()
            try check(run.out == [.start(3), .run(3, on: 3, .work, turn: 1)] && run.schedule.waiting == 1, "Woken jobs held one up: \(run.out)")
        },
        // Where no job gives way, one starts above the limit, and the next waits.
        Case("WorkerPoolModelTests.oneStartsAboveTheLimitTest") {
            var run = Run(limit: 1, slices: false, waitingCap: 3)
            for id in 1...2 {
                run.submit(UInt64(id))
                run.pump()
                try check(run.out.count == 2, "Job \(id) did not start.")
                run.park(id)
                run.resume(id)
            }
            run.submit(3)
            run.pump()
            try check(run.out.isEmpty, "Two jobs started above the limit: \(run.out)")
            _ = run.answer(1, by: 1)
            run.pump()
            try check(run.schedule.waiting == 0, "A job that ended kept its place.")
        },
        // A job whose state is held does not pass an earlier one, and keeps the state.
        Case("WorkerPoolModelTests.heldStateIsNoShortcutTest") {
            var run = Run(limit: 1)
            run.submit(1, 1)
            run.pump()
            _ = run.answer(1, by: 1, held: true)
            run.submit(2)
            run.submit(3, 1)
            run.pump()
            try check(run.out == [.start(2), .run(2, on: 2, .work, turn: 1)], "A later job was first, or lost its state: \(run.out)")
            _ = run.answer(2, by: 2)
            run.pump()
            try check(run.out == [.stop(2, job: nil), .run(3, on: 1, .ask, turn: 2)] || run.out == [.run(3, on: 1, .ask, turn: 2)],
                      "The job did not get its state: \(run.out)")
        },
        Case("WorkerPoolModelTests.unwantedStateGoesFirstTest") {
            var run = Run()
            run.submit(1, 1)
            run.submit(2, 2)
            run.pump()
            _ = run.answer(1, by: 1, held: true)
            _ = run.answer(2, by: 2, held: true)
            run.submit(3)
            run.submit(4, 1)
            run.pump()
            try check(run.out == [.run(3, on: 2, .work, turn: 2), .run(4, on: 1, .ask, turn: 2)], "A wanted state was replaced: \(run.out)")
        },
        Case("WorkerPoolModelTests.goesBeforeEarlierJobsTest") {
            var run = Run(limit: 1)
            for id in 1...4 { run.submit(UInt64(id), finish: id == 4) }
            run.pump()
            try check(run.schedule.goFirst(4).isEmpty && run.schedule.goFirst(4).isEmpty, "Going first gave commands.")
            run.pass(1)
            run.pump()
            try check(run.out == [.start(2), .run(4, on: 2, .work, turn: 1)], "An earlier job started first: \(run.out)")
            try check(run.schedule.quit(1)?.1 == [.stop(1, job: 1)] && run.schedule.quit(2) == nil, "The quit did not stop the job that runs, or stopped one that waits.")
        },
        Case("WorkerPoolModelTests.goesFirstWithItsOwnStateTest") {
            var run = Run(limit: 1)
            run.submit(1, 1)
            run.pump()
            run.submit(2, 1, finish: true)
            run.pass(1)
            run.pump()
            try check(run.out.isEmpty, "A second worker prepared a state that one held.")
            _ = run.schedule.goFirst(2)
            run.pump()
            try check(run.out == [.start(2), .run(2, on: 2, .prepare, turn: 1)], "The job waited for a state on a busy worker: \(run.out)")
            _ = run.answer(2, by: 2, held: true)
            try check(run.out == [.forget(2, turn: 2)], "The second state stayed: \(run.out)")
        },
        Case("WorkerPoolModelTests.longForgetLeavesItsPlaceTest") {
            var run = Run(limit: 1)
            run.submit(1, 1)
            run.pump()
            _ = run.schedule.release([1])
            _ = run.answer(1, by: 1, held: true)
            run.pass(1)
            for id in 2...3 {
                run.submit(UInt64(id))
                run.pump()
                _ = run.answer(UInt64(id), by: 2)
            }
            try check(run.schedule.counts.started == 2 && run.schedule.live == 2, "A state that is let go for long kept its place.")
            try check(run.schedule.forgot(1) == [.stop(1, job: nil)], "The pool stayed above its limit.")
        },
        Case("WorkerPoolModelTests.computingJobsLeaveRoomForWokenTest") {
            var run = Run(limit: 1, waitingCap: 9)
            for id in 1...3 {
                run.submit(UInt64(id))
                run.pump()
                _ = try run.end { $0.cancel(UInt64(id)) }
            }
            run.submit(4)
            run.pump()
            try check(run.out.isEmpty && run.schedule.leaving == 3, "Stopped workers could hold every executor.")
            run.schedule.left()
            run.pump()
            try check(run.out == [.start(4), .run(4, on: 4, .work, turn: 1)], "A worker that ended kept its executor.")
        },
        // Four jobs wake together, and the pool lets three workers go.
        Case("WorkerPoolModelTests.leavingWorkersHoldUpAJobTest") {
            var run = Run(limit: 1, waitingCap: 9)
            for id in 1...4 {
                run.submit(UInt64(id))
                run.pump()
                run.park(id)
            }
            for id in 1...4 { run.resume(id) }
            for id in 1...4 { _ = run.answer(UInt64(id), by: id) }
            run.submit(5)
            run.pump()
            try check(run.out.isEmpty && run.schedule.running == 0 && run.schedule.isChangingWorkers,
                      "Nothing says that a queued job waits for workers that leave: \(run.out)")
            run.schedule.left()
            run.pump()
            try check(run.out == [.run(5, on: 4, .work, turn: 3)], "The job did not start: \(run.out)")
            for _ in 1...2 { run.schedule.left() }
            try check(!run.schedule.isChangingWorkers, "Workers that ended still counted.")
        },
        Case("WorkerPoolModelTests.snapshotOrder") {
            let counts = WorkerSchedule.Counts(started: 2, answered: 3, lost: 4, stopped: 5, timedOut: 6, dropped: 7, retired: 8)
            try check(WorkerSchedule.totals(limit: 1, slices: true, counts: counts, leaving: 9) == [1] + Array(1...9),
                      "A snapshot's numbers are not in the order that models/captures/worker_pool.qnt reads.")
        },
        Case("WorkerPoolModelTests.seededWalk") {
            for (seed, limit, keys, crowd) in [(1, 1, 1, 6), (2, 2, 2, 12), (3, 3, 5, 24), (4, 8, 12, 60)] as [(UInt64, Int, Int, Int)] {
                for slices in [true, false] { try walk(seed: seed, limit: limit, slices: slices, keys: keys, crowd: crowd) }
            }
            try check(retired > 0, "No walk took the pool above its limit.")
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
                let few = try reads(waiting: 250, key: key), many = try reads(waiting: 2_000, key: key)
                for (step, count) in many.sorted(by: { $0.key < $1.key }) {
                    let base = few[step]!
                    print("worker schedule, \(name), \(step): \(base) entries with 250 waiting, \(count) with 2000")
                    try check(count <= base * 1.5 + 4, "One \(step) (\(name)) reads \(base) entries with 250 jobs waiting, and \(count) with 2000.")
                }
            }
        },
    ]
}

private extension Array {
    /// An element that a walk's own sequence chooses.
    func randomElement(_ draw: (Int) -> Int) -> Element? { isEmpty ? nil : self[draw(count)] }
}
