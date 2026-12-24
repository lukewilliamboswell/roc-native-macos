import AppKit
import EngineStub
import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

/// Replays a quit and the jobs that save with a real host, whose jobs run on
/// real workers until the trace ends them.
@MainActor
enum QuitSavesModelTests {
    static let model = "quit_saves"

    static let cases: [Case] = [
        Case("QuitSavesModelTests.aSaveHoldsAQuitUntilThePagesTurn") {
            try drive { run in
                try run.quit(after: [true])
                run.turn = .next
                try run.end(1)
                try check(!run.ended && run.waits, "The quit did not wait for the save that the page began next.")
                try run.end(2)
                try check(run.ended, "The quit did not end after the last save.")
            }
        },
        Case("QuitSavesModelTests.aSaveThatDiesHasEnded") {
            try drive { run in
                try run.quit(after: [true])
                run.guardAfter = true
                try run.end(1, dies: true)
                try check(!run.ended && !run.waits, "The page kept a change, and the quit was not given back.")
            }
        },
        Case("QuitSavesModelTests.aSaveHoldsAQuitWhileItWaitsForAPlace") {
            try drive(limit: 1) { run in
                // It has the only place of their task before the quit lets the save go first.
                run.host.apply([0] + run.start(saves: false), layout: false)
                try MainLoop.wait { run.service.work.schedule.isRunning(1) }
                try run.quit(after: [true])
                try check(run.waits, "The quit did not wait for a queued save.")
                try run.end(1)
                try check(!run.ended && run.waits, "The end of another job let the quit go.")
                try run.end(2)
                try check(run.ended, "The quit did not end after the queued save.")
            }
        },
        Case("QuitSavesModelTests.noOtherJobHoldsAQuit") {
            try drive { run in
                try run.quit(after: [false, false])
                try check(run.ended, "A job that saves nothing held the quit.")
            }
        },
        Case("QuitSavesModelTests.aCancelledSaveLetsTheQuitGo") {
            try drive { run in
                try run.quit(after: [true])
                run.host.apply([0] + ServiceTableTests.cancel(1), layout: false)
                try run.settle()
                try check(run.ended, "A cancelled save held the quit.")
            }
        },
        Case("QuitSavesModelTests.aSaveThatEndsAtOnceIsStillTheAnswer") {
            // Something keeps the answer to the quit open until the save has ended: a
            // callback that waits, or a sheet that closes.
            for (sheet, unsaved) in [(false, false), (true, false), (true, true)] {
                try drive { run in
                    let owner = try require(run.host.documentWindows.first, "The window is missing.")
                    @MainActor func hold(_ holds: Bool) {
                        if sheet { owner.focusSheetCount = holds ? 1 : 0 } else if holds { run.host.pending.begin(.posted) } else { run.host.pending.end(.posted) }
                    }
                    run.host.lifecycle.guardOn = true
                    run.handler = "Saves"
                    run.whenAsked = { hold(true) }
                    try run.quit(after: [])
                    run.guardAfter = unsaved
                    try run.end(1)
                    try check(!run.ended && run.waits, "The quit was decided while the page was being asked.")
                    hold(false)
                    run.host.settleWindowLifecycle()
                    try run.settle()
                    try check(run.ended != unsaved && !run.waits, "The guard did not decide after a quick save.")
                }
            }
        },
        Case("QuitSavesModelTests.aSheetFilledDuringTheSaveKeepsTheApp") {
            try drive { run in
                run.host.lifecycle.guardOn = true
                run.handler = "Saves"
                try run.quit(after: [])
                run.handler = ""
                run.host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 1) + AlertTests.elem("ui-text-field", 11, in: 10)
                    + WindowOwnershipModelTests.listener(11, handler: 92, type: "input"))
                run.host.dispatch("input", at: run.host.node(11), text: "Ada")
                run.guardAfter = false
                try run.end(1)
                try check(!run.ended && !run.waits, "The quit went on without what the person typed.")
            }
        },
        Case("QuitSavesModelTests.onlyTheAnswerOfThePersonIsOne") {
            // An autosave begins while the page's alert is open. It has ended, or runs, when
            // the person presses Cancel, and is no answer. A save that the press begins is.
            for (autosaves, runs, saves) in [(true, false, false), (true, true, false), (false, false, true), (true, true, true)] {
                try drive { run in
                    let owner = try require(run.host.documentWindows.first, "The window is missing.")
                    run.host.lifecycle.guardOn = true
                    run.handler = "Stays"
                    run.whenAsked = { owner.focusSheetCount = 1 }
                    try run.quit(after: [])
                    if autosaves { run.host.apply([0] + run.start(saves: true), layout: false) }
                    run.guardAfter = false
                    if autosaves, !runs { try run.end(1) }
                    try check(!run.ended && run.host.lifecycle.asking, "The quit was decided under the alert.")
                    run.whenAsked = { owner.focusSheetCount = 0 }
                    run.handler = saves ? "Saves" : "Stays"
                    run.host.send(1, 91, [])
                    try run.settle()
                    if saves {
                        for id in 1...run.asked {
                            try check(!run.ended && run.waits, "The quit did not wait for the save of the answer.")
                            run.guardAfter = false
                            try run.end(id)
                        }
                        try check(run.ended, "The quit did not end after the save of the answer.")
                    } else {
                        try check(!run.ended && !run.waits, "The quit went on although the person turned it down.")
                        if runs { try run.end(1) }
                        try check(!run.ended, "The end of the autosave ended the app.")
                    }
                }
            }
        },
        Case("QuitSavesModelTests.quitAnywayIsForOneQuit") {
            try drive { run in
                let owner = try require(run.host.documentWindows.first, "The window is missing.")
                run.host.lifecycle.guardOn = true
                try run.quit(after: [true])
                while run.alert?.isShown != true {
                    try run.timer.fire()
                    try run.settle()
                }
                // A sheet can't be asked to close, so the quit is given back.
                owner.focusSheetCount = 1
                run.alert?.close(.quitAnyway)
                try run.settle()
                try check(!run.ended && !run.waits, "The quit did not end under a sheet.")
                owner.focusSheetCount = 0
                run.host.lifecycle.guardOn = false
                try run.quit(after: [])
                try check(!run.ended && run.waits, "The next quit gave up the save too.")
                try run.end(1)
                try check(run.ended, "The quit did not end after the save.")
            }
        },
        Case("QuitSavesModelTests.aCancelledSaveThatFinishesHoldsAQuit") {
            try drive { run in
                run.host.apply([0] + run.start(saves: true, finish: true), layout: false)
                try MainLoop.wait { run.service.work.schedule.isRunning(1) }
                try run.quit(after: [])
                run.host.apply([0] + ServiceTableTests.cancel(1), layout: false)
                try run.settle()
                try check(!run.ended && run.waits, "The quit did not wait for a cancelled save that finishes.")
                quitJobs[1].store(1)
                try MainLoop.wait { run.ended }
            }
        },
    ]

    /// Drive the same host without a trace.
    private static func drive(limit: Int = 8, _ body: (Run) throws -> Void) throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try withRun { run in
            run.service.work.schedule.limit = limit
            try body(run)
        }
    }

    private final class Alert: QuitAlert {
        private(set) var notice: QuitNotice
        private var answered: (@MainActor (QuitNotice.Choice?) -> Void)?

        init(_ notice: QuitNotice, _ answered: @escaping @MainActor (QuitNotice.Choice?) -> Void) {
            self.notice = notice
            self.answered = answered
        }

        var isShown: Bool { answered != nil }
        func update(_ notice: QuitNotice) { self.notice = notice }
        func end() { close(nil) }
        func close(_ choice: QuitNotice.Choice?) {
            guard let answered else { return }
            self.answered = nil
            answered(choice)
        }
    }

    /// What the page does in its next turn: what the engine answers, and
    /// whether something is unsaved after it.
    private enum Turn { case nothing, next, quitNow, cancelQuit }

    @MainActor private final class Run {
        let host: Host, service: WorkService
        let files = InFlight(), timer = FileJobTests.Timer()
        var alert: Alert?
        var asked = 0, saving: Set<Int> = [], others: Set<Int> = []
        var ended = false
        var turn = Turn.nothing, guardAfter: Bool?, handler = ""
        /// What else the close handler does, before its batch.
        var whenAsked: () -> Void = {}
        var heard: [UInt32] = []

        init(_ host: Host) throws {
            self.host = host
            service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = 8
            service.inFlight = files
            for job in quitJobs { job.store(0) }
            host.quitWait = QuitWait(for: files, later: timer.later) { [unowned self] notice, answered in
                let alert = Alert(notice, answered)
                self.alert = alert
                return alert
            }
            host.replyToTermination = { [unowned self] in if $0 { ended = true } }
            host.terminateApplication = { [unowned self] in ended = true }
            host.apply([0, 25, 0] + AlertTests.elem("ui-window", 1, in: 0) + WindowOwnershipModelTests.listener(1, handler: 90, type: "close-request"))
        }

        var waits: Bool { !ended && (host.lifecycle.terminationPending || host.quitWait.isWaiting) }

        func quit(after jobs: [Bool]) throws {
            for saves in jobs { host.apply([0] + start(saves: saves), layout: false) }
            if host.shouldTerminate(keyWindow: nil) == .terminateNow { ended = true }
            try settle()
        }

        func end(_ id: Int, dies: Bool = false) throws {
            quitJobs[id].store(dies ? 2 : 1)
            try MainLoop.wait { heard.contains(UInt32(id)) && host.request(UInt64(id)) == nil }
            guardAfter = nil
            try settle()
        }

        func start(saves: Bool, finish: Bool = false) -> [UInt8] {
            asked += 1
            if saves { saving.insert(asked) } else { others.insert(asked) }
            var body: [UInt8] = []
            Wire.putStr(&body, "save")
            Wire.putU32(&body, 1)
            body.append(UInt8(asked))
            for _ in 0..<3 { Wire.putU32(&body, 0) }  // files, timeout, memory limit
            body += [saves ? 2 : 1, finish ? 2 : 1, 0]  // quit, cancel, no preparation
            return ServiceTableTests.effect(UInt64(asked), kind: 8, body: body)
        }

        /// What the engine answers to an event of `node`.
        func answer(node: UInt32, _ id: UInt32) -> [UInt8] {
            guard node == Wire.effectNode else {
                whenAsked()
                switch handler {
                case "Leaves": return [0] + Self.command(.quitNow)
                case "Saves": return [0] + start(saves: true)
                default: return []
                }
            }
            heard.append(id)
            saving.remove(Int(id))
            others.remove(Int(id))
            if let guardAfter { host.lifecycle.guardOn = guardAfter }
            let rest = rest()
            return rest.isEmpty ? [] : [0] + rest
        }

        private static func command(_ command: WindowLifecycle.Command) -> [UInt8] { ServiceTableTests.command(command.rawValue, body: []) }

        /// What the page does in the turn in which a job is over.
        private func rest() -> [UInt8] {
            defer { turn = .nothing }
            switch turn {
            case .nothing: return []
            case .next: return start(saves: true)
            case .quitNow: return Self.command(.quitNow)
            case .cancelQuit: return Self.command(.cancel)
            }
        }

        private struct Seen { weak var worker: WorkerThread? }
        private var workers: [Int: Seen] = [:]

        /// A stopped worker unwinds its job after the page has gone, and needs the
        /// hooks until then.
        func waitForWorkers() throws { try MainLoop.wait { workers.values.allSatisfy { $0.worker == nil } } }

        /// Let everything that was posted so far run, with what it posts.
        func settle() throws {
            defer { for (id, worker) in service.work.workers { workers[id] = Seen(worker: worker) } }
            for _ in 0..<4 {
                var ran = false
                MainActorFIFO.shared.post { MainActorHop.post { ran = true } }
                try MainLoop.wait { ran }
            }
        }

        func perform(_ step: ItfTrace.State) throws {
            func id() throws -> Int { try require(step.picks["id"]?.int, "Missing id in \(step.action).") }
            func on() throws -> Bool {
                guard case .bool(let on) = step.picks["on"] else { throw ItfProblem("Missing on in \(step.action).") }
                return on
            }
            func word(_ key: String) throws -> String {
                guard case .variant(let word, _) = step.picks[key] else { throw ItfProblem("Missing \(key) in \(step.action).") }
                return word
            }
            handler = (try? word("handler")) ?? "Leaves"
            turn = switch try? word("turn") {
            case "Next": .next
            case "QuitNow": .quitNow
            case "CancelQuit": .cancelQuit
            default: .nothing
            }
            switch step.action {
            case "init": break
            case "begin": host.apply([0] + start(saves: try on()), layout: false)
            case "setGuard": host.lifecycle.guardOn = try on()
            case "end":
                let id = try id()
                guard case .bool(let dies) = step.picks["dies"] else { throw ItfProblem("Missing dies.") }
                guardAfter = try on()
                try end(id, dies: dies)
            case "cancel":
                let id = try id()
                saving.remove(id)
                others.remove(id)
                host.lifecycle.guardOn = try on()
                host.apply([0] + ServiceTableTests.cancel(UInt64(id)) + rest(), layout: false)
            case "quit": if host.shouldTerminate(keyWindow: nil) == .terminateNow { ended = true }
            case "closeWindow":
                let window = try require(host.documentWindows.first?.window, "The window is missing.")
                host.windowDidCommitClose(window)
            case "tell":
                while alert?.isShown != true {
                    try timer.fire()
                    try settle()
                }
            case "pressCancel": alert?.close(.cancel)
            case "pressQuitAnyway": alert?.close(.quitAnyway)
            default: throw ItfProblem("Unknown action \(step.action)")
            }
            try settle()
        }

        /// What a person can see of it. The model's other state says why.
        var state: ItfValue {
            .record([
                "asked": .int(asked), "saving": .set(Set(saving.map(ItfValue.int))), "others": .set(Set(others.map(ItfValue.int))),
                "quit": .variant(ended ? "Ended" : waits ? "Waiting" : "Quiet", .tuple([])),
                "told": .bool(!ended && alert?.isShown == true), "guard": .bool(host.lifecycle.guardOn),
            ])
        }
    }

    private static func seen(_ step: ItfTrace.State) throws -> ItfValue {
        guard case .record(let variables) = step.values, case .record(var state) = variables["state"],
              case .variant(let quit, _) = state["quit"] else { throw ItfProblem("Expected a state") }
        state["quit"] = .variant(quit, .tuple([]))
        state["givenUp"] = nil
        state["window"] = nil
        return .record(state)
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try withRun { run in
            for index in trace.states.indices {
                var expected = String(describing: trace.states[index])
                do {
                    let step = try trace.state(at: index)
                    let state = try seen(step)
                    expected = state.description
                    try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                                   expected: expected, observed: run.state, stopped: true).description))
                    try run.perform(step)
                    guard run.state == state else { throw ItfProblem("State differs after \(step.action) \(step.picks)") }
                } catch {
                    throw ReplayFailure(model: model, trace: file.path, step: index,
                                        problem: String(describing: error), expected: expected, observed: run.state)
                }
            }
        }
        return trace.states.count - 1
    }

    private static func withRun(_ body: (Run) throws -> Void) throws {
        var current: Run?
        defer {
            for reply in replies { reply.releaseBytes() }
            replies.removeAll()
        }
        try ServiceTableTests.recording(configure: {
            $0.workCall = savingJob
            $0.eventCommands = { node, id, _, out in
                MainActor.assumeIsolated {
                    guard let batch = QuitSavesModelTests.page?.answer(node: node, id), !batch.isEmpty else { return }
                    let reply = RocList.ownedBytes(batch)
                    QuitSavesModelTests.replies.append(reply)
                    out.pointee = reply
                }
            }
        }) { host in
            let run = try Run(host)
            current = run
            page = run
            defer { page = nil }
            try body(run)
        }
        try current?.waitForWorkers()
    }

    private static weak var page: Run?
    private static var replies: [RocList] = []
}

/// How each job ends: 0 while it runs, 1 with an answer and 2 with a fault.
private let quitJobs = (0..<8).map { _ in JobEnd() }

private final class JobEnd: Sendable {
    private let end = Atomic<Int>(0)
    func store(_ value: Int) { end.store(value, ordering: .releasing) }
    var value: Int { end.load(ordering: .acquiring) }
}

/// A stop unwinds this from `roc_alloc`, so it holds nothing of Swift's.
private func savingJob(_ bytes: RocList, _ handles: RocList) -> RocList {
    let index = Int(bytes.elements!.load(fromByteOffset: bytes.length - 1, as: UInt8.self))
    bytes.releaseBytes()
    while true {
        let end = quitJobs[index].value
        if end == 1 { return .ownedBytes([0, 0, 0, 0]) }
        if end == 2 { WorkerContext.job("test").fault(.contract, "contract: a test") }
        rocDealloc(roc_alloc(16, 8), 8)
        usleep(100)
    }
}
