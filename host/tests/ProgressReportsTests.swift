import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost

/// How far real jobs have come, and the turns that requests share for it.
@MainActor
enum ProgressReportsTests {
    static let cases: [Case] = [
        Case("ProgressReportsTests.requestsShareTheirTurns", requestsShareTheirTurns),
        Case("ProgressReportsTests.aStepGivesWhatWasDue", aStepGivesWhatWasDue),
        Case("ProgressReportsTests.aTimeoutInTheStepIsLast", sanitizerSkip: .signalHandlerLongJump, aTimeoutInTheStepIsLast),
        Case("ProgressReportsTests.theAnswerBringsTheLast", theAnswerBringsTheLast),
        Case("ProgressReportsTests.aHeldAnswerKeepsItsReport", aHeldAnswerKeepsItsReport),
        Case("ProgressReportsTests.aCancelledJobThatFinishesTellsNobody", aCancelledJobThatFinishesTellsNobody),
        Case("ProgressReportsTests.whoDoesNotListenIsNotTold", whoDoesNotListenIsNotTold),
        Case("ProgressReportsTests.onlyATasksJobReports", onlyATasksJobReports),
    ]

    private static func request(_ id: UInt64, rounds: UInt32, every: UInt32 = 100, timeout: UInt32 = 0,
                                finishes: Bool = false, stream: Bool = false, prepares: Bool = false) -> [UInt8] {
        var body: [UInt8] = stream ? [0] : []
        Wire.putStr(&body, "report")
        Wire.putU32(&body, 4)
        Wire.putU32(&body, rounds)
        for word in [0, timeout, 0] { Wire.putU32(&body, word) }  // files, timeout, memory limit
        body += [1, finishes ? 2 : 1, prepares ? 1 : 0]  // quit, cancel, preparation
        if prepares {
            Wire.putStr(&body, "prepare")
            Wire.putU32(&body, 4)
            Wire.putU32(&body, 0)
        }
        return ServiceTableTests.effect(id, kind: stream ? 184 : 8, progressMS: every, body: body)
    }

