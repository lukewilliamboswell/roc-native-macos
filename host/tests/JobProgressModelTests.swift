import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// The slot, the reports and the turns they share against models/job_progress.qnt.
@MainActor
enum JobProgressModelTests {
    static let model = "job_progress"

    /// The slot, what is due and who shares a turn are the host's. The job's place, the clock and what
    /// the page saw are kept here. A part of the model's interval is a millisecond.
    @MainActor private final class Run {
        static let every: UInt32 = 4, deadline = 14
        static let part: UInt64 = 1_000_000
        private struct Seen { let n: Int, at: Int, final: Bool }
        /// The unread numbers of the slot, which outlives the request.
        private final class Job: Sendable { let progress = ProgressSlot() }

        private let held: Bool
        private let job = Job()
        private let requests = Requests(pending: Pending())
        private let request: ServiceRequest
        private var reports: ProgressReports!
        private var now = 0, told = false, last = -1
        private var place = "running", wake = 0, made = 0, kept = 0
        private var stepping = false, taken: [ProgressReports.Taken] = [], timesOut = false
        private var page: [Seen] = [], isLast = false, ended = false, cancelled = false
        /// `Host` keeps the answers of the open turn and asks `rule` when it ends.
        private var rule = AnswerTurns(), turn: [Int] = [], isOver = true, others = 0
        private(set) var turns: [[Int]] = []
        private let limited: Bool

        init(held: Bool, limited: Bool) {
            (self.held, self.limited) = (held, limited)
            if limited { rule.limit = 1 }
            requests.begin(1, kind: 8, handler: nil, allowsUpdates: true)
            request = requests[1]!.request
            var context = ServiceContext(requests: requests, pageHandles: HandleTable(), deliver: { [weak self] _, tag, body, _, end, _ in
                guard let self, tag == ProgressReport.tag, end == .update else { return }
                var bytes = Reader(body)
                _ = bytes.u8()
                page.append(Seen(n: Int(bytes.u64()), at: now, final: isLast))
                collect(1)
            })
            context.together = { [weak self] body in self?.together(body) }
            context.fromTimer = { [weak self] body in self?.fromTimer(body) }
            // The timer is never on the run loop. `fire` runs it.
            reports = ProgressReports(context, now: { [weak self] in UInt64(self?.now ?? 0) * Self.part }) { _, body in
                Timer(timeInterval: 1_000, repeats: false) { _ in MainActor.assumeIsolated { body() } }
            }
            if held { reports.hold() }
        }

        private func over() {
            isLast = true
            reports.end(request, { job.progress.finish() }) {
                ended = true
                collect(2)
            }
            isLast = false
        }

        // As `Host.collect`, `answeringTogether`, `answeringFromTimer` and `closeAnswers`.
        private func collect(_ answer: Int) {
            if isOver { rule.open(endsWithPass: true) }
            isOver = false
            turn.append(answer)
            if rule.join() { close() }
        }
        private func close() {
            guard !isOver else { return }
            rule.close()
            turns.append(turn)
            (turn, isOver) = ([], true)
        }
        private func together(_ body: () -> Void) {
            let previous = rule.beginTogether(.max)
            body()
            if rule.endTogether(previous) { close() }
        }
        private func fromTimer(_ body: () -> Void) {
            let previous = rule.beginTogether(nil)
            body()
            if rule.endTogether(previous) || !rule.isGiving { close() }
        }

        private func wakeUp() { if place == "sleeping", wake <= now { place = "running" } }

        func perform(_ action: String, by: Int = 0) throws {
            switch action {
            case "init": break
            case "report":
                made += 1
                if !job.progress.isClosed { kept = made }
                if job.progress.put(ProgressReport(done: UInt64(made), total: nil)) == .first { told = true }
            case "sleep": (place, wake) = ("sleeping", now + Int(Self.every))
            case "finish": place = "finished"
            case "hear":
                told = false
                if !ended, job.progress.unread != nil { reports.heard(from: request, every: Self.every) { [job] in job.progress.take() } }
            case "end": over()
            case "cancel":
                reports.drop(request)
                job.progress.finish()
                (ended, cancelled) = (true, true)
            case "pass":
                now += 1
                wakeUp()
            case "fire":
                try require(reports.timer, "No timer runs for the report that is due.").fire()
                last = now
            case "timeOut":
                fromTimer { over() }
                place = "stopped"
            case "other":
                others += 1
                collect(3)
            case "passEnds": close()
            case "advance":
                now += by
                timesOut = !ended && place != "finished" && now >= Self.deadline
                let last: ProgressReports.Source = { [job] in job.progress.finish() }
                taken = reports.take(dueBy: UInt64(now) * Self.part, ending: timesOut ? [(request, last)] : [])
                stepping = true
                wakeUp()
            case "give":
                isLast = timesOut
                reports.give(taken)
                isLast = false
                if !taken.isEmpty, !timesOut { last = now }
                (stepping, taken) = (false, [])
            case "expire":
                if !ended { fromTimer { over() } }
                (timesOut, place) = (false, "stopped")
            default: throw ItfProblem("Unknown progress action \(action)")
            }
            let due = reports.dueTime(of: request)
            try check((reports.timer?.isValid == true) == (due != nil && !held), "The timer does not follow what is due.")
        }

