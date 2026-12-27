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
                try run.end(1, .dies)
                try check(!run.ended && run.tells, "The person was not told of a save that died.")
                run.alert?.close(.quitAnyway)
                try run.settle()
                try check(!run.ended && !run.waits, "The page kept a change, and the quit was not given back.")
            }
        },
        Case("QuitSavesModelTests.aSaveThatFailsIsTold") {
            // The app has no guard. A window is open, or the last one has closed.
            for how in [End.dies, .fails] {
                for closed in [false, true] {
                    try drive { run in
                        if closed {
                            run.host.apply([0] + run.start(saves: true), layout: false)
                            run.host.windowDidCommitClose(try require(run.host.documentWindows.first?.window, "The window is missing."))
                            try run.settle()
                        } else {
                            try run.quit(after: [true])
                        }
                        try run.end(1, how)
                        try check(!run.ended && run.alert?.isShown == true, "The app ended without a word about a save that \(how).")
                        try check(run.alert?.notice.title == "Your changes could not be saved." && run.alert?.notice.buttons == (closed ? [.ok] : [.stay, .quitAnyway]),
                                  "The person was told \(String(describing: run.alert?.notice)).")
                        run.alert?.close(closed ? .ok : .quitAnyway)
                        try run.settle()
                        try check(run.ended, "The app did not end after the answer.")
                    }
                }
            }
        },
        Case("QuitSavesModelTests.aFailureThatThePageAnswersIsNotTold") {
            for answer in [Turn.again(1), .cancelQuit] {
                try drive { run in
                    try run.quit(after: [true])
                    run.turn = answer
                    try run.end(1, .fails)
                    try check(!run.ended && !run.tells, "\(answer): the app ended, or the person was told: \(String(describing: run.alert?.notice)).")
                    guard case .again = answer else { return try check(!run.waits, "\(answer): the quit goes on.") }
                    try check(run.waits, "The quit did not wait for the same save.")
                    try run.end(2)
                    try check(run.ended && run.alert == nil, "The quit did not end after the save that went well.")
                }
            }
        },
        // The page asks for a save again, and cancels the quit when another job ends or is
        // cancelled. That save then fails while no quit is on, or in the next one.
        Case("QuitSavesModelTests.aCancelledQuitLeavesTheSaveThatWasAskedAgainToThePage") {
            for (quitsAgain, cancels) in [(false, false), (true, false), (false, true), (true, true)] {
                try drive { run in
                    try run.quit(after: [true, false, false])
                    run.turn = .again(1)
                    try run.end(1, .fails)
                    try check(run.waits && run.alert == nil, "The quit did not wait for the same save, or the person was told of the first.")
                    run.turn = .cancelQuit
                    if cancels { try run.cancel(3) } else { try run.end(3, .dies) }
                    try check(!run.ended && !run.waits && run.alert == nil && run.saving == [4], "The quit was not given back in silence.")
                    if quitsAgain {
                        try run.quit(after: [])
                        try check(!run.ended && run.waits && run.alert == nil, "The next quit did not wait for the save.")
                    }
                    try run.end(4, .fails)
                    try check(run.heard.last == 4 && !run.ended && run.tells == quitsAgain && run.waits == quitsAgain,
                              "Quits again \(quitsAgain), cancels \(cancels): the person was told \(String(describing: run.alert?.notice)).")
                }
            }
        },
        // Save 1 fails and the page asks for it again. Then it cancels that one, and maybe the quit
        // with it, in either order. Its failure is told once, unless the page took it over.
        Case("QuitSavesModelTests.aCancelledSaveThatFailedIsToldOnceOrTakenOver") {
            for (turn, comesFirst) in [(Turn.cancelQuit, false), (.cancelQuit, true), (.nothing, false), (.next, false)] {
                try drive { run in
                    try run.quit(after: [true, true])
                    run.turn = .again(1)
                    try run.end(1, .fails)
                    try run.end(2, .fails)
                    try check(run.tells, "The person was not told of the second save.")
                    run.turn = turn
                    try run.cancel(3, last: comesFirst)
                    try check(run.tells, "\(turn), first \(comesFirst): the second save is told no more.")
                    if case .cancelQuit = turn {
                        run.alert?.close(.ok)
                        try run.settle()
                        return try check(!run.ended && !run.waits, "First \(comesFirst): the person was told of the save that the page took over.")
                    }
                    run.alert?.close(.quitAnyway)
                    try run.settle()
                    try check(!run.ended && run.tells, "\(turn): nobody was told of the cancelled save.")
                    run.alert?.close(.quitAnyway)
                    try run.settle()
                    guard case .next = turn else { return try check(run.ended, "The person was told of the cancelled save twice.") }
                    try check(!run.ended && run.waits && !run.tells, "The quit did not wait for the save that began in the same batch.")
                    try run.end(4)
                    try check(run.ended, "The quit did not end after the last save.")
                }
            }
        },
        Case("QuitSavesModelTests.aCancelledSaveIsHeardInTheNextPass") {
            try drive { run in
                try run.quit(after: [true])
                run.turn = .again(1)
                try run.end(1, .fails)
                run.host.apply([0] + ServiceTableTests.cancel(2), layout: false)
                try run.settle(passes: 1)
                try check(run.tells, "The quit waited longer than the batch that cancelled the save.")
            }
        },
        Case("QuitSavesModelTests.thePagesOwnAlertTellsNobody") {
            // It opens while nothing else is up, or behind the host's alert for another save.
            for behind in [false, true] {
                try drive { run in
                    try run.quit(after: [true, true])
                    if behind { try run.end(1, .fails) } else { try run.end(1) }
                    run.turn = .shows
                    try run.end(2, .fails)
                    if behind {
                        try check(run.tells, "The first failure was not told.")
                        run.alert?.close(.quitAnyway)
                        try run.settle()
                    }
                    try check(!run.ended && run.tells, "Behind \(behind): nobody was told of the second failure.")
                }
            }
        },
        Case("QuitSavesModelTests.aQuitIsGivenBackAfterWhatFailedIsTold") {
            // The page's question is up when a save fails, and then the page cancels the quit.
            try drive { run in
                run.host.lifecycle.guardOn = true
                run.handler = "Asks"
                try run.quit(after: [])
                run.host.apply([0] + run.start(saves: true), layout: false)
                try run.end(1, .fails)
                try check(run.host.lifecycle.asking && !run.tells, "The host spoke while the page asked.")
                run.turn = .cancelQuit
                run.closeAlert()
                try run.settle()
                try check(run.waits && run.alert?.notice.buttons == [.ok], "The quit was given back without a word.")
                run.alert?.close(.ok)
                try run.settle()
                try check(!run.ended && !run.waits, "The app did not stay open.")
                // The next quit has nothing to say.
                run.handler = "Leaves"
                try run.quit(after: [])
                try check(run.ended, "The next quit told of a failure of this one.")
            }
        },
        Case("QuitSavesModelTests.aPageWithoutAWindowKeepsNoApp") {
            // The page takes its only window away before a save fails, or in the turn that hears of it,
            // where it also cancels the quit.
            for before in [true, false] {
                try drive { run in
                    if before {
                        run.host.apply([0] + run.start(saves: true), layout: false)
                        run.host.timed { [0] + AlertTests.remove(1) }
                        try run.settle()
                        try check(!run.ended && run.waits, "The app did not wait for the save.")
                    } else {
                        try run.quit(after: [true])
                    }
                    run.turn = before ? .cancelQuit : .closesAndCancels
                    try run.end(1, .fails)
                    try check(!run.ended && run.tells, "Closed before \(before): the app ended without a word.")
                    while !run.ended, let alert = run.alert, alert.isShown {
                        alert.close(alert.notice.buttons == [.ok] ? .ok : .quitAnyway)
                        try run.settle()
                    }
                    try check(run.ended, "Closed before \(before): the app stayed without a window.")
                }
            }
        },
        Case("QuitSavesModelTests.aSaveThatIsRefusedHasFailed") {
            try drive { run in
                run.host.lifecycle.guardOn = true
                run.handler = "Refused"
                // No job takes a database twice.
                let box = try require(run.host.pageHandles.mint(Moving(), as: .database), "No room for a handle.")
                defer { run.host.pageHandles.releaseUnsent(box) }
                run.refused = [RocBoxU64.value(of: box), RocBoxU64.value(of: box)]
                try run.quit(after: [])
                try MainLoop.wait { run.tells }
                try check(!run.ended, "The person was not told of a save that no worker took.")
            }
        },
        Case("QuitSavesModelTests.aSaveThatWasNotSentHasFailed") {
            try drive { run in
                run.host.lifecycle.guardOn = true
                run.handler = "Unsent"
                try run.quit(after: [])
                try MainLoop.wait { run.tells }
                try check(!run.ended && run.heard == [1], "The app ended \(run.ended), and the page heard \(run.heard).")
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
        Case("QuitSavesModelTests.anAnswerCoversOnlyWhatWasThere") {
            // The person lets the changes go, and something comes before the app has ended.
            enum After: CaseIterable { case nothing, inputBehindThePress, inputDuringASave, markedDuringASave, cancelDuringASave }
            for after in After.allCases {
                try drive { run in
                    try run.askAboutChanges()
                    run.hears = { id in
                        guard id == 91 else { return [] }
                        switch after {
                        // The turn takes the page's alert away, and with it the button.
                        case .nothing: return AlertTests.remove(70) + Run.command(.continueQuit)
                        case .inputBehindThePress:
                            var event = QueuedEvent(node: 1, handler: 92, payload: [])
                            event.isAction = true
                            run.host.turnQueue.enqueue(event)
                            return Run.command(.continueQuit)
                        case .inputDuringASave, .cancelDuringASave: return run.start(saves: true) + Run.command(.continueQuit)
                        case .markedDuringASave: return AlertTests.attr("edited", "false", at: 1) + run.start(saves: true) + Run.command(.continueQuit)
                        }
                    }
                    run.host.apply([0] + AlertTests.elem("ui-text", 70, in: 1))
                    run.host.send(70, 91, [])
                    try run.settle()
                    switch after {
                    case .nothing, .inputBehindThePress: break
                    case .inputDuringASave: run.host.send(1, 92, [])
                    case .markedDuringASave: run.host.apply([0] + AlertTests.attr("edited", "true", at: 1))
                    case .cancelDuringASave: run.host.apply([0] + Run.command(.cancel))
                    }
                    if run.asked > 0 { try run.end(1) }
                    switch after {
                    case .nothing: try check(run.ended && run.questions == 1, "The answer did not count.")
                    case .cancelDuringASave: try check(!run.ended && !run.waits && run.questions == 1, "The app did not stay after a cancel.")
                    default: try check(!run.ended && run.questions == 2, "\(after): the app asked \(run.questions) times, and ended: \(run.ended).")
                    }
                }
            }
        },
        Case("QuitSavesModelTests.aCancelEndsTheAnswers") {
            // Without a quit, the person lets the changes go, and the page then cancels. Its turn
            // is ready when the wait for a file ends, so nothing holds the quit any more.
            try drive { run in
                run.host.apply([0] + AlertTests.attr("edited", "true", at: 1))
                var file: UInt64?
                run.hears = { id in
                    guard id == 91 || id == 92 else { return [] }
                    if id == 91 { file = run.files.begin(.saved("a.csv")) }
                    return Run.command(id == 91 ? .continueQuit : .cancel)
                }
                run.host.send(1, 91, [])
                try run.settle()
                try check(run.host.quitWait.isWaiting && !run.host.lifecycle.terminationPending, "The answer did not wait for the file.")
                // An answer that the page gets, so nobody did anything in the window.
                run.host.turnQueue.enqueue(QueuedEvent(node: 1, handler: 92, payload: []))
                run.files.end(try require(file, "No file was written."), .done)
                try run.settle()
                try check(!run.ended && !run.host.quitWait.isWaiting, "The app did not stay after the cancel.")
                try run.quit(after: [])
                try check(!run.ended && run.questions == 1, "The next quit asked \(run.questions) times, and ended: \(run.ended).")
            }
        },
        Case("QuitSavesModelTests.aLaterCommandAnswersNothing") {
            // The page saves by itself when it is asked, and goes on when the save has ended.
            for (saves, types) in [(true, false), (false, true), (false, false)] {
                try drive { run in
                    run.host.apply([0] + AlertTests.attr("edited", "true", at: 1))
                    run.hears = { $0 == 90 && run.asked == 0 ? run.start(saves: true) : [] }
                    try run.quit(after: [])
                    if types { run.host.send(1, 92, []) }
                    if saves { run.host.apply([0] + AlertTests.attr("edited", "false", at: 1)) }
                    run.turn = .quitNow
                    try run.end(1)
                    try check(run.ended == saves, "Saved \(saves): the app ended: \(run.ended).")
                    // Nobody did anything since the question, so to ask it again could go on for ever.
                    try check(run.questions == (types ? 2 : 1) && (saves || types || !run.waits), "Typed \(types): the app asked \(run.questions) times.")
                }
            }
        },
        Case("QuitSavesModelTests.quitAnywayAnswersForWhatItNames") {
            // While a save runs, another one fails, or a file that the alert names instead.
            for (types, unrelated) in [(false, false), (true, false), (false, true)] {
                try drive { run in
                    try run.askAboutChanges()
                    var file: UInt64?
                    run.hears = {
                        guard $0 == 91 else { return [] }
                        if !unrelated { return run.start(saves: true) + run.start(saves: true) }
                        file = run.files.begin(.saved("a.csv"))
                        return run.start(saves: true)
                    }
                    run.host.send(1, 91, [])
                    try run.settle()
                    if let file { run.files.end(file, .failed(5)) } else { try run.end(1, .fails) }
                    try MainLoop.wait { run.alert?.isShown == true }
                    run.alert?.close(.quitAnyway)
                    try run.settle()
                    if types { run.host.send(1, 92, []) }
                    if !run.ended { try run.end(unrelated ? 1 : 2) }
                    try check(run.ended == !(types || unrelated) && run.questions == (types || unrelated ? 2 : 1),
                              "Typed \(types), unrelated \(unrelated): the app asked \(run.questions) times, and ended: \(run.ended).")
                }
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
        registerWorkers()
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
    private enum Turn { case nothing, next, again(Int), shows, quitNow, cancelQuit, closesAndCancels }

    @MainActor private final class Run {
        let host: Host, service: WorkService
        let files = InFlight(), timer = FileJobTests.Timer()
        var alert: Alert?
        var asked = 0, saving: Set<Int> = [], others: Set<Int> = []
        /// The file that a job stores, by the job.
        private var stores: [Int: UInt64] = [:]
        var ended = false
        var turn = Turn.nothing, guardAfter: Bool?, handler = ""
        /// What else the close handler does, before its batch.
        var whenAsked: () -> Void = {}
        /// What the page does at an event of a person, by its handler. The number counts the
        /// requests to close.
        var hears: ((UInt32) -> [UInt8])?
        var questions = 0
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
            host.follow(host.quitWait)
            host.replyToTermination = { [unowned self] in if $0 { ended = true } }
            host.terminateApplication = { [unowned self] in ended = true }
            host.apply([0, 25, 0] + AlertTests.elem("ui-window", 1, in: 0) + WindowOwnershipModelTests.listener(1, handler: 90, type: "close-request"))
        }

        /// The host's alert is up, for a save that failed.
        var tells: Bool { !ended && alert?.isShown == true && alert?.notice.title.contains("could not be saved") == true }
        /// The handles of a save that the host refuses.
        var refused: [UInt64] = []
        /// The page's question is up, or its alert for a failure.
        var asks = false, shows = false
        /// Requests that ask for the job of an earlier one, by its number.
        private var same: [Int: Int] = [:]
        var waits: Bool { !ended && (host.lifecycle.terminationPending || host.quitWait.isWaiting) }

        /// A quit asks about a window with changes, and the page's question is up.
        func askAboutChanges() throws {
            let owner = try require(host.documentWindows.first, "The window is missing.")
            host.apply([0] + AlertTests.attr("edited", "true", at: 1))
            whenAsked = { owner.focusSheetCount = 1 }
            hears = { _ in [] }
            try quit(after: [])
            try check(questions == 1 && host.lifecycle.asking, "The window was not asked.")
            whenAsked = { owner.focusSheetCount = 0 }
        }

        func quit(after jobs: [Bool]) throws {
            for saves in jobs { host.apply([0] + start(saves: saves), layout: false) }
            if host.shouldTerminate(keyWindow: nil) == .terminateNow { ended = true }
            try settle()
        }

        func end(_ id: Int, _ how: End = .saves) throws {
            quitJobs[same[id] ?? id].store(how.rawValue)
            try MainLoop.wait { heard.contains(UInt32(id)) && host.request(UInt64(id)) == nil }
            guardAfter = nil
            try settle()
        }

        /// The page cancels a job in a turn for something else, before or after the rest of its batch.
        func cancel(_ id: Int, last: Bool = false) throws {
            saving.remove(id)
            others.remove(id)
            let cancel = ServiceTableTests.cancel(UInt64(id)), rest = rest()
            host.apply([0] + (last ? rest + cancel : cancel + rest), layout: false)
            try settle()
        }

        func start(saves: Bool, finish: Bool = false, again job: Int? = nil, handles: [UInt64] = [], unsent: Bool = false) -> [UInt8] {
            asked += 1
            if saves { saving.insert(asked) } else { others.insert(asked) }
            var body: [UInt8] = []
            Wire.putStr(&body, "save")
            same[asked] = job.map { same[$0] ?? $0 }
            Wire.putU32(&body, unsent ? 0 : 1)
            if !unsent { body.append(UInt8(same[asked] ?? asked)) }
            for count in [handles.count, 0, 0] { Wire.putU32(&body, UInt32(count)) }  // handles, timeout, memory limit
            body += [saves ? 2 : 1, finish ? 2 : 1] + (unsent ? [3, 1] : [0])  // quit, cancel, why it was not sent
            return ServiceTableTests.effect(UInt64(asked), kind: 8, handles: handles, body: body)
        }

        /// What the engine answers to an event of `node`.
        func answer(node: UInt32, _ id: UInt32) -> [UInt8] {
            guard node == Wire.effectNode else {
                whenAsked()
                if id == 90 { questions += 1 }
                if let hears {
                    let batch = hears(id)
                    return batch.isEmpty ? [] : [0] + batch
                }
                switch handler {
                case "Leaves": return [0] + Self.command(.continueQuit)
                case "Saves": return [0] + start(saves: true)
                case "Asks": return [0] + showAlert()
                case "Unsent": return [0] + start(saves: true, unsent: true)
                case "Refused": return [0] + start(saves: true, handles: refused)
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

        static func command(_ command: WindowLifecycle.Command) -> [UInt8] { ServiceTableTests.command(command.rawValue, body: []) }

        func showAlert() -> [UInt8] {
            asks = true
            return AlertTests.alert("Save again?", id: 50, in: 1)
        }

        /// The page takes its alert away, and does what `turn` says.
        func closeAlert() {
            asks = false
            host.timed { [0] + AlertTests.remove(50) + rest() }
        }

        /// What the page does in the turn in which a job is over.
        private func rest() -> [UInt8] {
            defer { turn = .nothing }
            switch turn {
            case .nothing: return []
            case .next: return start(saves: true)
            case .again(let id):
                quitJobs[same[id] ?? id].store(0)
                return start(saves: true, again: id)
            case .shows:
                shows = true
                return AlertTests.alert("It is not saved.", id: 60, in: 1)
            case .quitNow: return Self.command(.continueQuit)
            case .cancelQuit: return Self.command(.cancel)
            case .closesAndCancels: return AlertTests.remove(1) + Self.command(.cancel)
            }
        }

        private struct Seen { weak var worker: WorkerThread? }
        private var workers: [Int: Seen] = [:]

        /// A stopped worker unwinds its job after the page has gone, and looks at how
        /// the job shall end until then.
        func waitForWorkers() throws { try MainLoop.wait { workers.values.allSatisfy { $0.worker == nil } } }

        /// Let everything that was posted so far run, with what it posts.
        func settle(passes: Int = 4) throws {
            defer { for (id, worker) in service.work.workers { workers[id] = Seen(worker: worker) } }
            for _ in 0..<passes {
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
            case "Again": .again(try id())
            case "Shows": .shows
            case "QuitNow": .quitNow
            case "CancelQuit": .cancelQuit
            default: .nothing
            }
            switch step.action {
            case "init": break
            case "begin": host.apply([0] + start(saves: try on()), layout: false)
            case "storeBegins": stores[try id()] = files.begin(.storedByJob(saves: true))
            case "storeFails": files.end(try require(stores.removeValue(forKey: try id()), "No store in \(step.action)."), .failed(5))
            case "hide":
                let hidden = try on()
                host.timed { [0] + AlertTests.attr("visibility", hidden ? "hidden" : "visible", at: 1) }
            case "answer":
                host.lifecycle.guardOn = try on()
                closeAlert()
            case "setGuard": host.lifecycle.guardOn = try on()
            case "end":
                let id = try id()
                guard case .bool(let dies) = step.picks["dies"] else { throw ItfProblem("Missing dies.") }
                guardAfter = try on()
                try end(id, dies ? .dies : .saves)
            case "cancel":
                host.lifecycle.guardOn = try on()
                try cancel(id())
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
            case "pressQuitAnyway": alert?.close(alert?.notice.buttons == [.ok] ? .ok : .quitAnyway)
            default: throw ItfProblem("Unknown action \(step.action)")
            }
            try settle()
            // Only a question of the quit stays up in the model.
            if shows, !ended {
                shows = false
                host.timed { [0] + AlertTests.remove(60) }
                try settle()
            }
            if asks, !ended, !host.lifecycle.asking {
                turn = .nothing
                closeAlert()
                try settle()
            }
        }

        /// What a person can see of it. The model's other state says why.
        var state: ItfValue {
            .record([
                "asked": .int(asked), "saving": .set(Set(saving.map(ItfValue.int))), "others": .set(Set(others.map(ItfValue.int))),
                "stores": .set(Set(stores.keys.map(ItfValue.int))),
                "quit": .variant(ended ? "Ended" : waits ? "Waiting" : "Quiet", .tuple([])),
                "told": .bool(!ended && alert?.isShown == true && !tells), "tells": .bool(tells), "guard": .bool(host.lifecycle.guardOn),
            ])
        }
    }

    private static func seen(_ step: ItfTrace.State) throws -> ItfValue {
        guard case .record(let variables) = step.values, case .record(var state) = variables["state"],
              case .variant(let quit, _) = state["quit"] else { throw ItfProblem("Expected a state") }
        state["quit"] = .variant(quit, .tuple([]))
        guard case .set(let telling) = state["telling"] else { throw ItfProblem("Expected what is told") }
        state["tells"] = .bool(!telling.isEmpty)
        for name in ["givenUp", "again", "untold", "telling", "onlyOK", "unheard", "answered", "window", "hidden"] { state[name] = nil }
        return .record(state)
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        registerWorkers()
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

/// How a job ends. It is 0 while it runs. With `fails` its answer is an `Err`.
private enum End: Int { case saves = 1, dies, fails }

private let quitJobs = (0..<8).map { _ in JobEnd() }

private final class JobEnd: Sendable {
    private let end = Atomic<Int>(0)
    func store(_ value: Int) { end.store(value, ordering: .releasing) }
    var value: Int { end.load(ordering: .acquiring) }
}

private final class Moving: ExclusiveResource {
    func close() {}
}

/// A stop unwinds this from `roc_alloc`, so it holds nothing of Swift's.
private func savingJob(_ bytes: RocList, _ handles: RocList) -> RocList {
    let index = Int(bytes.elements!.load(fromByteOffset: bytes.length - 1, as: UInt8.self))
    bytes.releaseBytes()
    while true {
        let end = quitJobs[index].value
        if end == End.saves.rawValue || end == End.fails.rawValue { return .ownedBytes([0, 0, 0, 0, end == End.fails.rawValue ? 1 : 0]) }
        if end == End.dies.rawValue { WorkerContext.job("test").fault(.contract, "contract: a test") }
        rocDealloc(roc_alloc(16, 8), 8)
        usleep(100)
    }
}
