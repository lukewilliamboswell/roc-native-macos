import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// What a person is told, and what becomes of the quit, while files are written.
@MainActor
enum QuitWaitTests {
    private final class Alert: QuitAlert {
        private(set) var notice: QuitNotice
        private var answered: (@MainActor (QuitNotice.Choice?) -> Void)?

        init(_ notice: QuitNotice, _ answered: @escaping @MainActor (QuitNotice.Choice?) -> Void) {
            self.notice = notice
            self.answered = answered
        }

        var isShown: Bool { answered != nil }
        var closesLate = false
        func update(_ notice: QuitNotice) { self.notice = notice }
        func end() { if !closesLate { close(nil) } }
        /// Does nothing without such a button.
        func press(_ choice: QuitNotice.Choice) { if notice.buttons.contains(choice) { close(choice) } }

        func close(_ choice: QuitNotice.Choice?) {
            guard let answered else { return }
            self.answered = nil
            answered(choice)
        }
    }

    @MainActor private final class Pressed: NSObject {
        private(set) var titles: [String] = []
        @objc func press(_ button: NSButton) { titles.append(button.title) }
    }

    @MainActor private final class Quit {
        let files = InFlight(), timer = FileJobTests.Timer(), calls = FileJobTests.Timer()
        var alerts: [Alert] = []
        var ends: [Bool] = []
        /// Whether an alert waits for the test to close it.
        var closesLate = false
        lazy var wait = QuitWait(for: files, later: timer.later, callsLate: calls.later) { [unowned self] notice, answered in
            alerts.append(Alert(notice, answered))
            alerts.last?.closesLate = closesLate
            return alerts.last!
        }

        var shown: QuitNotice? { alerts.last.flatMap { $0.isShown ? $0.notice : nil } }
        func begin(canStay: Bool = true) -> Bool { wait.begin(canStay: canStay) { [unowned self] in ends.append($0) } }

        /// Let `count` looks pass.
        func pass(_ count: Int) throws {
            for _ in 0..<count {
                try timer.fire()
                try settle()
            }
        }

        /// Run what was sent to the main thread so far.
        func settle() throws {
            var ran = false
            MainActorFIFO.shared.post { MainActorHop.post { ran = true } }
            try MainLoop.wait { ran }
        }
    }

