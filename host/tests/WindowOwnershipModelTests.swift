import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum WindowOwnershipModelTests {
    static let model = "window_ownership"
    static let cases: [Case] = alertCases + sheetCases + nativeCases + reviewCases + lifecycleCases + ownershipCases + documentCases + [
        Case("WindowOwnershipModelTests.quitWalk", quitWalk),
        Case("WindowOwnershipModelTests.windowWalk", windowWalk),
        Case("WindowOwnershipModelTests.sheetWalk", sheetWalk),
    ]

    private static let alertCases: [Case] = [
        Case("WindowOwnershipModelTests.answerThenDismissTest") {
            let run = Walk()
            run.mount(0, owner: 1); run.sync()
            run.choose(0, id: 1); run.dispatch(0, id: 1)
            run.unmount(0); run.choose(0, id: 1); run.dispatch(0, id: 1); run.sync()
            try check(run.clicks == [0, 1] && run.slots.isEmpty, "Dismissal delivered more than one answer.")
        },
        Case("WindowOwnershipModelTests.dismissedByStateWhileUpTest") {
            let run = Walk()
            run.mount(0, owner: 1); run.sync()
            run.unmount(0); run.choose(0, id: 1); run.dispatch(0, id: 1); run.sync()
            try check(run.clicks == [0, 0] && !run.staleCallback, "Closing the sheet delivered an answer.")
        },
        Case("WindowOwnershipModelTests.handlerLeavesPresentedTest") {
            let run = Walk()
            run.mount(0, owner: 1); run.sync()
            run.choose(0, id: 1); run.dispatch(0, id: 1)
            run.sync()
            run.choose(0, id: 1); run.dispatch(0, id: 1)
            try check(run.clicks == [0, 1, 0] && run.windows[1]?.queue == [2],
                      "A mounted alert did not get a fresh presentation.")
        },
        Case("WindowOwnershipModelTests.twoAlertsQueueTest") {
            let run = Walk()
            run.mount(0, owner: 1); run.mount(1, owner: 1); run.sync()
            try check(run.phase(1) == "Waiting", "The second alert did not wait behind the first.")
            run.choose(0, id: 1); run.dispatch(0, id: 1); run.unmount(0); run.sync()
            try check(run.phase(1) == "OnScreen", "AppKit's queue did not reveal the next live alert.")
        },
        Case("WindowOwnershipModelTests.answerRacesUnmountTest") {
            let run = Walk()
            run.mount(0, owner: 2); run.sync(); run.choose(0, id: 1)
            run.unmount(0); run.mount(0, owner: 2); run.sync(); run.dispatch(0, id: 1)
            run.retire(); run.choose(0, id: 2); run.dispatch(0, id: 2)
            try check(run.clicks == [0, 0, 0] && run.slots.isEmpty && !run.staleCallback,
                      "An old completion answered a replacement alert.")
        },
    ]

    /// Drive the same wire batches that AppKit will receive from the engine.
    private static func document(_ id: UInt32, title: String, edited: Bool = false) -> [UInt8] {
        var bytes = AlertTests.elem("ui-window", id, in: 1)
        bytes += listener(id, handler: id + 100, type: "close-request")
        bytes += listener(id, handler: id + 200, type: "activate")
        bytes += listener(id, handler: id + 300, type: "new-tab")
        bytes += AlertTests.attr("window-title", "text:" + title, at: id)
        bytes += AlertTests.attr("edited", edited ? "true" : "false", at: id)
        bytes += AlertTests.elem("ui-text", id + 1, in: id)
        bytes += AlertTests.text(title, id + 2, in: id + 1)
        return bytes
    }

    /// Its worker wakes between any two looks at it.
    private final class WakingService: ServiceHandler {
        let kinds: [ServiceKind] = [.byItself(343)]
        private(set) var wakes: Int64 = 0
        func takeWork(into work: inout WorkCounters) {
            wakes += 1
            work.analysisWake += 1
        }
    }

    private static func twoDocuments() -> [UInt8] {
        var batch: [UInt8] = [0, 25, 1]
        batch += AlertTests.elem("ui-windows", 1, in: 0)
        batch += document(10, title: "First")
        batch += document(20, title: "Second", edited: true)
        return batch
    }

    private static let documentCases: [Case] = [
        Case("WindowOwnershipModelTests.mountBatchReachesNewDocuments") {
            _ = NSApplication.shared
            let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            for batch in [[UInt8(0)] + AlertTests.elem("ui-text", 1, in: 0), twoDocuments()] {
                let path = directory.appendingPathComponent(UUID().uuidString + ".db").path
                let recording = try Observe(options: .init(lossless: true, destination: path),
                                            onFailure: { print($0) }, onLimit: {})
                defer {
                    recording.writer.stop()
                    try? FileManager.default.removeItem(atPath: path)
                }
                let host = Host()
                defer { host.stop() }
                let tick = ObserveTick(recording, window: 0)
                host.observation = tick
                try check(host.documentWindows.isEmpty, "A window was created before the engine chose its root.")
                host.timed(.mount, layout: false) { batch }
                try check(host.documentWindows.count == (host.isMultiWindow ? 2 : 1), "Unexpected window count.")
                for owner in host.documentWindows {
                    try check(owner.syncChanges.mount && owner.syncChanges.turns == 1 && owner.syncChanges.bytes == batch.count,
                              "A newly declared window lost the initial mount batch.")
                }
                host.sync()
                host.observation = nil
                tick.finish()
                try check(recording.writer.stop() == .complete, "Could not finish the window capture.")
                let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
                let mounts = try db.prepare("SELECT count(*) FROM syncs WHERE is_mount=1")
                try check(try mounts.step() && mounts.integer(0) == Int64(host.documentWindows.count),
                          "The capture must include exactly one mount sync per document.")
            }
        },
        Case("WindowOwnershipModelTests.serviceWorkStaysOutOfUpdates") {
            _ = NSApplication.shared
            let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString + ".db").path
            let recording = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
            defer {
                recording.writer.stop()
                try? FileManager.default.removeItem(atPath: path)
            }
            let service = WakingService()
            var services = ServiceRegistry()
            services.register { _ in service }
            let host = Host(services: services)
            defer { host.stop() }
            let tick = ObserveTick(recording, window: 0)
            host.observation = tick
            host.timed(.mount) { twoDocuments() }
            let main = host.documentWindows[0].observationID
            let event = QueuedEvent(node: 1, handler: 7, payload: [])
            for id: UInt32 in [11, 21] {
                host.timed(event: event) { [0] + AlertTests.attr("width", "fixed:321", at: id) }
            }
            host.sync()
            host.timed(event: event) { [0] + AlertTests.remove(20) }
            host.observation = nil
            tick.finish()
            try check(recording.writer.stop() == .complete, "Could not finish the capture.")
            let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
            for (sql, expected) in [
                ("SELECT COUNT(*) FROM sync_work WHERE op='analysis-wake'", 0),
                ("SELECT COUNT(*) FROM idle_work WHERE op='analysis-wake' AND window_id<>\(main)", 0),
                ("SELECT SUM(count) FROM idle_work WHERE op='analysis-wake'", service.wakes),
            ] {
                let row = try db.prepare(sql)
                try check(try row.step() && row.integer(0) == expected, "Expected \(expected) from \(sql).")
            }
            try check(service.wakes >= 3, "The turns never asked the service for its work.")
        },
        Case("WindowOwnershipModelTests.stepLeavesOutWorkOfNoUpdate") {
            let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent(UUID().uuidString + ".db").path
            let recording = try Observe(options: .init(lossless: true, destination: path), onFailure: { print($0) }, onLimit: {})
            defer {
                recording.writer.stop()
                try? FileManager.default.removeItem(atPath: path)
            }
            var work = WorkCounters()
            for op in WorkOp.allCases { work[op] = 1 }
            recording.recordSpecStep(from: recording.beginSpecStep(), file: "a.scm", test: "a", line: 1, column: 1,
                                     text: "(click)", expectation: "(expect-growth constant)", work: work)
            try check(recording.writer.stop() == .complete, "Could not finish the capture.")
            let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
            for (sql, expected) in [
                ("SELECT COUNT(*) FROM spec_step_work WHERE op IN ('analysis-wake', 'text-draw', 'wake-without-turn')", 0),
                ("SELECT COUNT(*) FROM spec_step_work", WorkOp.allCases.count - 3),
            ] {
                let row = try db.prepare(sql)
                try check(try row.step() && row.integer(0) == Int64(expected), "Expected \(expected) from \(sql).")
            }
        },
        Case("WindowOwnershipModelTests.documentRoutingAndLayout") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments())
                let first = try require(host.window(of: host.node(12)), "The first document has no owner.")
                let second = try require(host.window(of: host.node(22)), "The second document has no owner.")
                try check(first !== second && first.windowID < second.windowID &&
                          first.window.title == "First" && second.window.title == "Second" &&
                          !first.window.isDocumentEdited && second.window.isDocumentEdited,
                          "Two documents shared a window, title or edited dot.")
                try check(host.documentWindows.count == 2 && host.window(of: host.root) == nil &&
                          host.window(of: host.node(1)) == nil && host.window(for: second.window) === second,
                          "Window resolution leaked through an app-level node.")
                let before = (first.work.layoutPass, second.work.layoutPass)
                host.apply([0] + AlertTests.attr("width", "fixed:321", at: 21))
                try check(first.work.layoutPass == before.0 && second.work.layoutPass > before.1,
                          "A change in the second window measured the wrong content.")
                host.becameMain(first)
                host.becameMain(first)
                host.becameMain(second)
                try check(AlertTests.events.map(\.handler) == [210, 220] && host.activeWindow === second,
                          "Activation repeated or reached the wrong document.")
            }
        },
        Case("WindowOwnershipModelTests.dropQueuedEventsAfterDocumentIDReuse") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments())
                let old = host.documentWindows[1]
                old.hovered = [host.node(21)]
                host.turnQueue.beginApply()
                host.becameMain(old)
                _ = host.shouldClose(old.window)
                host.sendWindowEvent("new-tab", to: old)
                host.turnQueue.endApply()
                try check(host.turnQueue.queued.count == 3, "The test did not queue all document callbacks.")
                host.apply([0] + AlertTests.remove(20) + document(20, title: "Replacement"))
                host.drain()
                try check(AlertTests.events.isEmpty && old.host == nil && old.window.delegate == nil &&
                          old.hovered.isEmpty && host.window(for: old.window) == nil,
                          "A stale document remained mounted or dispatched a callback.")
                let replacement = host.documentWindows[1]
                try check(replacement.windowID > old.windowID && replacement.generation != old.generation,
                          "The replacement inherited the previous document identity.")
                host.requestClose(replacement)
                try check(AlertTests.events.map(\.handler) == [120], "The replacement cannot hear its own close.")
            }
        },
        Case("WindowOwnershipModelTests.activationCanCancelGuardedQuit") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments())
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                let edited = host.documentWindows[1]
                let declaration = try require(edited.declarationNode, "Missing the edited document.")
                let target = WindowLifecycle.Candidate(id: 20, edited: true, hasHandler: true, hasSheet: false, hasEditedSheet: false)
                try check(host.lifecycle.quit(key: 10, windows: [target]) == .ask(20) && host.lifecycle.beginAsk(20),
                          "The edited document did not hold quit.")
                host.askToClose(edited, declaration: declaration) {
                    // Ordering the target front fires an activation turn
                    // synchronously. Its result includes App.cancel_quit().
                    host.lifecycleCommands.append(.cancel)
                    host.becameMain(edited)
                }
                try check(AlertTests.events.map(\.handler) == [220] && replies == [false] &&
                          host.canTurn() && !host.lifecycle.terminationPending,
                          "A canceled quit sent a close request after activation.")
            }
        },
        Case("WindowOwnershipModelTests.drivenWorkFollowsOpenAndClosedDocuments") {
            try AlertTests.withHost { host in
                let steps = SpecSteps("roc-spec 1")
                host.specSteps = steps
                defer { host.specSteps = nil }
                host.apply(twoDocuments())
                let first = host.documentWindows[0]
                let second = host.documentWindows[1]
                let before = host.specWork(steps)
                host.becameMain(second)
                let changed = WorkCounters.delta(from: before, to: host.specWork(steps))
                try check(changed.rocTurn == 1, "A turn in the second window was lost.")
                let edit = host.specWork(steps)
                host.apply([0] + AlertTests.remove(20))
                let removed = WorkCounters.delta(from: edit, to: host.specWork(steps))
                try check(removed.viewRemove > 0 && host.specWork(steps).rocTurn >= edit.rocTurn,
                          "Removing a document lost the work of the window that closed.")
                try check(removed.windowClose == 1, "Removing a document closed \(removed.windowClose) windows.")
                try MainLoop.wait { host.ownership.lastActivated === first }
                try check(AlertTests.events.map(\.handler) == [220, 210], "Closing the active document lost its successor's activation.")
            }
        },
        Case("WindowOwnershipModelTests.cascadeEqualSizeWindows") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments())
                let first = host.documentWindows[0]
                let second = host.documentWindows[1]
                first.window.center()
                let frame = first.window.frame
                second.window.setFrame(frame, display: false)
                host.placeDocument(second)
                let placed = second.window.frame
                try check(frame != placed && first.window.frame == frame,
                          "The new window obscured the anchor or moved it instead of cascading.")
            }
        },
        Case("WindowOwnershipModelTests.benchFollowsDocumentsWithOnePanel") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments())
                let first = host.documentWindows[0]
                let second = host.documentWindows[1]
                let bench = Bench()
                bench.attach(host)
                defer { bench.detach(host) }
                bench.windowShown(layout: 1, display: 2, at: HostClock.now())
                let panel = try require(first.window.childWindows?.first, "Missing the benchmark panel.")
                host.ownership.activate(second)
                bench.follow(second)
                bench.windowShown(layout: 3, display: 4, at: HostClock.now())
                bench.startHUD()
                try check(first.window.childWindows?.isEmpty != false && second.window.childWindows?.count == 1 &&
                          second.window.childWindows?.first === panel, "A new document duplicated the benchmark panel.")
                bench.detach(host)
                try check(second.window.childWindows?.isEmpty != false, "Detaching left a benchmark panel behind.")
            }
        },
        Case("WindowOwnershipModelTests.cleanKeyWindowSkipsToEditedDeclaration") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments())
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                let clean = host.documentWindows[0]
                try check(host.shouldTerminate(keyWindow: clean.window) == .terminateLater,
                          "The edited document did not hold quit.")
                try check(AlertTests.events.isEmpty, "The close turn ran before returning terminateLater.")
                try MainLoop.wait { !replies.isEmpty }
                try check(AlertTests.events.map(\.handler) == [120] && replies == [false] && !clean.window.isDocumentEdited,
                          "Guarded quit bypassed the edited window or failed to balance the reply.")
            }
        },
        Case("WindowOwnershipModelTests.unrelatedSheetDoesNotHoldQuit") {
            try AlertTests.withHost { host in
                host.apply(twoDocuments() + AlertTests.elem("ui-sheet", 41, in: 10))
                let first = host.documentWindows[0]
                let second = host.documentWindows[1]
                let sheet = try require(first.drivenSheet, "First document did not present its sheet.")
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                try check(host.shouldTerminate(keyWindow: second.window) == .terminateLater,
                          "An unrelated sheet prevented asking the edited document.")
                try MainLoop.wait { !replies.isEmpty }
                try check(AlertTests.events.map(\.handler) == [120] && replies == [false] && first.drivenSheet === sheet,
                          "A sheet in the first document kept the second document's quit request pending.")
                host.apply([0] + AlertTests.remove(41))
                try check(first.drivenSheet == nil && sheet.content.host == nil && host.documentWindows.count == 2,
                          "The sheet remained in its parent queue or closed a document.")
            }
        },
        Case("WindowOwnershipModelTests.quitAsksEachChangedWindow") {
            // The first window closes at its request. The quit goes on to another one
            // with changes, also one that opened meanwhile, ends when nothing is unsaved any
            // more, and else is given back.
            enum Rest { case changed, waitingInput, clean, saved, replaced }
            for rest in [Rest.changed, .waitingInput, .clean, .saved, .replaced] {
                try AlertTests.withHost { host in
                    host.apply(twoDocuments())
                    if rest == .changed || rest == .waitingInput { host.apply([0] + AlertTests.attr("edited", "true", at: 10)) }
                    host.lifecycle.guardOn = true
                    var replies: [Bool] = [], gestures = 0, asked: [Int] = []
                    host.replyToTermination = { replies.append($0) }
                    AlertTests.answer = { event in
                        guard event.handler == 110 || event.handler == 120 else { return [] }
                        asked.append(Int(event.handler))
                        guard event.handler == 120, asked.filter({ $0 == 120 }).count == 1 else { return [] }
                        host.lifecycle.guardOn = rest != .saved
                        return [0] + AlertTests.remove(20) + (rest == .replaced ? document(20, title: "Again", edited: true) : [])
                    }
                    let edited = host.documentWindows[1]
                    try check(host.shouldTerminate(keyWindow: edited.window) == .terminateLater, "The edited document did not hold quit.")
                    // The quit ends the waits that it finds, so these come after it began.
                    if rest == .waitingInput {
                        // The request that loads the row of both gestures.
                        host.requests.begin(900, kind: 0, handler: nil, allowsUpdates: false)
                        host.loads[11] = Set(host.requests.open(since: 0))
                        let view = try require(host.node(11).view, "The first document shows nothing.")
                        for _ in 0..<2 { _ = try require(host.keepPlace(of: view) { gestures += 1 }, "The gesture has no place.") }
                    }
                    // Nobody closes the first window, so a quit that asks it is given back.
                    try MainLoop.wait { !replies.isEmpty }
                    try MainLoop.wait { host.pending.posted == 0 && host.turnQueue.isEmpty }
                    let goesOn = rest == .changed || rest == .waitingInput
                    try check(asked == (goesOn ? [120, 110] : rest == .replaced ? [120, 120] : [120]), "\(rest): the quit asked \(asked).")
                    try check(replies == [rest == .saved], "\(rest): the replies were \(replies).")
                    try check(gestures == (rest == .waitingInput ? 2 : 0), "\(rest): \(gestures) gestures ran.")
                }
            }
        },
        Case("WindowOwnershipModelTests.removingOneOwnerRetiresOnlyItsSheet") {
            try AlertTests.withHost { host in
                var batch = twoDocuments()
                batch += AlertTests.elem("ui-sheet", 41, in: 10)
                batch += AlertTests.elem("ui-sheet", 51, in: 20)
                host.apply(batch)
                let first = host.documentWindows[0]
                let second = host.documentWindows[1]
                let sheet = try require(first.drivenSheet, "First document did not present its sheet.")
                let other = try require(second.drivenSheet, "Second document did not present its sheet.")
                host.apply([0] + AlertTests.remove(10))
                try check(first.host == nil && sheet.content.host == nil && first.sheets.ordered.isEmpty &&
                          second.drivenSheet === other && other.content.host === host && host.windows.count == 2,
                          "Removing a document left its sheet alive or removed a different document's sheet.")
                host.retire()
                try check(other.content.host == nil && second.host == nil && second.window.delegate == nil &&
                          host.windows.isEmpty, "Reload kept an attached sheet or document.")
            }
        },
        Case("WindowOwnershipModelTests.lastDocumentSettlesBeforeExit") {
            try AlertTests.withHost { host in
                var exits = 0
                host.terminateApplication = { exits += 1 }
                host.apply(twoDocuments())
                var replace = [UInt8(0)] + AlertTests.remove(10) + AlertTests.remove(20)
                replace += document(30, title: "New")
                host.apply(replace)
                try check(host.canTurn() && host.documentWindows.count == 1 && exits == 0,
                          "A transient empty set of windows terminated the app.")
                host.apply([0] + AlertTests.remove(30))
                try check(!host.canTurn() && host.windows.isEmpty, "The last window did not commit exit.")
                try MainLoop.wait { exits == 1 }
            }
        },
    ]

    private static let ownershipCases: [Case] = [
        Case("WindowOwnershipModelTests.twoWindowsDeclineThenAcceptTest") {
            try withWindows { run in
                try run.perform(.selectMode(.singleWindow))
                try check(run.table.mode == .multiWindow && !run.table.selectMode(.bare),
                          "The mount mode changed when a new root was requested.")
                try run.perform(.close(2))
                try run.perform(.dispatch)
                try run.perform(.settle)
                try check(run.declarations == [1, 2], "A declined close lost an open window.")
                try run.perform(.close(2))
                try run.perform(.dispatch)
                try check(run.delivered?.identity == run.table.windows[1].identity, "Close reached a different window.")
                try run.perform(.unmount(2))
                try run.perform(.settle)
                try check(run.declarations == [1] && !run.lifecycle.exiting, "Closing one window ended the app.")
            }
        },
        Case("WindowOwnershipModelTests.closingLastWindowEndsAppTest") {
            try withWindows { run in
                try run.perform(.activate(2))
                try run.perform(.dispatch)
                try run.perform(.unmount(1))
                try run.perform(.close(2))
                try run.perform(.dispatch)
                try run.perform(.unmount(2))
                try check(!run.lifecycle.exiting, "The last unmount exited inside its turn.")
                try run.perform(.settle)
                try check(run.lifecycle.exiting && run.table.active == nil, "The app survived its last close.")
            }
        },
        Case("WindowOwnershipModelTests.windowRemovedWithCloseQueuedTest") {
            try withWindows { run in
                let old = run.table.windows[1]
                try run.perform(.close(2))
                try run.perform(.activate(2))
                try run.perform(.newTab(2, correctGeneration: true))
                try run.perform(.sheet(2, true))
                try run.perform(.alert(2, true))
                try run.perform(.unmount(2))
                try check(run.teardown == ["alert", "sheet", "window"].map {
                    .record(["kind": .text($0), "windowID": .int(2)])
                }, "An attached presentation survived its owner's close.")
                try run.perform(.mount(2))
                try check(!run.table.activate(old) && run.table.window(for: old.window) == nil,
                          "A replaced window could still become main.")
                for _ in 0..<3 {
                    try run.perform(.dispatch)
                    try check(run.delivered == nil, "A callback reached a replacement declaration.")
                }
                try run.perform(.newTab(2, correctGeneration: false))
                try run.perform(.dispatch)
                try check(run.delivered == nil, "A valid ID with the wrong generation dispatched.")
                try run.perform(.newTab(2, correctGeneration: true))
                try run.perform(.dispatch)
                try check(run.delivered?.identity == run.table.windows[1].identity, "A fresh callback was dropped.")
            }
        },
        Case("WindowOwnershipModelTests.heldQuitGoesToEditedWindowTest") {
            try withWindows { run in
                let edited = run.table.windows[1]
                try run.perform(.activate(1))
                try run.perform(.dispatch)
                try run.perform(.edited(2, true))
                try check(edited.window.isDocumentEdited && run.table.active?.window.isDocumentEdited == false,
                          "Edited dots were shared between windows.")
                try run.perform(.guardQuit(true))
                try run.perform(.quit)
                try check(run.decision == "later" && run.target == edited.windowID && run.lifecycle.terminationPending,
                          "Quit targeted the clean main window.")
                try run.perform(.dispatchQuit)
                try check(run.delivered?.identity == edited.identity, "A held quit failed to reach the edited window.")
                try run.perform(.continueQuit(2))
                try check(run.holds == 1 && run.allowed == 1 && run.lifecycle.exiting, "A held quit missed its native reply.")
            }
        },
        Case("WindowOwnershipModelTests.windowOpensDuringCloseTurnTest") {
            try withWindows { run in
                try run.perform(.sync)
                try run.perform(.unmount(2))
                try run.perform(.close(1))
                try run.perform(.dispatch)
                try run.perform(.unmount(1))
                try check(!run.lifecycle.exiting && run.table.windows.isEmpty, "A transient empty table ended the turn.")
                try run.perform(.mount(3))
                try run.perform(.sync)
                try run.perform(.settle)
                try check(run.declarations == [3] && run.measured == run.table.windows.map(\.windowID) && !run.lifecycle.exiting,
                          "The new window failed to keep the app alive and measure once.")
                try run.perform(.mount(2))
                try run.perform(.sync)
                try check(run.measured == [run.table.windows[1].windowID], "Mounting one window measured its clean neighbour.")
            }
        },
        Case("WindowOwnershipModelTests.reloadReopensDeclaredWindowsTest") {
            try withWindows { run in
                try run.perform(.mount(3))
                let previous = run.table.windows.map(\.identity)
                try run.perform(.activate(3))
                try run.perform(.edited(3, true))
                try run.perform(.guardQuit(true))
                try run.perform(.quit)
                try run.perform(.reload)
                try check(run.declarations == [1, 2, 3] && run.table.active === run.table.windows[0] &&
                          run.refused == 1 && previous.allSatisfy { run.table.window(for: $0) == nil },
                          "Reload retained a retired identity or quit hold.")
                try run.perform(.dispatch)
                try check(run.delivered == nil, "An activation crossed reload.")
                try run.perform(.sync)
                try run.perform(.settle)
                try check(run.measured == run.table.windows.map(\.windowID), "Reload skipped a declared window's layout.")
            }
        },
    ]

    private static func withWindows(_ body: (OwnershipWalk) throws -> Void) throws {
        let run = OwnershipWalk()
        defer { run.cleanup() }
        try run.perform(.start(.multiWindow))
        try body(run)
    }

    private static let sheetCases: [Case] = [
        Case("WindowOwnershipModelTests.presentCancelDismissTest") {
            let run = SheetWalk()
            run.mount(0, owner: 1); run.begin()
            run.cancel(owner: 1, id: 1); run.dispatch(1)
            try check(run.lastCancel == 1, "The attached sheet did not cancel.")
            run.unmount(0); run.begin()
            try check(run.slots.isEmpty && run.active(1) == 0, "The dismissed sheet stayed mounted.")
        },
        Case("WindowOwnershipModelTests.secondSheetWaitsTest") {
            let run = SheetWalk()
            run.mount(0, owner: 1); run.mount(1, owner: 1); run.begin()
            try check(run.active(1) == 1, "The second sheet interrupted the first.")
            run.unmount(0)
            try check(run.active(1) == 2, "Unmounting the first sheet did not expose the second.")
            run.close(1)
        },
        Case("WindowOwnershipModelTests.ownerRemovedUnderSheetTest") {
            let run = SheetWalk()
            run.mount(0, owner: 1); run.begin(); run.close(1)
            try check(run.ends == [run.end(owner: 1, id: 1), run.end(owner: 1, id: 0)] && !run.staleCompletion,
                      "The sheet outlived its owner.")
        },
        Case("WindowOwnershipModelTests.cancelRacesDismissTest") {
            let run = SheetWalk()
            run.mount(0, owner: 1); run.begin(); run.cancel(owner: 1, id: 1)
            run.unmount(0); run.mount(0, owner: 1); run.begin(); run.dispatch(1)
            try check(run.lastCancel == 0 && run.active(1) == 2, "A stale cancel affected the replacement sheet.")
            run.close(1)
        },
        Case("WindowOwnershipModelTests.shortcutSilentUnderSheetTest") {
            let run = SheetWalk()
            run.mount(0, owner: 1); run.begin(); run.keyDown(owner: 1, target: 0)
            try check(run.lastKey == 0, "The sheet did not silence the owner's shortcut.")
            run.keyDown(owner: 1, target: 1)
            try check(run.lastKey == 2, "The sheet's shortcut was silenced.")
            run.close(1)
        },
    ]

    private static let nativeCases: [Case] = [
        Case("WindowOwnershipModelTests.routesNativeEscapeAndCommandPeriod") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-sheet", 10, in: 0)
            batch += AlertTests.elem("ui-vstack", 20, in: 10)
            batch += AlertTests.elem("ui-button", 30, in: 20)
            batch += AlertTests.elem("ui-button", 40, in: 20)
            batch += AlertTests.attr("role", "cancel", at: 40)
            host.apply(batch)
            let entry = try require(host.primaryWindow.sheets.drivenSheet, "The sheet was not mounted.")
            let window = try require(entry.content.window as? HostWindow, "The sheet does not use HostWindow.")
            defer { window.sheetCancel = nil }
            try check(!window.isReleasedWhenClosed, "The sheet is released both by AppKit and ARC.")
            var cancels = 0
            var buttonCancels = 0
            window.sheetCancel = { cancels += 1 }
            let button = try require(host.node(40).view as? NSButton, "Missing the Escape button.")
            let action = ButtonAction { buttonCancels += 1 }
            button.target = action
            button.action = #selector(ButtonAction.pressed)
            @MainActor func escape() throws -> NSEvent { try key("\u{1b}", code: 53, in: window) }
            let period = try key(".", code: 47, modifiers: .command, in: window)
            try check(try window.performKeyEquivalent(with: escape()) && buttonCancels == 1 && cancels == 0,
                      "The window intercepted Escape before the Cancel button.")
            button.isEnabled = false
            try check(window.performKeyEquivalent(with: period) && cancels == 1, "Command-period did not invoke cancelOperation.")
            let first = try require(host.node(30).view, "Missing the other button.")
            _ = window.makeFirstResponder(first)
            window.sendEvent(try escape())
            try check(cancels == 2 && buttonCancels == 1, "Unhandled Escape did not cancel the sheet.")
            _ = window.makeFirstResponder(nil)
            window.sendEvent(try escape())
            try check(cancels == 3, "Escape with no focused control did not cancel the sheet.")
            host.apply([0] + AlertTests.elem("ui-text-field", 50, in: 20))
            let field = try require(host.node(50).view as? NSTextField, "Missing the text field.")
            field.selectText(nil)
            let editor = try require(window.firstResponder as? NSTextView, "The field did not install its editor.")
            editor.setMarkedText("composing", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            try check(editor.hasMarkedText(), "The field editor has no marked composition.")
            window.sendEvent(try escape())
            try check(cancels == 3 && window.firstResponder === editor, "Escape reached the sheet during IME composition.")
        },
        Case("WindowOwnershipModelTests.nativeSheetsQueueAndEndOnRetire", process: .own) {
            try AlertTests.withHost { host in
                let owner = host.primaryWindow
                owner.sheetPresenter = NativeSheets()
                owner.window.makeKeyAndOrderFront(nil)
                defer { owner.window.orderOut(nil) }

                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-sheet", 10, in: 0)
                batch += AlertTests.elem("ui-text-field", 11, in: 10)
                batch += cancelListener(10, handler: 70)
                batch += AlertTests.elem("ui-sheet", 20, in: 0)
                batch += AlertTests.elem("ui-text-field", 21, in: 20)
                host.apply(batch)

                let entries = owner.sheets.ordered
                try check(entries.count == 2, "Expected two mounted sheet windows.")
                let first = try require(entries[0].content.window as? HostWindow, "The sheet does not use HostWindow.")
                let second = entries[1].content.window
                try MainLoop.wait { owner.window.attachedSheet === first }
                try check(owner.window.attachedSheet !== second, "The second sheet replaced the first.")
                let period = try key(".", code: 47, modifiers: .command, in: first)
                try check(first.performKeyEquivalent(with: period), "The attached sheet did not handle Command-period.")
                try check(AlertTests.events == [QueuedEvent(node: 10, handler: 70, payload: [])] &&
                          owner.window.attachedSheet === first, "Cancellation should deliver once and leave dismissal to Roc.")
                AlertTests.events.removeAll()
                host.apply([0] + AlertTests.remove(10))
                try MainLoop.wait { owner.window.attachedSheet === second }
                try check(!owner.window.sheets.contains { $0 === first }, "A dismissed sheet remained attached.")
                host.retire()
                try MainLoop.wait { owner.window.sheets.isEmpty }
                try check(owner.sheets.ordered.isEmpty && owner.window.attachedSheet == nil &&
                          AlertTests.events.isEmpty, "Retirement left an orphan or delivered an unsolicited cancel.")
            }
        },
        Case("WindowOwnershipModelTests.drivenOwnerAndAlertBlockCoveredActions") {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-button", 1, in: 0)
                batch += AlertTests.text("Owner", 2, in: 1)
                batch += AlertTests.alert("Question", id: 50)
                host.apply(batch)

                batch = [0]
                batch += AlertTests.elem("ui-sheet", 10, in: 0)
                batch += AlertTests.attr("label", "Panel", at: 10)
                batch += AlertTests.elem("ui-button", 11, in: 10)
                batch += AlertTests.text("Inside", 12, in: 11)
                host.apply(batch)
                let owner = host.primaryWindow
                try check(owner.drivenSheet == nil && owner.drivenAlert?.node.alertMessage == "Question",
                          "The form sheet interrupted an earlier alert.")
                host.apply([0] + AlertTests.remove(50))
                try check(owner.drivenSheet?.node.attrs["label"] == "Panel", "The queued sheet did not become available.")
                let result = host.perform(.init(k: 1, verb: "click", fields: ["1", "button", "Owner"]))
                guard case .failed(let message, _) = result else {
                    throw ItfProblem("A click reached the owner under the sheet.")
                }
                try check(message.contains("window is under a sheet"), "The failure did not identify the covering sheet.")
            }
        },
        Case("WindowOwnershipModelTests.dropsQueuedCancelDuringRemoval") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0) + cancelListener(10, handler: 70))
                let owner = host.primaryWindow
                let entry = try require(owner.sheets.drivenSheet, "The sheet was not presented.")
                host.turnQueue.beginApply()
                host.cancelSheet(entry.id, on: owner)
                host.turnQueue.endApply()
                try check(host.turnQueue.queued.count == 1, "A cancel during apply was not queued.")
                host.apply([0] + AlertTests.remove(10))
                host.drain()
                try check(AlertTests.events.isEmpty && owner.sheets.ordered.isEmpty, "A queued cancel survived removal.")
            }
        },
        Case("WindowOwnershipModelTests.rejectsNestedSheet", fatalMessage: "Ui.sheet cannot contain another Ui.sheet") {
            let host = HostSplitTests.makeHost()
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-sheet", 10, in: 0)
            batch += AlertTests.elem("ui-vstack", 20, in: 10)
            batch += AlertTests.elem("ui-sheet", 30, in: 20)
            host.apply(batch)
        },
        Case("WindowOwnershipModelTests.rejectsMultipleChildren", fatalMessage: "Ui.sheet requires at most one view-bearing child") {
            let host = HostSplitTests.makeHost()
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-sheet", 10, in: 0)
            batch += AlertTests.elem("ui-text-field", 20, in: 10)
            batch += AlertTests.elem("ui-button", 30, in: 10)
            host.apply(batch)
        },
    ]

    private static let reviewCases: [Case] = [
        Case("WindowOwnershipModelTests.staleFinalEventStillFlushesTheOwner") {
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-button", 2, in: 0)
            batch += AlertTests.text("Added during leave", 3, in: 2)
            batch += AlertTests.remove(10)
            try ServiceTableTests.recording(.files, firstEventBatch: batch) { host in
                host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0))
                let entry = try require(host.primaryWindow.drivenSheet, "Missing sheet.")
                let leave = QueuedEvent(node: 10, handler: 20, payload: [], sheetID: entry.id)
                let enter = QueuedEvent(node: 10, handler: 21, payload: [], sheetID: entry.id)
                host.send([leave, enter], as: .hover)
                try check(host.primaryWindow.sheets.ordered.isEmpty, "The first event did not close the sheet.")
                let stack = try require(host.root.view as? Stack, "Missing owner stack.")
                try check(stack.arrangedSubviews.contains { $0 === host.node(2).view },
                          "Dropping the final event skipped the owner layout.")
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(calls.prefix(count).filter { $0 == ROC_TEST_EVENT }.count == 1,
                          "The stale enter event ran after sheet retirement.")
            }
        },
        Case("WindowOwnershipModelTests.focusRefFromAListRowStaysInTheAttachedSheet", process: .own) {
            try AlertTests.withHost { host in
                let owner = host.primaryWindow
                owner.sheetPresenter = NativeSheets()
                owner.window.makeKeyAndOrderFront(nil)
                defer { owner.window.orderOut(nil) }
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-list", 1, in: 0)
                batch += AlertTests.elem("ui-row", 2, in: 1)
                batch += AlertTests.elem("ui-button", 3, in: 2)
                batch += AlertTests.elem("ui-sheet", 10, in: 2)
                batch += AlertTests.elem("ui-vstack", 11, in: 10)
                batch += AlertTests.elem("ui-text-field", 12, in: 11)
                host.apply(batch)

                let sheet = try require(owner.sheets.drivenSheet?.content, "Missing row-owned sheet.")
                try MainLoop.wait { owner.window.attachedSheet === sheet.window }
                host.bindReference(25, to: host.node(12))
                var focus: [UInt8] = [0, 18, 1]
                Wire.putU32(&focus, 25)
                host.apply(focus)
                try check(sheet.focusResponder === host.node(12).view,
                          "The ref tried to reveal its owner list row instead of focusing the sheet field.")
            }
        },
        Case("WindowOwnershipModelTests.hoverAncestorsStayInTheirWindow") {
            try AlertTests.withHost { host in
                var batch: [UInt8] = [0]
                batch += AlertTests.elem("ui-hover", 1, in: 0)
                batch += listener(1, handler: 71, type: "hover")
                batch += AlertTests.elem("ui-vstack", 2, in: 1)
                batch += AlertTests.elem("ui-sheet", 10, in: 2)
                batch += AlertTests.elem("ui-text-field", 11, in: 10)
                host.apply(batch)
                let result = host.perform(.init(k: 1, verb: "hover", fields: ["1", "text-field", ""]))
                guard case .failed(let message, _) = result else {
                    throw ItfProblem("Hover searched the owner under a sheet.")
                }
                try check(message.contains("is not inside anything that listens for hover") && AlertTests.events.isEmpty,
                          "The sheet control used a hover listener in its owner window.")
            }
        },
        Case("WindowOwnershipModelTests.viewCountsBalanceAcrossSheetCycles") {
            try AlertTests.withHost { host in
                let owner = host.primaryWindow
                let initialCreate = owner.work.viewCreate
                let initialRemove = owner.work.viewRemove
                for _ in 0..<3 {
                    var batch: [UInt8] = [0]
                    batch += AlertTests.elem("ui-sheet", 10, in: 0)
                    batch += AlertTests.elem("ui-vstack", 11, in: 10)
                    batch += AlertTests.elem("ui-text", 12, in: 11)
                    host.apply(batch)
                    let sheet = try require(owner.drivenSheet?.content, "Missing sheet.")
                    try check(sheet.work.viewCreate == 3 && sheet.work.liveViews == 3,
                              "The sheet did not count its own views.")
                    host.apply([0] + AlertTests.remove(10))
                    try check(sheet.work.viewRemove == 3 && sheet.work.liveViews == 0,
                              "Sheet teardown failed to count each removal once.")
                    try check(owner.work.viewCreate == initialCreate && owner.work.viewRemove == initialRemove,
                              "Mounting or removing a sheet changed the owner's view counters.")
                }
            }
        },
    ]

    private static let lifecycleCases: [Case] = [
        Case("WindowOwnershipModelTests.closeDeclinedThenAcceptedTest") {
            try AlertTests.withHost(deferredWindow: false) { host in
                let app = AppDelegate(spec: nil)
                app.host = host
                let window = host.primaryWindow.window
                window.delegate = app
                window.styleMask.insert(.closable)
                var exits = 0
                host.terminateApplication = { exits += 1 }
                // Engine.when mounts its branch beside a zero-length text anchor.
                host.apply([0] + AlertTests.text("", 2, in: 0) + declaredWindow() + AlertTests.attr("edited", "true", at: 1))
                try check(host.node(2).view == nil, "The conditional branch anchor entered the layout.")
                try check(window.isDocumentEdited && host.primaryWindow.dumpWindow()[0].contains(":edited #t"),
                          "The edited flag did not reach the window and its dump.")
                window.performClose(nil)
                try check(AlertTests.events.last == closeEvent && exits == 0, "Declining close did not retain the window.")
                host.apply([0] + AlertTests.remove(1))
                try check(exits == 0 && !host.canTurn(), "The window accepted input while its exit was queued.")
                try MainLoop.wait { exits == 1 }
                try check(window.delegate == nil && !host.canTurn(),
                          "Unmounting the last window did not commit exit.")
            }
        },
        Case("WindowOwnershipModelTests.closeWithoutHandlerEndsAppTest") {
            try AlertTests.withHost(deferredWindow: false) { host in
                let app = AppDelegate(spec: nil)
                app.host = host
                let window = host.primaryWindow.window
                window.delegate = app
                window.styleMask.insert(.closable)
                var exits = 0
                host.terminateApplication = { exits += 1 }
                host.apply([0, 25, 1] + AlertTests.elem("ui-window", 1, in: 0))
                try check(!window.isDocumentEdited, "A guard marked a clean declared window edited.")
                window.performClose(nil)
                try MainLoop.wait { exits == 1 }
                try check(AlertTests.events.isEmpty && !host.canTurn(), "Default close dispatched a Roc turn.")
            }
        },
        Case("WindowOwnershipModelTests.guardedQuitAsksThenQuitsTest") {
            try AlertTests.withHost { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                try check(AlertTests.events.isEmpty, "The close handler ran before AppKit received terminateLater.")
                host.drain()
                try check(AlertTests.events.count == 1, "The held quit did not ask to close.")
                host.apply([0] + AlertTests.remove(1))
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true] && !host.canTurn(), "Unmounting a held window failed to reply once.")
            }
        },
        Case("WindowOwnershipModelTests.guardedQuitCancelRepliesFalseTest") {
            try ServiceTableTests.recording(.files) { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                host.drain()
                host.apply([0] + appCommand(.cancel) + appCommand(.cancel))
                try check(replies == [false] && !host.lifecycle.terminationPending && host.canTurn(),
                          "Cancel did not consume exactly one held reply.")
                try MainLoop.wait { host.pending.posted == 0 }
                try check(!host.lifecycle.terminationPending, "A cancelled close request started another hold.")
            }
        },
        Case("WindowOwnershipModelTests.savePanelCancellationReleasesHeldQuit", process: .own) {
            try ServiceTableTests.recording(.files) { host in
                let files = try require(host.fileService, "Missing save service.")
                let window = host.primaryWindow.window
                let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing save fixture.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save token.")
                defer { host.pageHandles.releaseUnsent(box) }
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, entry.size)
                Wire.putStr(&body, "Quit export")
                let save = ServiceTableTests.effect(9, kind: 65, handles: [RocBoxU64.value(of: box)], body: body)
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                let panels = NotedFilePanels(NativeFilePanels())
                files.filePanels = panels
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                // The alert answer asks for a save before the ask settles.
                host.post { host.apply([0] + save) }
                try MainLoop.wait { (panels.saves.last?.panel as? NSSavePanel)?.sheetParent === window && host.pending.posted == 0 }
                try check(host.lifecycle.terminationPending && files.hasSaveWork && replies.isEmpty,
                          "Quit was cancelled in the gap before the save panel attached.")
                panels.saves.last?.panel.cancel(nil)
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [false] && !files.hasSaveWork && host.canTurn(),
                          "Dismissing the native save panel without choosing a file did not cancel quit.")
            }
        },
        Case("WindowOwnershipModelTests.quitWaitsForADrop") {
            try ServiceTableTests.recording(.files) { host in
                ServiceTableTests.answersOnly = false
                let service = try require(host.fileService, "Missing file service."), files = InFlight()
                service.inFlight = files
                host.quitWait = QuitWait(for: files, ask: nil)
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                let gate = DispatchSemaphore(value: 0)
                host.deliverFiles({ gate.wait(); return [GivenFile(withoutAccessTo: "host/tests/corpus/todos-declarations.bin")] }, type: "drop", at: host.root)
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater && host.canTurn(), "Quit did not wait for a drop.")
                gate.signal()
                try MainLoop.wait { !replies.isEmpty }
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(calls.prefix(count).contains(ROC_TEST_HANDLES) && replies == [true], "The app quit before it had the drop.")
            }
        },
        Case("WindowOwnershipModelTests.aStuckDropCanBeGivenUp") {
            try ServiceTableTests.recording(.files) { host in
                let service = try require(host.fileService, "Missing file service."), files = InFlight()
                let timer = FileJobTests.Timer()
                service.inFlight = files
                host.quitWait = QuitWait(for: files, later: timer.later) { _, answered in QuitAtOnce(answered) }
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                let gate = DispatchSemaphore(value: 0)
                host.deliverFiles({ gate.wait(); return [] }, type: "drop", at: host.root)
                defer { gate.signal() }
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "Quit did not wait for a drop.")
                for _ in 0..<2 {
                    try MainLoop.wait { timer.isSet }
                    try timer.fire()
                }
                // The guard asks next. The app decides nothing, so the quit ends as usual.
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [false] && service.openSelections == 1, "A drop that was given up still held the quit.")
            }
        },
        Case("WindowOwnershipModelTests.aWaitingSaveCanBeGivenUp") {
            try ServiceTableTests.recording(.files) { host in
                let service = try require(host.fileService, "Missing file service."), files = InFlight()
                let timer = FileJobTests.Timer()
                service.inFlight = files
                host.quitWait = QuitWait(for: files, later: timer.later) { _, answered in QuitAtOnce(answered) }
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow() + WaitingRequestsTests.wait(1, kind: 65, body: saveBody("a.csv", size: 0)))
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "Quit did not wait for a save without a slot.")
                for _ in 0..<2 {
                    try MainLoop.wait { timer.isSet }
                    try timer.fire()
                }
                // The guard asks next. The app decides nothing, so the quit ends as usual.
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [false] && host.waiting.count == 1, "A save that was given up still held the quit.")
            }
        },
        Case("WindowOwnershipModelTests.aWaitingSaveKeepsItsWindow") {
            for closes in [false, true] {
                try ServiceTableTests.recording(.files) { host in
                    host.apply(twoDocuments())
                    let files = try require(host.fileService, "Missing file service.")
                    let entry = try require(FileEntry.open("host/tests/corpus/todos-declarations.bin").file, "Missing save fixture.")
                    let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save token.")
                    defer { host.pageHandles.releaseUnsent(box) }
                    let panels = NotedFilePanels(NativeFilePanels())
                    files.filePanels = panels
                    let active = try require(host.activeWindow, "No window is active.")
                    let asked = try require(host.documentWindows.first { $0 !== active }, "There is no other window.")
                    host.eventWindow = asked
                    host.apply([0] + WaitingRequestsTests.wait(1, kind: 65, handles: [RocBoxU64.value(of: box)], body: saveBody("a.csv", size: entry.size)))
                    host.eventWindow = nil
                    if closes { host.apply([0] + AlertTests.remove(asked === host.documentWindows[0] ? 10 : 20)) }
                    host.apply([0] + WaitingRequestsTests.send(1, as: 9))
                    try MainLoop.wait { !panels.saves.isEmpty }
                    try check(host.eventWindow == nil && panels.saves.last?.window === (closes ? active : asked).window,
                              closes ? "A save whose window has closed has no panel over the active one." : "The panel is over a window where nobody asked for it.")
                    panels.saves.last?.panel.cancel(nil)
                    try MainLoop.wait { !files.hasSaveWork }
                }
            }
        },
        Case("WindowOwnershipModelTests.guardedQuitRoutesToEditedWindowTest") {
            var run = QuitWalk()
            run.perform("guard", 1)
            run.perform("edited", 2)
            run.perform("quit", 0)
            try check(run.target == 2 && run.decision == "later", "Guarded quit targeted the clean key window.")
            run.perform("cancel", 0)
            run.perform("edited", 1)
            run.perform("quit", 0)
            try check(run.target == 1, "An edited key window should come first.")
        },
        Case("WindowOwnershipModelTests.guardWithNoHandlerQuitsTest") {
            try AlertTests.withHost { host in
                host.apply([0, 25, 1] + AlertTests.elem("ui-window", 1, in: 0))
                try check(host.shouldTerminate(keyWindow: nil) == .terminateNow && !host.canTurn(),
                          "A guard with no close handler held quit.")
            }
        },
        Case("WindowOwnershipModelTests.secondQuitUnderAlertTest") {
            let alert = AlertTests.alert("Save?", id: 20, in: 1)
            try ServiceTableTests.recording(.files, firstEventBatch: [0] + alert) { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                try MainLoop.wait { host.primaryWindow.drivenAlert != nil }
                try check(host.shouldTerminate(keyWindow: nil) == .terminateCancel,
                          "A second quit scheduled an extra close handler.")
                try check(!host.shouldClose(host.primaryWindow.window) && replies.isEmpty,
                          "A close under the alert reached Roc or cancelled quit.")
                host.apply([0] + AlertTests.remove(20))
                try check(replies == [false], "Dismissal without a save or decision did not cancel held quit.")
            }
        },
        Case("WindowOwnershipModelTests.continueAfterHeldQuitTest") {
            try ServiceTableTests.recording(.files) { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                host.apply([0] + appCommand(.continueQuit) + appCommand(.cancel))
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true] && host.shouldTerminate(keyWindow: nil) == .terminateNow,
                          "The app's answer did not end the quit: \(replies), \(host.lifecycle), waiting \(host.quitWait.isWaiting).")
            }
        },
        Case("WindowOwnershipModelTests.closeArrivesDuringBatchTest") {
            try AlertTests.withHost { host in
                host.apply([0] + declaredWindow())
                host.turnQueue.beginApply()
                let allowed = host.shouldClose(host.primaryWindow.window)
                host.turnQueue.endApply()
                try check(!allowed && AlertTests.events.isEmpty && host.turnQueue.queued.count == 1,
                          "A close request reentered an applying batch.")
                host.drain()
                try check(AlertTests.events == [closeEvent], "The deferred close did not deliver once.")
                host.turnQueue.beginApply()
                _ = host.shouldClose(host.primaryWindow.window)
                host.turnQueue.endApply()
                // Reuse the wire node and listener IDs for a fresh declaration.
                host.apply([0] + AlertTests.remove(1) + declaredWindow())
                host.drain()
                try check(AlertTests.events == [closeEvent], "An old close reached the replacement window.")
            }
        },
        Case("WindowOwnershipModelTests.nativeTerminateLaterRunsTheCloseCallback") {
            try AlertTests.withHost(deferredWindow: false) { host in
                let app = AppDelegate(spec: nil)
                app.host = host
                let application = NSApplication.shared
                let previous = application.delegate
                application.delegate = app
                defer { application.delegate = previous }
                host.replyToTermination = { application.reply(toApplicationShouldTerminate: $0) }
                host.apply([0, 25, 1] + declaredWindow())
                // The close handler declines without opening a sheet. The reply must
                // make it out through AppKit's modal termination run loop.
                application.terminate(nil)
                try check(AlertTests.events == [QueuedEvent(node: 1, handler: 90, payload: Array("quit".utf8))] && !host.lifecycle.terminationPending && host.canTurn(),
                          "A real terminateLater did not run the close handler and resume.")
            }
        },
        Case("WindowOwnershipModelTests.nativeQuitUnderASheetAsksTheApp", process: .own) {
            try withNativeQuit { host, quits in
                host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0) + AlertTests.elem("ui-text-field", 11, in: 10)
                    + listener(11, handler: 12, type: "input"))
                let sheet = try require(host.primaryWindow.sheets.ordered.first, "Missing the sheet.")
                try MainLoop.wait { host.primaryWindow.window.attachedSheet === sheet.content.window }
                try check(quits.ask() == .terminateNow && quits.calls == 0, "A sheet that nobody touched stopped the quit.")
            }
            try withNativeQuit { host, quits in
                host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0) + AlertTests.elem("ui-text-field", 11, in: 10)
                    + listener(11, handler: 12, type: "input"))
                let sheet = try require(host.primaryWindow.sheets.ordered.first, "Missing the sheet.")
                try MainLoop.wait { host.primaryWindow.window.attachedSheet === sheet.content.window }
                host.dispatch("input", at: host.node(11), text: "Ada")
                let reply = quits.ask()
                try check(reply == .terminateCancel && quits.calls == 1 && host.canTurn(),
                          "With text in a sheet the app answered \(reply.map { Int($0.rawValue) } ?? -1), and called the person \(quits.calls) times.")
                try check(host.primaryWindow.window.attachedSheet === sheet.content.window && !host.lifecycle.terminationPending,
                          "The refused quit took the sheet away.")
            }
        },
        Case("WindowOwnershipModelTests.whatThePersonPutsInASheetKeepsTheApp") {
            try withSheet { host in
                host.dispatch("change", at: host.node(15), text: "0")
                host.dispatch("change", at: host.node(16), flag: true)
                try check(host.shouldTerminate(keyWindow: nil) == .terminateNow, "A look at another tab stopped the quit.")
            }
            try withSheet { host in
                try check(host.menuMirror.dispatch(host.node(14), "change"), "The menu item was not heard.")
                try check(host.shouldTerminate(keyWindow: nil) == .terminateCancel && host.canTurn(), "The app quit over a checked menu item.")
            }
            try withSheet { host in
                host.node(12).listeners["drop"] = (handler: 90, kind: 2, policies: 0)
                host.deliverFiles(withoutAccessTo: ["host/tests/corpus/todos-declarations.bin"], type: "drop", at: host.node(12))
                try MainLoop.wait { host.pending.posted == 0 }
                try check(host.shouldTerminate(keyWindow: nil) == .terminateCancel && host.canTurn(), "The app quit over a dropped file.")
            }
        },
        Case("WindowOwnershipModelTests.specQuitUnderAnAlertIsTheNativeOne", process: .own) {
            var answers: Set<Bool> = []
            let alerts = [("informational", ["OK"]), ("informational", ["Reset"]), ("warning", ["Delete", "Cancel"]), ("critical", ["OK"])]
            for (style, buttons) in alerts {
                try withNativeQuit { host, quits in
                    var alert = AlertTests.elem("ui-alert", 50, in: 0) + AlertTests.text("Question", 51, in: 50)
                    alert += AlertTests.attr("style", style, at: 50)
                    for (index, title) in buttons.enumerated() {
                        alert += AlertTests.button(title, index == 1 ? "cancel" : "normal", UInt32(52 + 2 * index), in: 50)
                    }
                    host.apply([0] + alert)
                    let owner = host.primaryWindow
                    try MainLoop.wait { owner.window.attachedSheet != nil }
                    let refuses = quits.ask() == nil
                    answers.insert(refuses)
                    try check(owner.drivenAlertRefusesQuit == refuses,
                              "AppKit \(refuses ? "refuses" : "allows") a quit under a \(style) alert with \(buttons), and a spec does not.")
                }
            }
            try check(answers == [true, false], "Every alert answered a quit alike.")
        },
        Case("WindowOwnershipModelTests.appEndsUnderAnAlert", process: .own) {
            try withNativeQuit { host, quits in
                host.apply([0] + AlertTests.alert("Question", id: 50))
                try MainLoop.wait { host.primaryWindow.window.attachedSheet != nil }
                try check(quits.ask() == nil, "AppKit asked the app under an alert.")
                host.terminateApplication = { NSApplication.shared.terminate(nil) }
                host.lifecycleCommands.append(.continueQuit)
                host.settleWindowLifecycle()
                try MainLoop.wait { quits.last != nil }
            }
        },
    ]

    /// Hears whether AppKit asks the app about a quit, and never lets it end the tests.
    @MainActor private final class NativeQuits: NSObject, NSApplicationDelegate {
        let host: Host
        private(set) var last: NSApplication.TerminateReply?
        var calls = 0

        init(_ host: Host) { self.host = host }

        /// The app's answer to a real quit, or nil if AppKit refused it.
        func ask() -> NSApplication.TerminateReply? {
            last = nil
            NSApplication.shared.terminate(nil)
            return last
        }

        func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
            last = host.shouldTerminate(keyWindow: app.keyWindow)
            return .terminateCancel
        }
    }

    /// A sheet with a drop zone, a menu with a checked item, a tab bar and a section.
    private static func withSheet(_ run: (Host) throws -> Void) throws {
        try ServiceTableTests.recording(.files) { host in
            ServiceTableTests.answersOnly = false
            var batch: [UInt8] = [0]
            batch += AlertTests.elem("ui-sheet", 10, in: 0)
            batch += AlertTests.elem("ui-vstack", 11, in: 10)
            batch += AlertTests.elem("ui-drop-zone", 12, in: 11)
            batch += AlertTests.elem("ui-menu-button", 13, in: 11)
            batch += AlertTests.elem("ui-menu", 17, in: 13)
            batch += AlertTests.elem("ui-menu-item", 14, in: 17)
            batch += AlertTests.attr("title", "Favorite", at: 14)
            batch += AlertTests.attr("checked", "false", at: 14)
            batch += listener(14, handler: 91, type: "change")
            batch += AlertTests.elem("ui-segmented", 15, in: 11)
            batch += AlertTests.attr("tabs", "true", at: 15)
            batch += listener(15, handler: 92, type: "change")
            batch += AlertTests.elem("ui-disclosure", 16, in: 11)
            batch += listener(16, handler: 93, type: "change")
            host.apply(batch)
            try run(host)
        }
    }

    private static func withNativeQuit(_ run: (Host, NativeQuits) throws -> Void) throws {
        try AlertTests.withHost { host in
            host.primaryWindow.sheetPresenter = NativeSheets()
            host.primaryWindow.window.makeKeyAndOrderFront(nil)
            defer { host.primaryWindow.window.orderOut(nil) }
            let quits = NativeQuits(host), previous = NSApplication.shared.delegate
            NSApplication.shared.delegate = quits
            defer { NSApplication.shared.delegate = previous }
            host.callForPerson = { quits.calls += 1 }
            try run(host, quits)
        }
    }

    private static let closeEvent = QueuedEvent(node: 1, handler: 90, payload: Array("close".utf8))

    private static func declaredWindow() -> [UInt8] {
        AlertTests.elem("ui-window", 1, in: 0) + listener(1, handler: 90, type: "close-request")
    }

    private static func saveBody(_ name: String, size: UInt64) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putU64(&body, 0)
        Wire.putU64(&body, size)
        Wire.putStr(&body, name)
        return body
    }

    private static func appCommand(_ command: WindowLifecycle.Command) -> [UInt8] {
        ServiceTableTests.command(command.rawValue, body: [])
    }

    /// An alert whose reader quits anyway.
    private final class QuitAtOnce: QuitAlert {
        init(_ answered: @escaping @MainActor (QuitNotice.Choice?) -> Void) {
            MainActorHop.post { answered(.quitAnyway) }
        }

        func update(_ notice: QuitNotice) {}
        func end() {}
    }

    @MainActor private final class ButtonAction: NSObject {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
        @objc func pressed() { body() }
    }

    private static func cancelListener(_ node: UInt32, handler: UInt32) -> [UInt8] {
        listener(node, handler: handler, type: "cancel")
    }

    static func listener(_ node: UInt32, handler: UInt32, type: String) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, node)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, type)
        bytes.append(0)
        Wire.putU32(&bytes, 0)
        return bytes
    }

    private static func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [],
                            in window: NSWindow) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters,
                                     isARepeat: false, keyCode: code), "Could not create a native key event.")
    }

    @MainActor private final class Window {
        let alerts = AlertPresentations()
        /// This queue stands in for AppKit's beginSheet/endSheet calls.
        var queue: [Int] = []
    }

    @MainActor private final class SheetWalk {
        let windows = [1: SheetPresentations(), 2: SheetPresentations()]
        var live: Set<Int> = [1, 2]
        var slots: [Int: (owner: Int, entry: SheetPresentations.Entry)] = [:]
        var ids: [UInt64] = [0]
        var queue = TurnQueue()
        var pending: Set<Int> = []
        var lastCancel = 0
        var lastKey = 0
        var keyOwner = 0
        var syncPending = false
        var staleCompletion = false
        var ends: [ItfValue] = []

        func end(owner: Int, id: Int) -> ItfValue {
            .record(["owner": .int(owner), "sheet": .int(id)])
        }

        func mount(_ slot: Int, owner: Int) {
            let book = windows[owner]!
            _ = NSApplication.shared
            let window = HostWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let entry = book.mount(Node(.element("ui-sheet")), content: WindowHost(window))
            ids.append(entry.id)
            let index = ids.count - 1
            entry.end = { [weak self, weak book, id = entry.id] in
                guard let self, let book else { return }
                if book.completed(id) { staleCompletion = true }
                ends.append(end(owner: owner, id: index))
            }
            slots[slot] = (owner, entry)
            syncPending = true
            lastCancel = 0
        }

        func begin() {
            for book in windows.values { book.synchronize { _ in } }
            syncPending = false
            lastCancel = 0
            lastKey = 0
        }

        func active(_ owner: Int) -> Int {
            windows[owner]?.drivenSheet.flatMap { ids.firstIndex(of: $0.id) } ?? 0
        }

        func cancel(owner: Int, id: Int) {
            lastCancel = 0
            guard id > 0, active(owner) == id, pending.insert(id).inserted else { return }
            queue.beginApply()
            _ = queue.send(QueuedEvent(node: UInt32(id), handler: 0, payload: [], sheetID: ids[id]))
            queue.endApply()
        }

        func dispatch(_ id: Int) {
            lastCancel = 0
            guard pending.remove(id) != nil else { return }
            var events: [QueuedEvent] = []
            while let event = queue.drain() {
                if event.node == UInt32(id) {
                    if windows.values.contains(where: { $0.entry(id: ids[id]) != nil }) { lastCancel = id }
                } else {
                    events.append(event)
                }
            }
            for event in events { queue.enqueue(event) }
        }

        func unmount(_ slot: Int) {
            let (owner, entry) = slots.removeValue(forKey: slot)!
            windows[owner]!.unmount([entry], deferTeardown: { _, _ in false }, discardNodes: {})
            syncPending = true
            lastCancel = 0
            lastKey = 0
        }

        func close(_ owner: Int) {
            let book = windows[owner]!
            if !book.ordered.isEmpty { syncPending = true }
            book.unmount(book.ordered, deferTeardown: { _, _ in false }, discardNodes: {})
            slots = slots.filter { $0.value.owner != owner }
            live.remove(owner)
            ends.append(end(owner: owner, id: 0))
            if keyOwner == owner { keyOwner = 0 }
            lastCancel = 0
            lastKey = 0
        }

        func keyDown(owner: Int, target: Int) {
            keyOwner = owner
            lastKey = target == active(owner) ? target + 1 : 0
        }

        var observed: ItfValue {
            let state = (0..<3).map { slot -> ItfValue in
                let entry = slots[slot]
                let owner = entry?.owner ?? 0
                let id = entry.flatMap { ids.firstIndex(of: $0.entry.id) } ?? 0
                let phase = id == 0 ? "Retired" : active(owner) == id ? "Attached" : "Waiting"
                return .record(["owner": .int(owner), "id": .int(id), "phase": .text(phase),
                                "submitted": .bool(entry?.entry.submitted ?? false)])
            }
            return .record([
                "sheets": .list(state), "live": .set(Set(live.map(ItfValue.int))),
                "mounted": .set(Set(slots.keys.map(ItfValue.int))), "sequence": .int(ids.count - 1),
                "pending": .set(Set(pending.map(ItfValue.int))), "ends": .list(ends),
                "lastCancel": .int(lastCancel), "lastKey": .int(lastKey), "keyOwner": .int(keyOwner),
                "keySheet": .int(active(keyOwner)), "syncPending": .bool(syncPending),
            ])
        }
    }

    @MainActor private final class Walk {
        let windows = [1: Window(), 2: Window()]
        let sheets = SheetWalk()
        let ownership = OwnershipWalk()
        var slots: [Int: (owner: Int, entry: AlertPresentations.Presentation)] = [:]
        var presentations: [UInt64] = [0]
        var old: [Int: (slot: Int, owner: Int, node: Node)] = [:]
        var clicks = [0]
        var retired = false
        var staleCallback = false
        var lastDelivery = 0
        var syncPending = false

        deinit {
            MainActor.assumeIsolated {
                for (_, info) in old { info.node.removeAllChildren() }
            }
        }

        func mount(_ slot: Int, owner: Int) {
            let node = Node(.element("ui-alert"))
            node.append(Node(.element("ui-alert-button")))
            let entry = windows[owner]!.alerts.mount(node)
            add(slot, owner: owner, entry: entry)
            syncPending = true
        }

        private func add(_ slot: Int, owner: Int, entry: AlertPresentations.Presentation) {
            slots[slot] = (owner, entry)
            presentations.append(entry.id)
            old[presentations.count - 1] = (slot, owner, entry.node)
            clicks.append(0)
            lastDelivery = 0
        }

        func sync() {
            for owner in windows.keys.sorted() {
                let window = windows[owner]!
                window.alerts.synchronize { entry, _ in
                    let slot = slots.first { $0.value.entry.node === entry.node }!.key
                    if slots[slot]?.entry !== entry {
                        add(slot, owner: owner, entry: entry)
                    }
                    let id = presentations.firstIndex(of: entry.id)!
                    window.queue.append(id)
                    entry.endSheet = { [weak self, weak window, weak node = entry.node, nativeID = entry.id] in
                        guard let self, let window, let node else { return }
                        if window.alerts.choose(node, id: nativeID, index: 0) { staleCallback = true }
                        window.queue.removeAll { $0 == id }
                    }
                }
            }
            lastDelivery = 0
            syncPending = false
        }

        func choose(_ slot: Int, id: Int) {
            lastDelivery = 0
            // A callback may be stale, but AppKit cannot answer a live queued
            // sheet behind the currently visible one.
            let previous = old[id].flatMap { $0.slot == slot ? ($0.owner, $0.node) : nil }
            let target = slots[slot].map { ($0.owner, $0.entry.node) } ?? previous
            guard let (owner, node) = target, id > 0 else { return }
            let window = windows[owner]!
            if window.queue.contains(id), window.queue.first != id { return }
            if window.alerts.choose(node, id: presentations[id], index: 0) {
                window.queue.removeAll { $0 == id }
            }
        }

        func dispatch(_ slot: Int, id: Int) {
            lastDelivery = 0
            let previous = old[id].flatMap { $0.slot == slot ? ($0.owner, $0.node) : nil }
            let target = slots[slot].map { ($0.owner, $0.entry.node) } ?? previous
            guard let (owner, node) = target, id > 0 else { return }
            let alerts = windows[owner]!.alerts
            let answer = alerts.answer(node, id: presentations[id])
            alerts.finishAnswer(node, id: presentations[id])
            if answer.button != nil {
                clicks[id] += 1
                lastDelivery = id
                syncPending = true
            }
        }

        func unmount(_ slot: Int) {
            let (owner, entry) = slots.removeValue(forKey: slot)!
            windows[owner]!.alerts.unmount(entry.node)
            syncPending = true
            lastDelivery = 0
        }

        func retire() {
            for owner in sheets.live.sorted() { sheets.close(owner) }
            sheets.syncPending = false
            for window in windows.values { window.alerts.retire() }
            slots.removeAll()
            retired = true
            syncPending = false
            lastDelivery = 0
        }

        func unmountOwner(_ owner: Int) {
            sheets.close(owner)
            windows[owner]?.alerts.retire()
            slots = slots.filter { $0.value.owner != owner }
            lastDelivery = 0
        }

        func phase(_ slot: Int) -> String {
            guard let (owner, entry) = slots[slot] else { return "" }
            switch entry.phase {
            case .waiting: return "Waiting"
            case .submitted: return windows[owner]!.queue.first == presentations.firstIndex(of: entry.id) ? "OnScreen" : "Waiting"
            case .answering, .answered: return "Answered"
            }
        }

        var observed: ItfValue {
            let alerts = (0..<3).map { slot -> ItfValue in
                let entry = slots[slot]?.entry
                return .record([
                    "owner": .int(slots[slot]?.owner ?? 0),
                    "id": .int(entry.flatMap { presentations.firstIndex(of: $0.id) } ?? 0),
                    "phase": .text(phase(slot)),
                    "submitted": .bool(entry.map { $0.phase != .waiting } ?? false),
                    "pending": .bool(entry?.phase == .answering),
                ])
            }
            return .record(["alerts": .list(alerts), "sequence": .int(presentations.count - 1),
                            "clicks": .list(clicks.map(ItfValue.int)), "retired": .bool(retired),
                            "lastDelivery": .int(lastDelivery), "syncPending": .bool(syncPending),
                            "sheet": sheets.observed, "quit": quit.observed, "ownership": ownership.observed])
        }

        var quit = QuitWalk()

        func perform(_ step: ItfTrace.State) throws {
            var picks = step.picks
            func int(_ name: String) throws -> Int {
                guard let value = picks.removeValue(forKey: name)?.int else { throw ItfProblem("Missing \(name)") }
                return value
            }
            func bool(_ name: String) throws -> Bool {
                guard case .bool(let value)? = picks.removeValue(forKey: name) else { throw ItfProblem("Missing \(name)") }
                return value
            }
            func mode() throws -> WindowOwnership.Mode {
                switch picks.removeValue(forKey: "mode") {
                case .text("Bare"): return .bare
                case .text("SingleWindow"): return .singleWindow
                case .text("MultiWindow"): return .multiWindow
                default: throw ItfProblem("Invalid window mode.")
                }
            }
            switch step.action {
            case "init": break
            case "changeQuit":
                guard case .text(let op)? = picks.removeValue(forKey: "op") else {
                    throw ItfProblem("Missing the quit operation.")
                }
                quit.perform(op, try int("owner"))
            case "mountAlert": mount(try int("alert"), owner: try int("owner"))
            case "sync": sync()
            case "chooseButton": choose(try int("alert"), id: try int("presentation"))
            case "dispatchAnswer": dispatch(try int("alert"), id: try int("presentation"))
            case "unmountAlert": unmount(try int("alert"))
            case "retire": retire()
            case "mountSheet": sheets.mount(try int("slot"), owner: try int("owner"))
            case "beginSheet": sheets.begin()
            case "cancelOperation": sheets.cancel(owner: try int("owner"), id: try int("id"))
            case "dispatchCancel": sheets.dispatch(try int("id"))
            case "unmountSheet": sheets.unmount(try int("slot"))
            case "unmountOwner": unmountOwner(try int("owner"))
            case "keyDown": sheets.keyDown(owner: try int("owner"), target: try int("target"))
            case "startWindows": try ownership.perform(.start(mode()))
            case "selectMode": try ownership.perform(.selectMode(mode()))
            case "mountWindow": try ownership.perform(.mount(int("declaration")))
            case "unmountWindow": try ownership.perform(.unmount(int("declaration")))
            case "windowDidBecomeMain": try ownership.perform(.activate(int("declaration")))
            case "resignMain": try ownership.perform(.resign(int("declaration")))
            case "close": try ownership.perform(.close(int("declaration")))
            case "queueNewTab": try ownership.perform(.newTab(int("declaration"), correctGeneration: bool("correctGeneration")))
            case "dispatchWindowEvent", "dispatchActivate": try ownership.perform(.dispatch)
            case "setWindowEdited": try ownership.perform(.edited(int("declaration"), bool("edited")))
            case "setWindowHidden": try ownership.perform(.hidden(int("declaration"), bool("hidden")))
            case "sheet": try ownership.perform(.sheet(int("declaration"), bool("show")))
            case "typeInSheet": try ownership.perform(.type(int("declaration")))
            case "alert": try ownership.perform(.alert(int("declaration"), bool("show")))
            case "dirtyWindow": try ownership.perform(.dirty(int("declaration")))
            case "syncWindows": try ownership.perform(.sync)
            case "guardQuit": try ownership.perform(.guardQuit(bool("guarded")))
            case "quit": try ownership.perform(.quit)
            case "dispatchQuit": try ownership.perform(.dispatchQuit)
            case "cancelQuit": try ownership.perform(.cancelQuit)
            case "continueQuit": try ownership.perform(.continueQuit(int("declaration")))
            case "continueLater": try ownership.perform(.continueLater)
            case "quitAnyway": try ownership.perform(.quitAnyway)
            case "editWindow": try ownership.perform(.edit(int("declaration")))
            case "settleWindows": try ownership.perform(.settle)
            case "reload": try ownership.perform(.reload)
            default: throw ItfProblem("Unknown alert action \(step.action)")
            }
            try check(picks.isEmpty && !staleCallback && !sheets.staleCompletion, "Unexpected picks or cancellation callback in \(step.action).")
        }
    }

    /// Real ownership and lifecycle policies, with unshown native windows.
    @MainActor private final class OwnershipWalk {
        enum Action {
            case start(WindowOwnership.Mode), selectMode(WindowOwnership.Mode)
            case mount(Int), unmount(Int), activate(Int), resign(Int), close(Int)
            case newTab(Int, correctGeneration: Bool), dispatch
            case edited(Int, Bool), hidden(Int, Bool), sheet(Int, Bool), type(Int), alert(Int, Bool)
            case dirty(Int), sync, guardQuit(Bool), quit, dispatchQuit, cancelQuit, continueQuit(Int), continueLater, quitAnyway, edit(Int), settle, reload
        }

        struct Event: Equatable {
            let kind: String
            let identity: WindowIdentity
        }

        struct Creation {
            let ordinal: Int
            let declaration: Int
            let generation: UInt64
        }

        let table = WindowOwnership()
        private(set) var lifecycle = WindowLifecycle()
        private var created: [UInt64: Creation] = [:]
        private var largestID: UInt64 = 0
        private var largestGeneration: UInt64 = 0
        private var initialMode: WindowOwnership.Mode?
        private var modeAccepted = true
        private(set) var settled = false
        private(set) var queued: [Event] = []
        private var attempted: Event?
        private(set) var delivered: Event?
        private(set) var teardown: [ItfValue] = []
        private var tearingDown = false
        private var stalePresentation = false
        private var dirtyWindows: Set<UInt64> = []
        private var dirtyBeforeSync: Set<UInt64> = []
        private(set) var measured: [UInt64] = []
        private var pendingAsk: Event?
        private(set) var decision = ""
        private(set) var target: UInt64?
        private var asked: UInt64?
        private(set) var holds = 0
        private(set) var allowed = 0
        private(set) var refused = 0

        func hasSheet(_ declaration: Int) -> Bool {
            table.windows.contains { created[$0.windowID]!.declaration == declaration && !$0.sheets.ordered.isEmpty }
        }

        var declarations: [Int] {
            table.windows.map { created[$0.windowID]!.declaration }
        }

        private func nativeWindow() -> NSWindow {
            _ = NSApplication.shared
            let native = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            native.isReleasedWhenClosed = false
            return native
        }

        private func mount(_ declaration: Int) throws {
            let owner = WindowHost(nativeWindow())
            try check(owner.windowID > largestID && owner.generation > largestGeneration,
                      "A new window reused an identity or generation.")
            largestID = owner.windowID
            largestGeneration = owner.generation
            created[owner.windowID] = Creation(ordinal: created.count + 1, declaration: declaration, generation: owner.generation)
            table.add(owner)
            try check(table.window(for: owner.window) === owner, "Native window lookup lost a mounted owner.")
            dirtyWindows.insert(owner.windowID)
            settled = false
        }

        private func recordEnd(_ kind: String, _ id: UInt64) {
            teardown.append(.record(["kind": .text(kind), "windowID": .int(ordinal(id))]))
        }

        private func remove(_ owner: WindowHost) {
            tearingDown = true
            owner.alerts.retire()
            owner.sheets.unmount(owner.sheets.ordered, deferTeardown: { _, _ in false }, discardNodes: {})
            tearingDown = false
            owner.window.delegate = nil
            owner.window.close()
            recordEnd("window", owner.windowID)
            table.remove(owner)
            dirtyWindows.remove(owner.windowID)
            settled = false
        }

        func cleanup() {
            for owner in table.windows { remove(owner) }
        }

        /// What a sync does, in its order. A sheet and an alert wait for a hidden window.
        private func follow(_ owner: WindowHost) {
            switch table.follow(owner) {
            case .stay: break
            case .hide: table.present(owner, false)
            case .show: table.present(owner, true)
            }
            guard owner.isPresented else { return }
            owner.sheets.synchronize { _ in }
            owner.alerts.synchronize { _, _ in }
        }

        private func presentSheet(_ owner: WindowHost, _ show: Bool) {
            if show && owner.sheets.ordered.isEmpty {
                let entry = owner.sheets.mount(Node(.element("ui-sheet")), content: WindowHost(nativeWindow()))
                entry.end = { [weak self, weak owner, id = entry.id] in
                    guard let self, let owner else { return }
                    if owner.sheets.completed(id) { stalePresentation = true }
                    if tearingDown { recordEnd("sheet", owner.windowID) }
                }
            } else if !show {
                owner.sheets.unmount(owner.sheets.ordered, deferTeardown: { _, _ in false }, discardNodes: {})
            }
        }

        private func presentAlert(_ owner: WindowHost, _ show: Bool) {
            if show && owner.alerts.ordered.isEmpty {
                let node = Node(.element("ui-alert"))
                let entry = owner.alerts.mount(node)
                entry.endSheet = { [weak self, weak owner, id = entry.id] in
                    guard let self, let owner else { return }
                    if owner.alerts.choose(node, id: id, index: nil) { stalePresentation = true }
                    if tearingDown { recordEnd("alert", owner.windowID) }
                }
            } else if !show {
                owner.alerts.retire()
            }
        }

        private func ordinal(_ id: UInt64?) -> Int {
            id.flatMap { created[$0]?.ordinal } ?? 0
        }

        private func owner(_ declaration: Int) throws -> WindowHost {
            try require(table.windows.first { created[$0.windowID]?.declaration == declaration }, "Missing declaration \(declaration).")
        }

        private func candidate(_ owner: WindowHost) -> WindowLifecycle.Candidate {
            .init(id: UInt64(ordinal(owner.windowID)), edited: owner.window.isDocumentEdited,
                  hasHandler: table.mode != .bare, hasSheet: owner.hasAttachedSheet,
                  hasEditedSheet: owner.sheets.ordered.contains { $0.content.wasEdited })
        }

        private func dispatch(_ event: Event) {
            attempted = event
            guard let owner = table.window(for: event.identity) else { return }
            if event.kind == "close-request", WindowLifecycle.close(candidate(owner)) != .dispatch { return }
            delivered = event
        }

        private func reply(_ allow: Bool) {
            if lifecycle.finish(allow: allow) {
                if allow { allowed += 1 } else { refused += 1 }
            }
            pendingAsk = nil
            asked = nil
            if allow {
                cleanup()
                queued.removeAll()
                settled = true
            }
        }

        private func decide() throws {
            let key = table.active.map { candidate($0).id }
            switch lifecycle.quit(key: key, windows: table.windows.map(candidate)) {
            case .now: decision = "now"
            case .cancel: decision = "cancel"
            case .blocked(let id):
                decision = "cancel"
                target = try require(table.windows.first { candidate($0).id == id }, "A removed window kept the app.").windowID
            case .ask(let id):
                let window = try require(table.windows.first { candidate($0).id == id }, "Quit targeted a removed window.")
                decision = "later"
                target = window.windowID
                pendingAsk = Event(kind: "close-request", identity: window.identity)
            }
        }

        /// The held quit goes on, with the reply that is still outstanding.
        private func decideAgain() throws {
            lifecycle.beginWriting(held: false)
            try check(lifecycle.endWriting(), "No quit was held.")
            asked = nil
            try decide()
            guard decision != "later" else { return }
            if decision == "now" { allowed += 1 } else { refused += 1 }
            reply(decision == "now")
        }

        func perform(_ action: Action) throws {
            attempted = nil
            delivered = nil
            decision = ""
            target = nil
            switch action {
            case .start(let mode):
                modeAccepted = table.selectMode(mode)
                initialMode = mode
                try mount(1)
                if mode == .multiWindow { try mount(2) }
            case .selectMode(let mode):
                modeAccepted = table.selectMode(mode)
            case .mount(let declaration):
                try mount(declaration)
            case .unmount(let declaration):
                remove(try owner(declaration))
            case .activate(let declaration):
                let window = try owner(declaration)
                if table.activate(window) { queued.append(Event(kind: "activate", identity: window.identity)) }
            case .resign(let declaration):
                table.resign(try owner(declaration))
            case .close(let declaration):
                let window = try owner(declaration)
                switch WindowLifecycle.close(candidate(window)) {
                case .native: remove(window)
                case .blocked: break
                case .dispatch: queued.append(Event(kind: "close-request", identity: window.identity))
                }
            case .newTab(let declaration, let correctGeneration):
                let window = try owner(declaration)
                let identity = correctGeneration ? window.identity
                    : WindowIdentity(windowID: window.windowID, generation: window.generation + 1)
                queued.append(Event(kind: "new-tab", identity: identity))
            case .dispatch:
                if !queued.isEmpty { dispatch(queued.removeFirst()) }
            case .edited(let declaration, let edited):
                let window = try owner(declaration)
                if edited, !window.window.isDocumentEdited { lifecycle.marked(candidate(window).id) }
                window.window.isDocumentEdited = edited
            case .hidden(let declaration, let hidden):
                let window = try owner(declaration), node = Node(.element("ui-window"))
                node.attrs = ["visibility": hidden ? "hidden" : "visible"]
                window.configure([node])
                follow(window)
            case .sheet(let declaration, let show):
                presentSheet(try owner(declaration), show)
                follow(try owner(declaration))
            case .type(let declaration):
                try require(owner(declaration).sheets.ordered.first, "No sheet to type in.").content.wasEdited = true
            case .alert(let declaration, let show):
                presentAlert(try owner(declaration), show)
                follow(try owner(declaration))
            case .dirty(let declaration):
                dirtyWindows.insert(try owner(declaration).windowID)
            case .sync:
                let waiting = Set(table.windows.filter { !$0.isPresented }.map(\.windowID))
                dirtyBeforeSync = dirtyWindows.subtracting(waiting)
                measured = table.dirtyWindows(containing: dirtyWindows).map(\.windowID)
                dirtyWindows.formIntersection(waiting)
            case .guardQuit(let guarded):
                lifecycle.guardOn = guarded
            case .quit:
                try decide()
                if decision == "now" { reply(true) } else if decision == "later" { holds += 1 }
            case .dispatchQuit:
                if let ask = pendingAsk, lifecycle.beginAsk(UInt64(ordinal(ask.identity.windowID))) {
                    pendingAsk = nil
                    dispatch(ask)
                    asked = delivered?.identity.windowID
                    if delivered == nil { reply(false) }
                }
            case .cancelQuit:
                reply(false)
            case .continueQuit(let declaration):
                let id = candidate(try owner(declaration)).id
                lifecycle.changed(id)
                lifecycle.answer(for: id)
                try perform(.continueLater)
            case .quitAnyway:
                lifecycle.quitAnyway()
            case .continueLater:
                lifecycle.pass()
                let key = table.active.map { candidate($0).id }
                if lifecycle.terminationPending, lifecycle.wouldRepeat(windows: table.windows.map(candidate)) {
                    decision = "cancel"
                    reply(false)
                } else if !lifecycle.hasToAsk(key: key, windows: table.windows.map(candidate)) {
                    decision = "now"
                    reply(true)
                } else if lifecycle.terminationPending {
                    pendingAsk = nil
                    try decideAgain()
                } else {
                    try decide()
                    if decision == "later" { holds += 1 }
                }
            case .edit(let declaration):
                let window = try owner(declaration)
                window.window.isDocumentEdited = true
                lifecycle.changed(candidate(window).id)
            case .settle:
                if table.windows.isEmpty { reply(true) }
                else {
                    let owner = table.windows.first { $0.windowID == asked }
                    if queued.isEmpty, lifecycle.shouldCancel(hasSheet: owner?.hasAttachedSheet == true, saving: false) {
                        if owner != nil { reply(false) } else { try decideAgain() }
                    }
                }
                settled = true
            case .reload:
                let reopening = declarations
                cleanup()
                reply(false)
                lifecycle.guardOn = false
                for declaration in reopening { try mount(declaration) }
            }
            try verify()
        }

        func verify() throws {
            let active = table.active
            try check((active == nil) == !table.windows.contains(where: \.isPresented), "A table with a window on the screen had no active one.")
            try check(table.hidden == table.windows.count { !$0.isPresented }, "The table lost count of its hidden windows.")
            if let active {
                try check(table.window(for: active.identity) === active && active.isPresented, "The active window was retired or hidden.")
            }
            try check(table.mode == initialMode, "The chosen mode changed after mount.")
            if settled {
                try check(lifecycle.exiting == table.windows.isEmpty, "Last-window exit disagreed with settled ownership.")
            }
            if let delivered {
                try check(table.window(for: delivered.identity) != nil, "An event reached a retired window or generation.")
            }
            try check(Set(measured) == dirtyBeforeSync && Set(measured).count == measured.count,
                      "Sync measured a clean window or skipped a dirty one.")
            try check(!stalePresentation, "Presentation teardown accepted an old native callback.")
            try check(holds == allowed + refused + (lifecycle.terminationPending ? 1 : 0), "A held quit lost or repeated a reply.")
            if decision == "later", table.windows.contains(where: { $0.window.isDocumentEdited }) {
                try check(table.windows.contains { $0.windowID == target && $0.window.isDocumentEdited },
                          "Guarded quit targeted a clean window.")
            }
        }

        private func eventValue(_ event: Event?) -> ItfValue {
            let id = ordinal(event?.identity.windowID)
            let generation = event.map { created[$0.identity.windowID]?.generation == $0.identity.generation ? id : id + 1 } ?? 0
            return .record(["kind": .text(event?.kind ?? ""), "windowID": .int(id), "generation": .int(generation)])
        }

        var observed: ItfValue {
            let mounted: [ItfValue] = table.windows.map { window in
                let id = ordinal(window.windowID)
                return .record([
                    "declaration": .int(created[window.windowID]!.declaration), "windowID": .int(id),
                    "generation": .int(id), "edited": .bool(window.window.isDocumentEdited),
                    "sheet": .bool(!window.sheets.ordered.isEmpty), "alert": .bool(!window.alerts.ordered.isEmpty),
                    "typed": .bool(window.sheets.ordered.contains { $0.content.wasEdited }),
                    "hidden": .bool(window.wantsHidden), "shown": .bool(window.isPresented),
                ])
            }
            func numbers(_ ids: Set<UInt64>) -> ItfValue {
                .set(Set(ids.map { .int(ordinal($0)) }))
            }
            func mode(_ value: WindowOwnership.Mode?) -> ItfValue {
                switch value {
                case nil: .text("")
                case .bare: .text("Bare")
                case .singleWindow: .text("SingleWindow")
                case .multiWindow: .text("MultiWindow")
                }
            }
            return .record([
                "mode": mode(table.mode), "initialMode": mode(initialMode), "modeAccepted": .bool(modeAccepted),
                "mounted": .list(mounted), "sequence": .int(created.count), "mainWindow": .int(ordinal(table.active?.windowID)),
                "activated": .int(ordinal(table.lastActivated?.windowID)), "lastMain": .int(ordinal(table.lastMain?.windowID)),
                "settled": .bool(settled), "exited": .bool(lifecycle.exiting),
                "queued": .list(queued.map { eventValue($0) }), "attempted": eventValue(attempted), "delivered": eventValue(delivered),
                "teardown": .list(teardown), "dirtyWindows": numbers(dirtyWindows), "dirtyBeforeSync": numbers(dirtyBeforeSync),
                "measured": .list(measured.map { .int(ordinal($0)) }), "guardOn": .bool(lifecycle.guardOn),
                "terminationPending": .bool(lifecycle.terminationPending), "pendingAsk": eventValue(pendingAsk),
                "asked": .int(ordinal(asked)), "last": .int(Int(lifecycle.asked ?? 0)), "answered": .set(Set(lifecycle.answered.map { .int(Int($0)) })), "passes": .bool(lifecycle.passesGuard), "acted": .bool(lifecycle.hasActed), "lost": .set([]), "decision": .text(decision), "target": .int(ordinal(target)), "holds": .int(holds),
                "allowed": .int(allowed), "refused": .int(refused),
            ])
        }
    }

    private struct QuitWalk {
        var lifecycle = WindowLifecycle()
        var mounted: Set<Int> = [1, 2]
        var edited: Set<Int> = []
        var handlers: Set<Int> = [1, 2]
        var covered: Set<Int> = []
        var key = 1
        var pending = 0
        var saving = false
        var applying = false
        var queued: [Int] = []
        var dispatched = 0
        var decision = ""
        var target = 0
        var asked = 0
        var holds = 0
        var allowed = 0
        var refused = 0
        var autoRefused = false

        func candidate(_ owner: Int) -> WindowLifecycle.Candidate {
            .init(id: UInt64(owner), edited: edited.contains(owner),
                  hasHandler: handlers.contains(owner), hasSheet: covered.contains(owner), hasEditedSheet: false)
        }

        mutating func reply(_ allow: Bool) {
            if lifecycle.finish(allow: allow) {
                if allow { allowed += 1 } else { refused += 1 }
            }
            pending = 0
            asked = 0
            if allow {
                mounted.removeAll()
                covered.removeAll()
                queued.removeAll()
            }
        }

        private mutating func decide() {
            switch lifecycle.quit(key: UInt64(key), windows: mounted.sorted().map(candidate)) {
            case .now: decision = "now"
            case .cancel, .blocked: decision = "cancel"
            case .ask(let id):
                pending = Int(id)
                target = pending
                decision = "later"
            }
        }

        /// The held quit goes on, with the reply that is still outstanding.
        private mutating func decideAgain() {
            lifecycle.beginWriting(held: false)
            guard lifecycle.endWriting() else { preconditionFailure("No quit was held.") }
            asked = 0
            decide()
            guard decision != "later" else { return }
            if decision == "now" { allowed += 1 } else { refused += 1; autoRefused = true }
            reply(decision == "now")
        }

        mutating func perform(_ op: String, _ owner: Int) {
            dispatched = 0
            decision = ""
            target = 0
            autoRefused = false
            if op == "quit" {
                decide()
                if decision == "now" { reply(true) } else if decision == "later" { holds += 1 }
                return
            }
            guard !lifecycle.exiting else { return }
            switch op {
            case "close":
                guard mounted.contains(owner) else { break }
                switch WindowLifecycle.close(candidate(owner)) {
                case .native: mounted.remove(owner)
                case .blocked: break
                case .dispatch:
                    if applying { queued.append(owner) } else { dispatched = owner }
                }
            case "guard": lifecycle.guardOn = owner != 0
            case "handler": handlers.remove(owner)
            case "edited": if edited.insert(owner).inserted { lifecycle.marked(UInt64(owner)) }
            case "key": key = owner
            case "unmount": mounted.remove(owner); covered.remove(owner)
            case "cover":
                if mounted.contains(owner) { covered.insert(owner) }
            case "uncover": covered.remove(owner)
            case "ask":
                if lifecycle.beginAsk(UInt64(pending)) {
                    let window = pending
                    pending = 0
                    if mounted.contains(window), WindowLifecycle.close(candidate(window)) == .dispatch {
                        dispatched = window
                        asked = window
                    } else { reply(false) }
                }
            case "save": saving = true
            case "saved": saving = false
            case "cancel": reply(false)
            case "reload": reply(false); lifecycle.guardOn = false
            case "continueQuit":
                if mounted.contains(owner) {
                    lifecycle.changed(UInt64(owner))
                    lifecycle.answer(for: UInt64(owner))
                }
                lifecycle.pass()
                if lifecycle.terminationPending, lifecycle.wouldRepeat(windows: mounted.sorted().map(candidate)) {
                    decision = "cancel"
                    reply(false)
                } else if !lifecycle.hasToAsk(key: UInt64(key), windows: mounted.sorted().map(candidate)) {
                    decision = "now"
                    reply(true)
                } else if lifecycle.terminationPending {
                    pending = 0
                    decideAgain()
                } else {
                    decide()
                    if decision == "later" { holds += 1 }
                }
            case "quitAnyway": lifecycle.quitAnyway()
            case "type":
                if mounted.contains(owner) {
                    edited.insert(owner)
                    lifecycle.changed(UInt64(owner))
                }
            case "fatal", "specEnd": reply(true); decision = "now"
            case "begin": applying = true
            case "end": applying = false
            case "drain":
                if !applying, !queued.isEmpty {
                    let window = queued.removeFirst()
                    if mounted.contains(window), WindowLifecycle.close(candidate(window)) == .dispatch { dispatched = window }
                }
            case "settle":
                if !applying {
                    if mounted.isEmpty { reply(true) }
                    else if queued.isEmpty, lifecycle.shouldCancel(hasSheet: !covered.isEmpty, saving: saving) {
                        if mounted.contains(asked) {
                            reply(false)
                            autoRefused = true
                        } else { decideAgain() }
                    }
                }
            default: preconditionFailure("Unknown quit action \(op)")
            }
        }

        var observed: ItfValue {
            func set(_ numbers: Set<Int>) -> ItfValue { .set(Set(numbers.map(ItfValue.int))) }
            return .record([
                "mounted": set(mounted), "edited": set(edited), "dots": set(edited),
                "handlers": set(handlers), "covered": set(covered), "guardOn": .bool(lifecycle.guardOn),
                "key": .int(key), "pending": .int(pending), "holding": .bool(lifecycle.terminationPending),
                "saving": .bool(saving), "applying": .bool(applying), "queued": .list(queued.map(ItfValue.int)),
                "dispatched": .int(dispatched), "decision": .text(decision), "target": .int(target), "asked": .int(asked),
                "last": .int(Int(lifecycle.asked ?? 0)), "answered": .set(Set(lifecycle.answered.map { .int(Int($0)) })), "passes": .bool(lifecycle.passesGuard), "acted": .bool(lifecycle.hasActed), "lost": .set([]),
                "exited": .bool(lifecycle.exiting), "holds": .int(holds), "allowed": .int(allowed),
                "refused": .int(refused), "autoRefused": .bool(autoRefused),
            ])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Walk()
        defer {
            for owner in run.sheets.live.sorted() { run.sheets.close(owner) }
            run.ownership.cleanup()
        }
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, let wanted = envelope["state"] else {
                    throw ItfProblem("Missing window ownership state")
                }
                expected = wanted.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: run.observed, stopped: true).description))
                try run.perform(step)
                try check(run.observed == wanted, "Window ownership state differs after \(step.action).")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: run.observed)
            }
        }
        return trace.states.count - 1
    }

    private struct Draws {
        private var seed: UInt64 = 23
        mutating func draw(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }
    }

    private static func quitWalk() throws {
        var random = Draws()
        func draw(_ bound: Int) -> Int { random.draw(bound) }
        let quitActions = ["quit", "continueQuit", "quitAnyway", "type", "close", "guard", "handler", "edited", "key", "unmount", "cover",
                           "uncover", "ask", "save", "saved", "cancel", "reload", "begin", "end", "drain", "settle"]
        var quits = Coverage()
        for _ in 0..<24 {
            var quit = QuitWalk()
            for _ in 0..<100 {
                let action = quitActions[draw(quitActions.count)]
                quit.perform(action, draw(3))
                quits.reach(action)
                if !quit.decision.isEmpty { quits.reach("quit, answered \(quit.decision)") }
                let pending = quit.lifecycle.terminationPending ? 1 : 0
                try check(quit.holds == quit.allowed + quit.refused + pending, "A native quit lost or repeated a reply.")
                try check(!quit.autoRefused || !quit.saving, "The quit fallback raced an active save.")
                try check(quit.dispatched == 0 || (!quit.lifecycle.exiting && !quit.covered.contains(quit.dispatched)),
                          "A close reached Roc after exit or under a sheet.")
                if quit.lifecycle.exiting { break }
            }
        }
        try quits.requireAll(quitActions + ["now", "cancel", "later"].map { "quit, answered \($0)" })
    }

    private static func windowWalk() throws {
        var random = Draws()
        func draw(_ bound: Int) -> Int { random.draw(bound) }
        var owned = Coverage()
        for _ in 0..<8 {
            try autoreleasepool { try withWindows { run in
                @MainActor func perform(_ action: OwnershipWalk.Action) throws {
                    try run.perform(action)
                    owned.reach(String(String(describing: action).prefix { $0 != "(" }))
                }
                for _ in 0..<100 {
                    let live = run.declarations
                    let declaration = draw(3) + 1
                    if live.isEmpty {
                        try perform(draw(2) == 0 ? .mount(declaration) : .settle)
                    } else if run.lifecycle.terminationPending, draw(2) == 0 {
                        try perform([.cancelQuit, .continueQuit(live[draw(live.count)]), .continueLater, .quitAnyway][draw(4)])
                    } else {
                        let owner = live[draw(live.count)]
                        if run.hasSheet(owner), draw(6) == 0 {
                            try perform(.type(owner))
                            continue
                        }
                        switch draw(19) {
                        case 0: try perform(live.contains(declaration) ? .unmount(declaration) : .mount(declaration))
                        case 1: try perform(.activate(owner))
                        case 2: try perform(.resign(owner))
                        case 3: try perform(.close(owner))
                        case 4: try perform(.newTab(owner, correctGeneration: draw(2) == 0))
                        case 5: try perform(.edited(owner, draw(2) == 0))
                        case 6: try perform(.sheet(owner, draw(2) == 0))
                        case 16, 17: try perform(.hidden(owner, draw(2) == 0))
                        case 7: try perform(.alert(owner, draw(2) == 0))
                        case 8: try perform(.dirty(owner))
                        case 9: try perform(.sync)
                        case 10: try perform(.guardQuit(draw(2) == 0))
                        case 11: try perform(.quit)
                        case 12: try perform(.dispatchQuit)
                        case 13: try perform(.reload)
                        case 14: try perform(.settle)
                        case 18: try perform(.edit(owner))
                        default: try perform(.dispatch)
                        }
                    }
                    if run.lifecycle.exiting { break }
                }
            } }
        }
        try owned.requireAll(["mount", "unmount", "activate", "resign", "close", "newTab", "edited", "hidden", "sheet", "type", "alert", "dirty",
                              "sync", "guardQuit", "quit", "dispatchQuit", "reload", "settle", "cancelQuit", "continueQuit", "continueLater", "quitAnyway", "edit", "dispatch"])
    }

    private static func sheetWalk() throws {
        var random = Draws()
        func draw(_ bound: Int) -> Int { random.draw(bound) }
        var sheets = Coverage()
        for _ in 0..<2 {
            let run = Walk()
            for _ in 0..<100 {
                let sheetSlot = draw(3)
                if run.sheets.slots[sheetSlot] == nil {
                    run.sheets.mount(sheetSlot, owner: draw(2) + 1)
                } else if draw(2) == 0 {
                    run.sheets.unmount(sheetSlot)
                }
                if draw(3) == 0 { run.sheets.begin() }
                let sheetOwner = draw(2) + 1
                let sheetID = run.sheets.active(sheetOwner)
                run.sheets.cancel(owner: sheetOwner, id: sheetID)
                sheets.reach(sheetID == 0 ? "cancel without a sheet" : "cancel a sheet")
                if draw(2) == 0 {
                    let id = draw(run.sheets.ids.count)
                    sheets.reach(run.sheets.pending.contains(id) ? "dispatch a cancel" : "dispatch nothing")
                    run.sheets.dispatch(id)
                }
                try check(!run.sheets.staleCompletion, "Teardown accepted a stale sheet completion.")
                let slot = draw(3)
                if let (owner, entry) = run.slots[slot] {
                    let id = try require(run.presentations.firstIndex(of: entry.id), "Missing presentation")
                    let step = draw(5)
                    sheets.reach(["unmount", "choose", "dispatch", "sync", "an old answer"][step])
                    switch step {
                    case 0: run.unmount(slot)
                    case 1: run.choose(slot, id: id)
                    case 2: run.dispatch(slot, id: id)
                    case 3:
                        if run.syncPending { run.sync() }
                    default:
                        let old = draw(run.presentations.count)
                        run.choose(slot, id: old); run.dispatch(slot, id: old)
                    }
                    let active = run.windows[owner]!.alerts.ordered
                    try check(run.windows[owner]!.queue.allSatisfy { queued in
                        active.contains { run.presentations[queued] == $0.id && $0.phase == .submitted }
                    }, "A queued sheet lost its owner.")
                } else {
                    run.mount(slot, owner: draw(2) + 1)
                }
                if !run.syncPending {
                    try check(run.slots.values.allSatisfy { $0.entry.phase != .waiting && $0.entry.phase != .answered },
                              "Sync left a mounted alert unsubmitted.")
                }
                try check(run.clicks.allSatisfy { $0 <= 1 } && !run.staleCallback, "An alert produced a stale or duplicate answer.")
            }
            run.retire()
            try check(run.windows.values.allSatisfy { $0.alerts.ordered.isEmpty && $0.queue.isEmpty } && !run.staleCallback,
                      "Teardown left a live sheet or accepted a stale completion.")
        }
        try sheets.requireAll(["cancel without a sheet", "cancel a sheet", "dispatch a cancel", "dispatch nothing",
                               "unmount", "choose", "dispatch", "sync", "an old answer"])
    }
}
