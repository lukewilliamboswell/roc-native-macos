import AppKit

@MainActor
enum WindowOwnershipModelTests {
    static let model = "window_ownership"
    static let cases = alertCases + sheetCases + nativeCases + reviewCases + lifecycleCases + [
        Case("WindowOwnershipModelTests.seededWalk") { try seededWalk() },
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
        Case("WindowOwnershipModelTests.nativeSheetsQueueAndEndOnRetire") {
            try AlertTests.withHost { host in
                let owner = host.primaryWindow
                owner.showsNativeSheetsForTests = true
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
                try ServiceTableTests.wait { owner.window.attachedSheet === first }
                try check(owner.window.attachedSheet !== second, "The second sheet replaced the first.")
                let period = try key(".", code: 47, modifiers: .command, in: first)
                try check(first.performKeyEquivalent(with: period), "The attached sheet did not handle Command-period.")
                try check(AlertTests.events == [QueuedEvent(node: 10, handler: 70, payload: [])] &&
                          owner.window.attachedSheet === first, "Cancellation should deliver once and leave dismissal to Roc.")
                AlertTests.events.removeAll()
                host.apply([0] + AlertTests.remove(10))
                try ServiceTableTests.wait { owner.window.attachedSheet === second }
                try check(!owner.window.sheets.contains { $0 === first }, "A dismissed sheet remained attached.")
                host.retire()
                try ServiceTableTests.wait { owner.window.sheets.isEmpty }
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
            try ServiceTableTests.recording(.core, firstEventBatch: batch) { host in
                host.apply([0] + AlertTests.elem("ui-sheet", 10, in: 0))
                let entry = try require(host.primaryWindow.drivenSheet, "Missing sheet.")
                let leave = QueuedEvent(node: 10, handler: 20, payload: [], sheetID: entry.id)
                let enter = QueuedEvent(node: 10, handler: 21, payload: [], sheetID: entry.id)
                host.send([leave, enter], as: .hover)
                try check(host.primaryWindow.sheets.ordered.isEmpty, "The first event did not close the sheet.")
                let stack = try require(host.root.view as? NSStackView, "Missing owner stack.")
                try check(stack.arrangedSubviews.contains { $0 === host.node(2).view },
                          "Dropping the final event skipped the owner layout.")
                var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 32)
                let count = roc_test_engine_calls(&calls, calls.count)
                try check(calls.prefix(count).filter { $0 == ROC_TEST_EVENT }.count == 1,
                          "The stale enter event ran after sheet retirement.")
            }
        },
        Case("WindowOwnershipModelTests.focusRefFromAListRowStaysInTheAttachedSheet") {
            try AlertTests.withHost { host in
                let owner = host.primaryWindow
                owner.showsNativeSheetsForTests = true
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
                try ServiceTableTests.wait { owner.window.attachedSheet === sheet.window }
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
                try ServiceTableTests.wait { exits == 1 }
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
                try ServiceTableTests.wait { exits == 1 }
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
                host.apply([0] + AlertTests.remove(1))
                try ServiceTableTests.wait { !replies.isEmpty }
                try check(replies == [true] && !host.canTurn(), "Unmounting a held window failed to reply once.")
            }
        },
        Case("WindowOwnershipModelTests.guardedQuitCancelRepliesFalseTest") {
            try ServiceTableTests.recording(.core) { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                host.apply([0] + appCommand(.cancel) + appCommand(.cancel))
                try check(replies == [false] && !host.lifecycle.terminationPending && host.canTurn(),
                          "Cancel did not consume exactly one held reply.")
                try ServiceTableTests.wait { host.pending.posted == 0 }
                try check(!host.lifecycle.terminationPending, "A cancelled close request started another hold.")
            }
        },
        Case("WindowOwnershipModelTests.savePanelCancellationReleasesHeldQuit") {
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing save service.")
                let window = host.primaryWindow.window
                let entry = try require(host.fileEntry("host/tests/corpus/todos-declarations.bin"), "Missing save fixture.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing save token.")
                defer { host.pageHandles.releaseUnsent(box) }
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, entry.size)
                Wire.putStr(&body, "Quit export")
                let save = ServiceTableTests.command(107, handles: [RocBoxU64.value(of: box)], body: body)
                var replies: [Bool] = []
                var panel: NSSavePanel?
                host.replyToTermination = { replies.append($0) }
                files.didShowSavePanel = { panel = $0 }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                // The alert answer starts a save command before the ask settles.
                host.post { host.apply([0] + save) }
                try ServiceTableTests.wait { panel?.sheetParent === window && host.pending.posted == 0 }
                try check(host.lifecycle.terminationPending && files.hasSaveWork && replies.isEmpty,
                          "Quit was cancelled in the gap before the save panel attached.")
                panel?.cancel(nil)
                try ServiceTableTests.wait { !replies.isEmpty }
                try check(replies == [false] && !files.hasSaveWork && host.canTurn(),
                          "Dismissing the native save panel without choosing a file did not cancel quit.")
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
            try ServiceTableTests.recording(.core, firstEventBatch: [0] + alert) { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                try ServiceTableTests.wait { host.primaryWindow.drivenAlert != nil }
                try check(host.shouldTerminate(keyWindow: nil) == .terminateCancel,
                          "A second quit scheduled an extra close handler.")
                try check(!host.shouldClose(host.primaryWindow.window) && replies.isEmpty,
                          "A close under the alert reached Roc or cancelled quit.")
                host.apply([0] + AlertTests.remove(20))
                try check(replies == [false], "Dismissal without a save or decision did not cancel held quit.")
            }
        },
        Case("WindowOwnershipModelTests.quitNowAfterHeldQuitTest") {
            try ServiceTableTests.recording(.core) { host in
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0, 25, 1] + declaredWindow())
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The guard did not hold quit.")
                host.apply([0] + appCommand(.quitNow) + appCommand(.cancel))
                try ServiceTableTests.wait { !replies.isEmpty }
                try check(replies == [true] && host.shouldTerminate(keyWindow: nil) == .terminateNow,
                          "Force quit did not resolve an outstanding reply or bypass the guard.")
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
                try check(AlertTests.events == [closeEvent] && !host.lifecycle.terminationPending && host.canTurn(),
                          "A real terminateLater did not run the close handler and resume.")
            }
        },
    ]

    private static let closeEvent = QueuedEvent(node: 1, handler: 90, payload: [])

    private static func declaredWindow() -> [UInt8] {
        AlertTests.elem("ui-window", 1, in: 0) + listener(1, handler: 90, type: "close-request")
    }

    private static func appCommand(_ command: WindowLifecycle.Command) -> [UInt8] {
        ServiceTableTests.command(command.rawValue, body: [])
    }

    @MainActor private final class ButtonAction: NSObject {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
        @objc func pressed() { body() }
    }

    private static func cancelListener(_ node: UInt32, handler: UInt32) -> [UInt8] {
        listener(node, handler: handler, type: "cancel")
    }

    private static func listener(_ node: UInt32, handler: UInt32, type: String) -> [UInt8] {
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
            if windows[owner]!.alerts.dispatchAnswer(node, id: presentations[id]) != nil {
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
                            "sheet": sheets.observed, "quit": quit.observed])
        }

        var quit = QuitWalk()

        func perform(_ step: ItfTrace.State) throws {
            var picks = step.picks
            func int(_ name: String) throws -> Int {
                guard let value = picks.removeValue(forKey: name)?.int else { throw ItfProblem("Missing \(name)") }
                return value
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
            default: throw ItfProblem("Unknown alert action \(step.action)")
            }
            try check(picks.isEmpty && !staleCallback && !sheets.staleCompletion, "Unexpected picks or cancellation callback in \(step.action).")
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
        var holds = 0
        var allowed = 0
        var refused = 0
        var autoRefused = false

        func candidate(_ owner: Int) -> WindowLifecycle.Candidate {
            .init(id: UInt32(owner), edited: edited.contains(owner),
                  hasHandler: handlers.contains(owner), hasSheet: covered.contains(owner))
        }

        mutating func reply(_ allow: Bool) {
            if lifecycle.finish(allow: allow) {
                if allow { allowed += 1 } else { refused += 1 }
            }
            pending = 0
            if allow {
                mounted.removeAll()
                covered.removeAll()
                queued.removeAll()
            }
        }

        mutating func perform(_ op: String, _ owner: Int) {
            dispatched = 0
            decision = ""
            target = 0
            autoRefused = false
            if op == "quit" {
                switch lifecycle.quit(key: UInt32(key), windows: mounted.sorted().map(candidate)) {
                case .now: reply(true); decision = "now"
                case .cancel: decision = "cancel"
                case .ask(let id):
                    pending = Int(id)
                    target = pending
                    holds += 1
                    decision = "later"
                }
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
            case "edited": edited.insert(owner)
            case "key": key = owner
            case "unmount": mounted.remove(owner); covered.remove(owner)
            case "cover":
                if mounted.contains(owner) { covered.insert(owner) }
            case "uncover": covered.remove(owner)
            case "ask":
                if lifecycle.beginAsk(UInt32(pending)) {
                    let window = pending
                    pending = 0
                    if mounted.contains(window), WindowLifecycle.close(candidate(window)) == .dispatch {
                        dispatched = window
                    } else { reply(false) }
                }
            case "save": saving = true
            case "saved": saving = false
            case "cancel": reply(false)
            case "reload": reply(false); lifecycle.guardOn = false
            case "quitNow", "fatal", "specEnd": reply(true); decision = "now"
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
                        reply(false)
                        autoRefused = true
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
                "dispatched": .int(dispatched), "decision": .text(decision), "target": .int(target),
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

    private static func seededWalk() throws {
        var seed: UInt64 = 23
        func draw(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }
        let quitActions = ["quit", "quitNow", "close", "guard", "handler", "edited", "key", "unmount", "cover",
                           "uncover", "ask", "save", "saved", "cancel", "reload", "begin", "end", "drain", "settle"]
        for _ in 0..<24 {
            var quit = QuitWalk()
            for _ in 0..<100 {
                quit.perform(quitActions[draw(quitActions.count)], draw(3))
                let pending = quit.lifecycle.terminationPending ? 1 : 0
                try check(quit.holds == quit.allowed + quit.refused + pending, "A native quit lost or repeated a reply.")
                try check(!quit.autoRefused || !quit.saving, "The quit fallback raced an active save.")
                try check(quit.dispatched == 0 || (!quit.lifecycle.exiting && !quit.covered.contains(quit.dispatched)),
                          "A close reached Roc after exit or under a sheet.")
                if quit.lifecycle.exiting { break }
            }
        }
        for _ in 0..<12 {
            let run = Walk()
            for _ in 0..<150 {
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
                if draw(2) == 0 { run.sheets.dispatch(draw(run.sheets.ids.count)) }
                try check(!run.sheets.staleCompletion, "Teardown accepted a stale sheet completion.")
                let slot = draw(3)
                if let (owner, entry) = run.slots[slot] {
                    let id = try require(run.presentations.firstIndex(of: entry.id), "Missing presentation")
                    switch draw(5) {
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
    }
}