    private static func withJobs(_ requests: [UInt8], held: Bool = true, limit: Int = 4,
                                 job: @escaping @convention(c) (RocList, RocList) -> RocList = roc_test_reporting_job,
                                 _ body: (Host, WorkService, RequestCounts) throws -> Void) throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        roc_test_naps_begin(100)
        try ServiceTableTests.recording(configure: {
            $0.workCall = job
            $0.prepareCall = roc_test_reporting_preparation
            $0.askCall = roc_test_keeping_job
        }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = limit
            let counts = RequestCounts()
            (host.requests.specWork, host.requests.knownWork) = (counts, RequestCounts())
            if held { service.holdClock() }
            defer { if held { zl_hold(0) } }
            host.apply([0] + requests, layout: false)
            try body(host, service, counts)
        }
    }

    private static func wait(_ why: @autoclosure () -> String, until done: () -> Bool) throws {
        let began = HostClock.now()
        while !done(), HostClock.now() - began < 60_000_000_000 { _ = CFRunLoopRunInMode(.defaultMode, 0.005, true) }
        try check(done(), why())
    }

    private static func rest(_ service: WorkService) throws {
        try wait("The jobs did not rest: \(service.updatedJobSummary())") { service.isAtRest() }
    }

    /// Each report as its number, and an end as minus its tag, after the request's id.
    private static var seen: [[Int]] {
        ServiceTableTests.received.map { frame in
            var bytes = Reader(frame.bytes)
            _ = bytes.u8()
            let isLast = bytes.u8() == 1, tag = Int(bytes.u16())
            _ = (bytes.u32(), bytes.u32())
            if isLast { return [Int(frame.id), -tag] }
            _ = bytes.u8()
            return [Int(frame.id), Int(bytes.u64())]
        }
    }

    /// Requests that begin at different times are due together, and one with another
    /// interval is not. Nothing is closer than its interval.
    private static func requestsShareTheirTurns() throws {
        let requests = Requests(pending: Pending())
        for id in 1...4 as ClosedRange<UInt64> { requests.begin(id, kind: 8, handler: nil, allowsUpdates: true) }
        let tickets = (1...4).map { requests[$0]!.request }
        var now: UInt64 = 0, given: [[UInt64]] = [], turn: [UInt64] = []
        var context = ServiceContext(requests: requests, pageHandles: HandleTable(), deliver: { request, _, _, _, _, _ in turn.append(request.id) })
        context.fromTimer = { body in
            turn = []
            body()
            given.append(turn)
        }
        let reports = ProgressReports(context, now: { now }) { _, body in
            Timer(timeInterval: 1_000, repeats: false) { _ in MainActor.assumeIsolated { body() } }
        }
        func hear(_ index: Int, every: UInt32, at time: UInt64) {
            now = time * 1_000_000
            reports.heard(from: tickets[index], every: every) { ProgressSlot.Newest(report: ProgressReport(done: 1, total: nil), time: nil, made: 1) }
        }
        func fire(at time: UInt64) throws {
            now = time * 1_000_000
            try require(reports.timer, "Nothing is due.").fire()
        }
        hear(2, every: 100, at: 0)
        hear(0, every: 100, at: 60)
        hear(3, every: 250, at: 70)
        hear(1, every: 100, at: 90)
        try fire(at: 100)
        try check(given == [[1, 2, 3]] && reports.timer != nil, "The first turn gave \(given).")
        // The main thread was busy and gives the next one late.
        hear(0, every: 100, at: 101)
        try fire(at: 290)
        hear(0, every: 100, at: 291)
        try check(reports.dueTime(of: tickets[0]) == 390_000_000, "The late report did not move the next one.")
        reports.drop(tickets[0])
        try fire(at: 320)
        try check(given == [[1, 2, 3], [1], [4]] && reports.timer == nil, "A dropped report came, or a timer runs for nothing: \(given)")
    }

    /// The job wakes in the step and reports again at once. The page gets the number
    /// that was due, and the job's last one with the answer.
    private static func aStepGivesWhatWasDue() throws {
        try withJobs(request(1, rounds: 3)) { host, service, counts in
            for number in [3, 6] {
                try rest(service)
                try check(service.moveClock(by: 100), "The clock did not move.")
                try check(seen.last == [1, number], "The step gave \(seen).")
            }
            try wait("The job did not end.") { host.pending.requests == 0 }
            try check(seen == [[1, 3], [1, 6], [1, 9], [1, -10]], "The page got \(seen).")
            let work = counts.read()
            try check(work.progressMade == 9 && work.progressGiven == 3, "\(work.progressMade) reports made and \(work.progressGiven) given.")
        }
    }

    private static func aTimeoutInTheStepIsLast() throws {
        try withJobs(request(1, rounds: 2, timeout: 100)) { host, service, _ in
            try rest(service)
            // A step that goes too far takes nothing.
            try check(!service.moveClock(by: .max) && seen.isEmpty, "The clock moved further than it can.")
            try check(service.moveClock(by: 100), "The clock did not move.")
            // The job that woke has all the time it wants before its end.
            usleep(20_000)
            service.endOverdue()
            try check(seen == [[1, 3], [1, -7]], "The page got \(seen).")
            try wait("The job did not stop.") { service.work.schedule.leaving == 0 && host.pending.requests == 0 }
            try check(seen.count == 2, "A report came after the end: \(seen)")
        }
    }

    /// By the Mac's own clock, and with an interval that is never over.
    private static func theAnswerBringsTheLast() throws {
        try withJobs(request(1, rounds: 1, every: 600_000), held: false) { host, service, counts in
            try wait("The job did not end.") { host.pending.requests == 0 }
            try check(seen == [[1, 3], [1, -10]], "The page got \(seen).")
            try check(service.reports.timer == nil, "A timer runs for a job that has ended.")
            try check(counts.read().progressGiven == 1, "\(counts.read().progressGiven) reports were given.")
        }
    }

    private static func aHeldAnswerKeepsItsReport() throws {
        try withJobs([]) { host, service, _ in
            service.work.heldAnswers = HeldAnswers()
            host.apply([0] + (1...3).flatMap { request($0, rounds: 1) }, layout: false)
            try wait("The jobs did not end.") { service.work.heldAnswers?.count == 3 && service.isAtRest() }
            try check(try StreamTests.give(2, host) == nil, "The second answer was not given.")
            try check(seen == [[2, 3], [2, -10]], "The given answer lost its report: \(seen)")
            try check(service.moveClock(by: 100), "The clock did not move.")
            try check(seen.dropFirst(2) == [[1, 3], [3, 3]], "The step gave \(seen).")
            service.releaseHeldAnswers { host.answeringTogether(limit: .max, $0) }
            try check(seen.dropFirst(4) == [[1, -10], [3, -10]], "The release gave \(seen).")
        }
    }

    private static func aCancelledJobThatFinishesTellsNobody() throws {
        try withJobs(request(1, rounds: 3, finishes: true)) { host, service, counts in
            try rest(service)
            host.apply([0] + ServiceTableTests.cancel(1), layout: false)
            // The three that nobody read count in the step that cancels.
            let known = try require(host.requests.knownWork, "Nothing counts what the page knows.")
            try check(known.read().progressMade == 3, "The cancel counted \(known.read().progressMade) reports.")
            let wakes = counts.read().mainWake, messages = service.work.waits.messages
            try check(service.reports.timer == nil, "A timer runs for a request that has gone.")
            for _ in 0..<2 {
                try rest(service)
                try check(service.moveClock(by: 100), "The clock did not move.")
            }
            try wait("The job did not finish.") { service.work.jobs.isEmpty && host.pending.requests == 0 }
            try check(seen.isEmpty, "A report came after the cancel: \(seen)")
            // Each sleep and the end of it can send one. No report does.
            try check(service.work.waits.messages <= messages + 4 && counts.read().mainWake <= wakes + 5,
                      "Reports of a cancelled job woke the main thread.")
        }
    }

    private static func whoDoesNotListenIsNotTold() throws {
        try withJobs(request(1, rounds: 1, every: 0)) { host, service, counts in
            try wait("The job did not end.") { host.pending.requests == 0 }
            try check(seen == [[1, -10]] && service.work.waits.messages == 0, "The page got \(seen).")
            let work = counts.read()
            try check(work.progressMade == 3 && work.progressGiven == 0 && work.mainWake == 2,
                      "A page that does not listen paid for the reports: \(work.mainWake) wakes.")
        }
    }

    /// `Worker.report_progress!` ends the job for each of these.
    private static func onlyATasksJobReports() throws {
        try withJobs(request(1, rounds: 1, every: 0, stream: true), job: roc_test_misreporting_job) { host, _, _ in
            try wait("The stream did not end.") { host.pending.requests == 0 }
            try check(ServiceTableTests.received.last?.bytes.last == 144, "A stream's job could report.")
        }
        try withJobs(request(1, rounds: 1, prepares: true)) { host, _, _ in
            try wait("The job did not end.") { host.pending.requests == 0 }
            try check(roc_test_preparation_status() == 254, "A preparation could report.")
            try check(roc_progress_report(1, 1, 1) == 254, "The page could report.")
        }
    }
}
