import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost

/// Answers of services that follow one another share an engine turn and a
/// layout pass. Everything else ends that turn before it has its own.
@MainActor
enum AnswerGroupTests {
    static let cases: [Case] = [
        Case("AnswerGroupTests.answersShareOneTurn") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-vstack", 10, in: 0))
                let answers = try begin(1...41, in: host)
                roc_test_engine_readers(3)
                defer { roc_test_engine_readers(0) }
                AlertTests.answer = { [0] + AlertTests.text("\($0.handler)", 100 + $0.handler, in: 10) }
                @MainActor func work(_ body: () throws -> Void) rethrows -> WorkCounters {
                    let before = host.primaryWindow.work
                    try body()
                    return WorkCounters.delta(from: before, to: host.primaryWindow.work)
                }
                let one = work { answers[0]() }
                let many = try work {
                    try during(host) { host.answeringTogether { answers[1..<40].forEach { $0() } } }
                        .expect(Array(repeating: ROC_TEST_COLLECT, count: 39) + [ROC_TEST_SETTLE])
                }
                let last = work { answers[40]() }
                try check(AlertTests.events.map(\.handler) == Array(1...41), "The answers came in another order.")
                try check([one, many, last].map(\.readersTested) == [3, 3 * 39, 3],
                          "The turns counted \([one, many, last].map(\.readersTested)) readers for 1, 39 and 1 answers that go over 3 each.")
                try check(one.rocTurn == 1 && many.rocTurn == 1 && many.layoutPass <= one.layoutPass,
                          "39 answers took \(many.rocTurn) turns and \(many.layoutPass) layout passes, and one took \(one.layoutPass).")
                try check(many.queueVisit == 2 * 39, "The host looked at \(many.queueVisit) entries for 39 answers.")
                try check(host.node(140).parent === host.node(10) && host.request(40) == nil, "The last answer changed nothing.")
            }
        },
        Case("AnswerGroupTests.clickEndsTheGroup") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-button", 10, in: 0) + InputOrderTests.listen("click", at: 10))
                let answers = try begin(1...3, in: host)
                // Jobs of one pass, as when a worker answers while a callback of
                // the page waits. The click may not wait for the last answer.
                let calls = during(host) {
                    host.answeringTogether {
                        answers[0]()
                        answers[1]()
                        host.dispatch("click", at: host.node(10))
                        answers[2]()
                    }
                }
                try calls.expect([ROC_TEST_COLLECT, ROC_TEST_COLLECT, ROC_TEST_SETTLE, ROC_TEST_EVENT, ROC_TEST_COLLECT, ROC_TEST_SETTLE])
                try check(AlertTests.events.map(\.node) == [Wire.effectNode, Wire.effectNode, 10, Wire.effectNode],
                          "The click did not keep its place among the answers.")
            }
        },
        Case("AnswerGroupTests.answersOfAPassEndWithIt") {
            try AlertTests.withHost { host in
                let answers = try begin(1...3, in: host)
                var seen: [Bool] = []
                for answer in answers {
                    MainActorFIFO.shared.post {
                        answer()
                        seen.append(host.turnQueue.collecting)
                    }
                }
                let calls = try during(host) { try MainLoop.wait { host.request(3) == nil } }
                try check(!host.turnQueue.collecting, "The pass left its group open.")
                try check(seen == [true, true, true] && calls.all.last == ROC_TEST_SETTLE, "An answer ended the group of its pass.")
            }
        },
        Case("AnswerGroupTests.cancelledAnswerIsNotDelivered") {
            try AlertTests.withHost { host in
                let first = Observation(), second = Observation()
                host.requests.begin(1, kind: 3, handler: nil, allowsUpdates: false) { _ in first }
                host.requests.begin(2, kind: 3, handler: nil, allowsUpdates: false) { _ in second }
                let one = try require(host.request(1), "No request."), two = try require(host.request(2), "No request.")
                AlertTests.answer = { $0.handler == 1 ? [0] + ServiceTableTests.cancel(2) : [] }
                host.answeringTogether {
                    host.answer(one, tag: 0, [], last: true)
                    host.answer(two, tag: 0, [], last: true)
                    // A request ends with its last answer, also before the group does.
                    host.answer(two, tag: 0, [], last: true)
                }
                try check(first.seen == ["delivered", "finished"] && second.seen == ["cancelled"],
                          "The answers were recorded as \(first.seen) and \(second.seen).")
                try check(AlertTests.events.count == 2, "The engine got \(AlertTests.events.count) answers for two requests.")
            }
        },
        Case("AnswerGroupTests.waitingInputRunsBeforeAFollowUp") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-button", 10, in: 0) + InputOrderTests.listen("click", at: 10))
                let answers = try begin(1...2, in: host)
                var heard: [UInt32]?
                host.answeringTogether {
                    answers[0]()
                    host.dispatch("click", at: host.node(10), order: .nextTurn)
                    host.afterInput { heard = AlertTests.events.map(\.node) }
                    answers[1]()
                    host.settleInput()
                }
                try check(heard == [Wire.effectNode, 10], "A follow-up ran before the input that waited, or after a later answer.")
                try check(AlertTests.events.map(\.node) == [Wire.effectNode, 10, Wire.effectNode], "An answer was lost.")
                try check(!host.turnQueue.collecting && host.turnQueue.queued.isEmpty, "A pass ended with input that waits.")
            }
        },
        Case("AnswerGroupTests.answersRespectACallback") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-button", 10, in: 0) + InputOrderTests.listen("click", at: 10))
                let answers = try begin(1...4, in: host)
                var order: [String] = []
                AlertTests.answer = { order.append($0.node == 10 ? "click" : "answer \($0.handler)"); return [] }
                // The callback of AppKit's leaves a step, and a service answers
                // before it returns.
                host.afterInput { order.append("step") }
                answers[0]()
                host.dispatch("click", at: host.node(10))
                try check(order.isEmpty, "\(order) ran before the callback returned.")
                // A callback inside a pass, with a group open.
                MainActorFIFO.shared.post { answers[1]() }
                MainActorFIFO.shared.post {
                    answers[2]()
                    host.afterInput { order.append("second step") }
                    answers[3]()
                    order.append("returned")
                }
                try MainLoop.wait { host.request(4) == nil }
                try check(order == ["step", "answer 1", "click", "answer 2", "answer 3", "returned", "second step", "answer 4"],
                          "Ran in the order \(order).")
            }
        },
        Case("AnswerGroupTests.waitingInputPassesTheMessagesOfWorkers") {
            try AlertTests.withHost { host in
                // Jobs of 1 ms that never look at the queue of turns.
                var ran = 0, waited: Int?
                for _ in 0..<60 {
                    MainActorFIFO.shared.post {
                        let start = HostClock.now()
                        while HostClock.elapsed(from: start, to: HostClock.now()) < 1_000_000 {}
                        ran += 1
                    }
                }
                host.afterInput { waited = ran }
                try MainLoop.wait { ran == 60 }
                try check(waited.map { $0 <= 8 } == true, "The input waited for \(waited ?? 60) of 60 jobs of 1 ms.")
            }
        },
        Case("AnswerGroupTests.anAnswerThatItsGroupCancelsIsRecordedSo") {
            defer {
                for reply in replies { reply.releaseBytes() }
                replies.removeAll()
            }
            try ServiceTableTests.recording(configure: {
                $0.eventCommands = { _, request, _, out in
                    MainActor.assumeIsolated {
                        guard request == 1 else { return }
                        let reply = RocList.ownedBytes([0] + ServiceTableTests.cancel(2))
                        replies.append(reply)
                        out.pointee = reply
                    }
                }
            }) { host in
                let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
                let answers = try begin(1...2, in: host), second = try require(host.request(2), "No request.")
                // The page has no room, so the second answer ends the group first.
                let entry = FileEntry(testSize: 1, name: "a.txt"), job = HandleTable()
                let boxes = try (0..<pageHandleCapacity).map { _ in try require(host.pageHandles.mint(entry, as: .file), "Could not fill the page's table.") }
                let box = try require(job.mint(entry, as: .file), "Could not hold a file.")
                let files = try require(job.send([RocBoxU64.value(of: box)]), "The file did not leave the job.")
                var outcomes: [ObserveOutcome] = []
                host.answeringTogether(limit: .max) {
                    answers[0]()
                    service.deliverWork(second, [], files) { outcomes.append($0) }
                }
                try check(outcomes == [.cancelled] && ServiceTableTests.received.map(\.id) == [1], "The cancelled answer was recorded as \(outcomes).")
                boxes.forEach { host.pageHandles.releaseUnsent($0) }
                job.releaseUnsent(box)
            }
        },
        Case("AnswerGroupTests.anAnswerWithItsReportEndsTheTurnOfASpec") {
            // Two jobs each give their last report and their answer. A pass begins no
            // other callback once it has taken its share of a frame, so one gives both.
            @MainActor func turns(inASpec: Bool) throws -> [EngineStubCall] {
                var made: [EngineStubCall] = []
                try AlertTests.withHost { host in
                    if inASpec { host.answerTurns.limit = 1 }
                    let requests = try (1...2 as ClosedRange<UInt64>).map { id in
                        host.requests.begin(id, kind: 8, handler: nil, allowsUpdates: true)
                        return try require(host.request(id), "The request is not in flight.")
                    }
                    MainActorFIFO.shared.post {
                        for request in requests {
                            host.answeringTogether(limit: .max) {
                                host.answer(request, tag: ProgressReport.tag, ProgressReport(done: 1, total: nil).body, last: false)
                                host.answer(request, tag: 0, [], last: true)
                            }
                        }
                    }
                    made = try during(host) { try MainLoop.wait { host.request(2) == nil && !host.turnQueue.collecting } }.all
                }
                return made
            }
            let one: [EngineStubCall] = [ROC_TEST_COLLECT, ROC_TEST_COLLECT, ROC_TEST_SETTLE]
            let spec = try turns(inASpec: true), app = try turns(inASpec: false)
            try check(spec == one + one, "The answers of a spec had the calls \(spec.map(\.rawValue)).")
            try check(app == [ROC_TEST_COLLECT, ROC_TEST_COLLECT] + one, "The answers of an app had the calls \(app.map(\.rawValue)).")
        },
        Case("AnswerGroupTests.storageReadsShareATurn") {
            try ServiceTableTests.recording { host in
                var batch: [UInt8] = [0]
                for id in 1...UInt64(20) {
                    var key: [UInt8] = []
                    Wire.putStr(&key, "AnswerGroupTests.missing")
                    batch += ServiceTableTests.effect(id, kind: id % 2 == 0 ? 2 : 17, body: key)
                }
                // A slow Mac needs more passes. The reads of each share its turn.
                var passes = 0, counts = true
                @MainActor func count() {
                    passes += 1
                    if counts { MainActorFIFO.shared.afterPass { count() } }
                }
                MainActorFIFO.shared.afterPass { count() }
                defer { counts = false }
                let calls = try during(host) {
                    host.apply(batch, layout: false)
                    try MainLoop.wait { host.request(20) == nil }
                }
                let settled = calls.all.count { $0 == ROC_TEST_SETTLE }
                try check(calls.all.count { $0 == ROC_TEST_COLLECT } == 20 && settled <= passes, "20 reads took \(settled) turns in \(passes) passes.")
            }
        },
    ]

    /// What the stub answered with, for as long as the host reads it.
    private static var replies: [RocList] = []

    private final class Observation: RequestObservation {
        var seen: [String] = []
        func answer(_ payload: [UInt8], last: Bool) {}
        func requestCancelled() { seen.append("cancelled") }
        func requestTornDown() { seen.append("torn down") }
        nonisolated func requestWorked(_ part: RequestWork.Part, _ work: WorkCounters) {}
        func requestDelivered(_ delivery: ServiceDelivery, payload: [UInt8]) { seen.append("delivered") }
        func requestFinished() { seen.append("finished") }
    }

    private struct Calls {
        let all: [EngineStubCall]
        func expect(_ wanted: [EngineStubCall]) throws {
            try check(all == wanted, "Expected the engine calls \(wanted.map(\.rawValue)), not \(all.map(\.rawValue)).")
        }
    }

    /// The engine calls that `body` makes.
    private static func during(_ host: Host, _ body: () throws -> Void) rethrows -> Calls {
        func calls() -> [EngineStubCall] {
            var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 4096)
            let count = roc_test_engine_calls(&calls, calls.count)
            return Array(calls.prefix(count))
        }
        let before = calls().count
        try body()
        return Calls(all: Array(calls().dropFirst(before)))
    }

    /// Requests that are in flight, each with what answers it.
    private static func begin(_ ids: ClosedRange<UInt64>, in host: Host) throws -> [@MainActor @Sendable () -> Void] {
        try ids.map { id in
            host.requests.begin(id, kind: 3, handler: nil, allowsUpdates: false)
            let request = try require(host.request(id), "The request is not in flight.")
            return { host.answer(request, tag: 0, [], last: true) }
        }
    }
}