        var numbers: [Int] { page.map(\.n) }
        var dueTime: Int { reports.dueTime(of: request).map { Int($0 / Self.part) } ?? -1 }

        var state: ItfValue {
            .record(["state": .record([
                "held": .bool(held), "limited": .bool(limited), "now": .int(now),
                "unread": .int(Int(job.progress.unread?.done ?? 0)), "closed": .bool(job.progress.isClosed),
                "told": .bool(told), "due": .int(dueTime), "last": .int(last),
                "job": .text(place), "wake": .int(wake), "made": .int(made), "kept": .int(kept),
                "stepping": .bool(stepping), "taken": .int(Int(taken.first?.newest.report.done ?? 0)), "timesOut": .bool(timesOut),
                "page": .list(page.map { .record(["n": .int($0.n), "at": .int($0.at), "final": .bool($0.final)]) }),
                "ended": .bool(ended), "cancelled": .bool(cancelled),
                "turn": .list(turn.map { .int($0) }), "turns": .list(turns.map { .list($0.map { .int($0) }) }), "others": .int(others),
            ])])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run: Run?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard (step.action == "init") == (index == 0) else { throw ItfProblem("Expected init only at step 0") }
                expected = step.values.description
                if index == 0 {
                    guard case .record(let variables) = step.values, case .record(let fields) = variables["state"],
                          case .bool(let held) = fields["held"], case .bool(let limited) = fields["limited"] else { throw ItfProblem("Expected the state of a job's progress") }
                    run = Run(held: held, limited: limited)
                }
                let stopped = ReplayFailure(model: model, trace: file.path, step: index,
                                            problem: "Swift stopped during \(step.action)",
                                            expected: expected, observed: run!.state, stopped: true)
                try report(.step(stopped.description))
                try run!.perform(step.action, by: step.picks["by"]?.int ?? 0)
                guard run!.state == step.values else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run?.state)
            }
        }
        try check(!trace.states.isEmpty, "The progress trace has no initial state.")
        return trace.states.count - 1
    }

    /// A step of the held clock is `+4`, and `4` passes that much of the Mac's own.
    private static func run(held: Bool, limited: Bool = true, _ actions: String, _ done: (Run) -> Bool) throws {
        let run = Run(held: held, limited: limited)
        for action in actions.split(separator: " ").map(String.init) {
            if action.hasPrefix("+") {
                try run.perform("advance", by: Int(action.dropFirst())!)
            } else if let parts = Int(action) {
                for _ in 0..<parts { try run.perform("pass") }
            } else {
                try run.perform(action)
            }
        }
        try check(done(run), "After \(actions): \(run.state)")
    }

    static let cases: [Case] = [
        Case("JobProgressModelTests.manyReportsGiveTheNewestTest") {
            try run(held: false, "report hear report report 4 fire") { $0.numbers == [3] }
        },
        Case("JobProgressModelTests.lateReportDelaysTheNextTest") {
            try run(held: false, "report hear 7 fire report hear") { $0.dueTime == 11 }
        },
        Case("JobProgressModelTests.lastComesBeforeTheAnswerTest") {
            try run(held: false, "report hear 4 fire report finish end hear") { $0.numbers == [1, 2] && $0.dueTime == -1 }
        },
        Case("JobProgressModelTests.cancelDropsTheUnreadTest") {
            try run(held: false, "report hear cancel report") { $0.numbers == [] && $0.dueTime == -1 }
        },
        Case("JobProgressModelTests.wokenJobCannotReplaceTest") {
            try run(held: true, "report hear sleep +4 report give hear sleep +4 give") { $0.numbers == [1, 2] }
        },
        Case("JobProgressModelTests.wokenJobTimesOutTest") {
            try run(held: true, "sleep +4 give sleep +4 give report hear sleep +6 report give expire") { $0.numbers == [1] }
        },
        Case("JobProgressModelTests.heldAnswerKeepsItsReportTest") {
            try run(held: true, "report finish hear +4 give end") { $0.numbers == [1] }
        },
        Case("JobProgressModelTests.longStepGivesOneTest") {
            try run(held: true, "report finish hear +6 give") { $0.numbers == [1] }
        },
        Case("JobProgressModelTests.cancelBeforeTheTimeoutTest") {
            try run(held: true, "report hear sleep +6 give sleep +6 give report hear sleep +4 give cancel expire") {
                $0.numbers == [1, 2] && $0.turns == [[1], [1]]
            }
        },
        Case("JobProgressModelTests.answersOfAPassInASpecTest") {
            try run(held: false, "report finish end other other") { $0.turns == [[1, 2], [3], [3]] }
        },
        Case("JobProgressModelTests.answersOfAPassInAnAppTest") {
            try run(held: false, limited: false, "other report finish end other passEnds") { $0.turns == [[3, 1, 2, 3]] }
        },
    ]
}