    static let cases: [Case] = [
        Case("QuitWaitTests.aCallToTheSystemHoldsOnlyTheCertainEnd") {
            // It ends by itself, it never ends, or a file is still written when the time is over.
            for (ends, file) in [(true, false), (false, false), (false, true)] {
                let quit = Quit()
                let old = quit.files.beginCall(), wait = quit.wait
                try check(!quit.begin(), "A quit that can be taken back waited for a call.")
                let saved = file ? quit.files.begin(.saved("a.txt")) : nil
                var left = 0
                try check(wait.finish { left += 1 }, "The end did not wait for a call that began before.")
                try quit.pass(3)
                try check(left == 0 && (quit.shown != nil) == file, "The person was told of a call, or the app has ended.")
                if ends { quit.files.end(old) } else { try quit.calls.fire() }
                try quit.settle()
                try check(left == (file ? 0 : 1), "The end did not follow the call, or a file was lost.")
                if let saved {
                    quit.files.end(old)
                    try quit.settle()
                    try check(left == 0, "A call that was given up counted for a file.")
                    quit.files.end(saved)
                }
                quit.files.end(old)
                try quit.settle()
                try check(left == 1, "The app ended \(left) times.")
            }
        },
        Case("QuitWaitTests.aShortWriteIsNotMentioned") {
            let quit = Quit()
            try check(!quit.begin(), "A quit waited for nothing.")
            let write = quit.files.begin(.saved("a.csv"))
            try check(quit.begin(), "A quit did not wait for a file.")
            try quit.pass(1)
            quit.files.end(write)
            try quit.settle()
            try check(quit.ends == [true] && quit.alerts.isEmpty, "A quick save was mentioned, or did not end the wait.")
        },
        Case("QuitWaitTests.aLongWriteIsShownUntilItEnds") {
            let quit = Quit(), job = FileJob()
            let write = quit.files.begin(.saved("a.csv"), job)
            _ = quit.begin()
            try quit.pass(2)
            try check(quit.shown?.title == "“a.csv” is still being saved." && quit.shown?.buttons == [.quitAnyway, .cancel],
                      "A long save was not shown. \(String(describing: quit.shown))")
            // It is slow and still moves.
            for _ in 0..<40 {
                _ = job.next()
                try quit.pass(1)
            }
            try check(quit.shown?.detail.contains("half a minute") == false && quit.alerts.count == 1, "A save that moves was given up.")
            try quit.pass(30)
            try check(quit.shown?.detail.contains("half a minute") == true && quit.ends.isEmpty,
                      "A disk that does not respond was not mentioned, or ended the app.")
            quit.files.end(write)
            try quit.settle()
            try check(quit.shown == nil && quit.ends == [true], "The alert outlived the save.")
        },
        Case("QuitWaitTests.aQuitGoesOnWaitingForTheNextSave") {
            let quit = Quit()
            let first = quit.files.begin(.saving), file = quit.files.begin(.saved("a.csv"))
            _ = quit.begin()
            try quit.pass(2)
            try check(quit.shown?.title == "“a.csv” and other changes are still being saved.", "The changes were not mentioned: \(String(describing: quit.shown))")
            quit.files.end(file)
            // The page begins the next save in its turn for the last one.
            let next = quit.files.begin(.saving)
            quit.files.end(first)
            try quit.settle()
            try quit.pass(1)
            try check(quit.shown?.title == "Your changes are still being saved." && quit.alerts.count == 1 && quit.ends.isEmpty,
                      "The quit did not go on waiting: \(String(describing: quit.shown))")
            // Every save so far is given up.
            quit.alerts.last?.press(.quitAnyway)
            try quit.settle()
            try check(quit.ends == [true] && !quit.wait.hasSaves, "The person could not quit.")
            quit.files.end(next)
        },
        Case("QuitWaitTests.thePersonDecides") {
            let quit = Quit()
            let stuck = quit.files.begin(.stored)
            _ = quit.begin()
            try quit.pass(2)
            quit.alerts[0].press(.cancel)
            try check(quit.ends == [false], "Cancel did not keep the app open.")
            // The next quit asks again.
            _ = quit.begin()
            try quit.pass(3)
            quit.alerts[1].press(.quitAnyway)
            try check(quit.ends == [false, true], "The app did not quit although the person said so.")
            try check(!quit.begin(), "The same quit waited again for a file that was given up.")
            let next = quit.files.begin(.saved("b.csv"))
            try check(quit.begin(), "A quit did not wait for a file of its last turn.")
            quit.files.end(next)
            quit.files.end(stuck)
            try quit.settle()
            try check(quit.ends == [false, true, true] && quit.shown == nil, "The last file did not end the wait.")
        },
        Case("QuitWaitTests.aFailedSaveAsksBeforeTheAppQuits") {
            let quit = Quit()
            let write = quit.files.begin(.saved("a.csv"))
            let other = quit.files.begin(.saved("b.csv"))
            _ = quit.begin()
            try quit.pass(2)
            try check(quit.shown?.title == "2 files are still being saved.", "Two files were not counted.")
            quit.files.end(write, .failed(5))
            try quit.settle()
            try check(quit.ends.isEmpty && quit.shown?.title == "“a.csv” could not be saved." && quit.shown?.detail.hasPrefix("The disk is full.") == true,
                      "The app quit without the file, or did not say so.")
            try check(quit.shown?.buttons == [.stay, .quitAnyway], "Return did not keep the app open, or nothing let it quit.")
            // Without that file, the quit still waits for the other.
            quit.alerts.last?.press(.quitAnyway)
            try check(quit.ends.isEmpty, "The app quit while another file was being saved.")
            quit.files.end(other, .failed(9))
            try quit.settle()
            try check(quit.shown?.title == "“b.csv” could not be saved.", "The second failure was not told by itself.")
            quit.alerts.last?.press(.stay)
            try check(quit.ends == [false], "Staying quit the app.")
        },
        Case("QuitWaitTests.aFailedPrintAsksBeforeTheAppQuits") {
            let quit = Quit()
            let write = quit.files.begin(.saved("a.csv")), print = quit.files.begin(.printing("Card"))
            _ = quit.begin()
            quit.files.end(print, .failed(2))
            try quit.settle()
            try check(quit.shown?.title == "“Card” could not be printed." && quit.shown?.buttons == [.stay, .quitAnyway],
                      "The app quit without the print, or did not say so: \(String(describing: quit.shown)).")
            quit.files.end(write, .failed(5))
            quit.alerts.last?.press(.stay)
            try check(quit.ends == [false], "Staying quit the app.")
            let both = QuitNotice.failed([.init(name: "a.csv", reason: 5), .init(name: "Card", reason: 2, what: .print)], canStay: true)
            try check(both.title == "“a.csv” could not be saved, and “Card” could not be printed." && both.detail.hasPrefix("The disk is full."),
                      "A file and a print were not told apart: \(both).")
        },
        Case("QuitWaitTests.anAppWhoseEveryStoreFailsCanQuit") {
            try AlertTests.withHost { host in
                let quit = Quit()
                host.quitWait = quit.wait
                // The page stores once more and then quits, as an app that keeps its work does.
                for choice in [QuitNotice.Choice.stay, .quitAnyway] {
                    let store = quit.files.begin(.stored)
                    host.lifecycleCommands.append(.continueQuit)
                    host.settleWindowLifecycle()
                    quit.files.end(store, .failed(5))
                    try MainLoop.wait { quit.shown != nil }
                    try check(host.canTurn(), "The app quit without a word about the file.")
                    quit.alerts.last?.press(choice)
                    try check(host.canTurn() == (choice == .stay), "The person could not decide whether the app quits.")
                }
            }
        },
        Case("QuitWaitTests.aFailureJustBeforeTheQuitIsTold") {
            let quit = Quit()
            _ = quit.wait
            quit.files.end(quit.files.begin(.saved("a.csv")), .failed(5))
            try check(quit.begin(), "A quit did not hear of a failure that was on its way.")
            try quit.settle()
            try check(quit.shown?.title == "“a.csv” could not be saved.", "A failure just before the quit was not told.")
        },
        Case("QuitWaitTests.aQuitTakenBackAtTheLastMomentStaysBack") {
            let quit = Quit()
            quit.closesLate = true
            let write = quit.files.begin(.saved("a.csv"))
            _ = quit.begin()
            try quit.pass(2)
            quit.files.end(write)
            try quit.settle()
            try check(quit.shown != nil && quit.ends.isEmpty, "The alert closed at once.")
            try check(quit.wait.cancel(), "The quit could not be taken back.")
            quit.alerts[0].close(nil)
            try check(quit.ends.isEmpty, "A quit that was taken back ended the app.")
        },
        Case("QuitWaitTests.aFailureWhileTheAlertClosesIsTold") {
            let quit = Quit()
            quit.closesLate = true
            let write = quit.files.begin(.saved("a.csv"))
            _ = quit.begin()
            try quit.pass(2)
            quit.files.end(write)
            try quit.settle()
            quit.files.end(quit.files.begin(.saved("b.csv")), .failed(5))
            try quit.settle()
            quit.alerts[0].close(nil)
            try check(quit.ends.isEmpty && quit.shown?.title == "“b.csv” could not be saved.", "The app quit without a word about the file.")
            quit.alerts[1].press(.quitAnyway)
            try check(quit.ends == [true], "The person could not quit.")
        },
        // The alert is built and never shown.
        Case("QuitWaitTests.returnAndEscapeKeepTheAppOpen") {
            let native = NativeQuitAlert(.failed([.init(name: "a.csv", reason: 5)], canStay: true)) { _ in }
            defer { native.end() }
            let pressed = Pressed()
            for button in native.alert.buttons {
                button.target = pressed
                button.action = #selector(Pressed.press)
            }
            for (key, code) in [("\r", 36), ("\u{1b}", 53)] as [(String, UInt16)] {
                let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                         windowNumber: native.alert.window.windowNumber, context: nil, characters: key,
                                                         charactersIgnoringModifiers: key, isARepeat: false, keyCode: code), "Could not make a key press.")
                if !native.alert.window.performKeyEquivalent(with: event) { NSApp.sendEvent(event) }
            }
            try check(pressed.titles == ["Don’t Quit", "Don’t Quit"], "Return and Escape pressed \(pressed.titles).")
        },
        Case("QuitWaitTests.theLastAlertSpeaksOnlyForWhatItNames") {
            let quit = Quit()
            let first = quit.files.begin(.saved("a.csv"))
            _ = quit.begin(canStay: false)
            quit.files.end(first, .failed(9))
            try quit.settle()
            let second = quit.files.begin(.saved("b.csv"))
            _ = quit.begin(canStay: false)
            quit.alerts.last?.press(.ok)
            try check(quit.ends.isEmpty, "Reading of one file gave up another.")
            quit.files.end(second)
            try quit.settle()
            try check(quit.ends == [true], "The other file did not end the wait.")
        },
        // Each list costs the main thread a step for every file.
        Case("QuitWaitTests.theEndOfAFileMakesNoList") {
            let quit = Quit()
            let writes = (0..<256).map { _ in quit.files.begin(.stored) }
            _ = quit.begin()
            for write in writes { quit.files.end(write) }
            try quit.settle()
            try check(quit.ends == [true] && quit.files.lists == 1, "The wait made \(quit.files.lists) lists of its files.")
        },
        // The page can begin another file in that turn, which the quit must see.
        Case("QuitWaitTests.theQuitHearsOfAFileAfterThePage") {
            let files = InFlight(), stored = files.begin(.stored)
            var heard: [String] = []
            files.watch { _, _, _ in heard.append("quit") }
            MainActorFIFO.shared.post { _ = MainActorFIFO.shared.atEndOfPass { heard.append("page") } }
            files.end(stored)
            try MainLoop.wait { heard.count == 2 }
            try check(heard == ["page", "quit"], "They heard of it in the order \(heard).")
        },
        Case("QuitWaitTests.anOpenPanelSpeaksForItself") {
            let quit = Quit()
            let asked = quit.files.begin(.asked("a.csv"))
            _ = quit.begin()
            try quit.pass(5)
            try check(quit.alerts.isEmpty, "An alert covered the save panel.")
            quit.files.end(asked, .cancelled)
            try quit.settle()
            try check(quit.ends == [false] && quit.alerts.isEmpty, "Cancelling the save panel did not keep the app open.")
        },
        Case("QuitWaitTests.cancellingALaterPanelKeepsTheAppOpenToo") {
            let quit = Quit()
            let write = quit.files.begin(.saved("a.csv"))
            _ = quit.begin()
            let asked = quit.files.begin(.asked("b.csv"))
            quit.files.end(asked, .cancelled)
            try quit.settle()
            try check(quit.ends == [false], "Cancelling a save panel that opened during the quit did not keep the app open.")
            quit.files.end(write)
            try quit.settle()
            try check(quit.ends == [false] && !quit.begin(), "The quit that was taken back went on.")
        },
        Case("QuitWaitTests.aStuckDiskIsNamedForAJobToo") {
            for (items, disk) in [([InFlight.Item.saving], false), ([.saving, .storedByJob(saves: true)], true)] {
                let notice = QuitNotice.waiting(for: items, responding: false, canStay: true)
                try check(notice?.title == "Your changes are still being saved." && notice?.detail.hasPrefix("The disk has not responded") == disk,
                          "With \(items) the person reads \(String(describing: notice)).")
            }
        },
        // The job stores before the quit or during it, and then fails, or saves in another way.
        Case("QuitWaitTests.aFailedStoreIsToldByItsJob") {
            for storesFirst in [true, false] {
                for saves in [true, false] {
                    let quit = Quit(), why = "stored before the quit: \(storesFirst), saved: \(saves)"
                    let job = quit.files.begin(.saving)
                    var store = storesFirst ? quit.files.begin(.storedByJob(saves: true)) : nil
                    try check(quit.begin(), "The quit did not wait for the job.")
                    if store == nil { store = quit.files.begin(.storedByJob(saves: true)) }
                    try quit.pass(2)
                    try check(quit.shown?.title == "Your changes are still being saved.", "\(why): the person reads \(String(describing: quit.shown)).")
                    quit.files.end(store!, .failed(5))
                    try quit.settle()
                    try check(quit.ends.isEmpty && quit.shown?.title == "Your changes are still being saved.",
                              "\(why): the store spoke for its job: \(String(describing: quit.shown)).")
                    quit.files.end(job, saves ? .done : .failed(0))
                    try quit.settle()
                    let told = quit.alerts.map(\.notice.title).filter { $0.contains("could not") }
                    try check(told == (saves ? [] : ["Your changes could not be saved."]) && quit.ends == (saves ? [true] : []),
                              "\(why): the person was told \(told), and the quit ended with \(quit.ends).")
                    guard !saves else { continue }
                    quit.alerts.last?.press(.stay)
                    try quit.settle()
                    try check(quit.ends == [false] && quit.shown == nil, "\(why): the person was told twice.")
                }
            }
        },
        Case("QuitWaitTests.aJobThatStoresOnAndOnHoldsQuitOnce") {
            let quit = Quit()
            let first = quit.files.begin(.storedByJob(saves: false))
            try check(quit.begin(), "A quit did not wait for a job's file.")
            let second = quit.files.begin(.storedByJob(saves: false))
            quit.files.end(first)
            try quit.settle()
            try check(quit.ends == [true] && !quit.begin(), "A job kept the app open for ever.")
            // The store is closed now, so what it accepted is the last.
            var finished = false
            try check(quit.wait.finish { finished = true }, "The end did not wait for a file that was accepted.")
            quit.files.end(second)
            try quit.settle()
            try check(finished, "The last file did not end the wait.")
        },
        Case("QuitWaitTests.theProcessWaitsForACallOnlyOnce") {
            for givenUp in [false, true] {
                let quit = Quit()
                let call = quit.files.beginCall()
                var finished = false
                if givenUp {
                    try check(quit.wait.finish { finished = true }, "The end did not wait for a call.")
                    try quit.calls.fire()
                    try quit.settle()
                    try check(finished, "A call that never ends held the end.")
                } else {
                    let files = quit.files
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { files.endCall(call) }
                }
                quit.wait.waitForCalls()
                try check(quit.files.callWaits == (givenUp ? 0 : 1), "The process waited \(quit.files.callWaits) times for the call.")
            }
        },
        Case("QuitWaitTests.withoutAWindowAFailureIsToldFirst") {
            let quit = Quit()
            let write = quit.files.begin(.saved("a.csv"))
            _ = quit.begin(canStay: false)
            try quit.pass(2)
            try check(quit.shown?.buttons == [.quitAnyway], "The person could go back to a window that has closed.")
            try check(!quit.wait.cancel(), "The app took back a quit without a window.")
            quit.files.end(write, .failed(9))
            try quit.settle()
            try check(quit.ends.isEmpty && quit.begin(canStay: false) && quit.shown?.title == "“a.csv” could not be saved.",
                      "The app quit without a word about the file.")
            quit.alerts.last?.press(.ok)
            try check(quit.ends == [true], "The app did not quit after the alert.")
        },
        Case("QuitWaitTests.thePageLivesUntilItsFilesAreWritten") {
            try AlertTests.withHost { host in
                let files = InFlight()
                host.quitWait = QuitWait(for: files, ask: nil)
                var replies: [Bool] = [], exits = 0
                host.replyToTermination = { replies.append($0) }
                host.terminateApplication = { exits += 1 }
                @MainActor func end(_ write: UInt64, _ reason: UInt8? = nil) throws {
                    files.end(write, reason.map { .failed($0) } ?? .done)
                    let count = replies.count
                    try MainLoop.wait { replies.count > count }
                }
                let first = files.begin(.saved("a.csv"))
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater && host.canTurn(), "Quit did not wait for a file.")
                try check(host.shouldTerminate(keyWindow: nil) == .terminateCancel, "A second quit was held too.")
                try end(first, 5)
                try check(replies == [false] && host.canTurn(), "The app quit although its file was not saved.")
                // The app takes a quit back.
                let second = files.begin(.saved("a.csv"))
                _ = host.shouldTerminate(keyWindow: nil)
                host.lifecycleCommands.append(.cancel)
                host.settleWindowLifecycle()
                try check(replies == [false, false] && host.canTurn(), "The app could not cancel a quit that waits.")
                // The app decides to quit while a file is still written.
                _ = host.shouldTerminate(keyWindow: nil)
                host.lifecycleCommands.append(.continueQuit)
                host.settleWindowLifecycle()
                try check(replies.count == 2 && host.canTurn(), "The app quit before its file was written.")
                try check(!host.lifecycle.leaving, "An app that waits could not ask the person anything.")
                try end(second)
                try check(replies == [false, false, true] && exits == 0 && !host.canTurn(), "The held quit was not answered once.")
            }
        },
    ]
}
