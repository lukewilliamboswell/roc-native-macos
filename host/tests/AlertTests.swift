import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum AlertTests {
    static var events: [QueuedEvent] = []
    /// What the app does in the turn of an event. By default it does nothing.
    static var answer: ((QueuedEvent) -> [UInt8])?
    private static var answers: [RocList] = []

    static func withHost(services: ServiceRegistry = ServiceRegistry(), deferredWindow: Bool = true, nativeKeys: Bool = false,
                         _ run: (Host) throws -> Void) throws {
        // Restore cumulative test-process counters after the stub's Roc
        // buffers have been freed, before a later suite opens a capture.
        let initialHeap = pageHeap
        let initialLive = pageLive
        defer {
            pageHeap = initialHeap
            pageLive = initialLive
        }
        do {
            var stub = HostSplitTests.mountStub()
            stub.eventCommands = { node, handler, payload, out in
                MainActor.assumeIsolated {
                    let event = QueuedEvent(node: node, handler: handler, payload: payload.bytes)
                    AlertTests.events.append(event)
                    guard let batch = AlertTests.answer?(event), !batch.isEmpty else { return }
                    let reply = RocList.ownedBytes(batch)
                    AlertTests.answers.append(reply)
                    out.pointee = reply
                }
            }
            stub.eventCall = { _, _, payload in payload.releaseBytes() }
            roc_test_engine_set_results(stub)
            let host = HostSplitTests.makeHost(services: services, deferredWindow: deferredWindow, nativeKeys: nativeKeys)
            defer {
                host.stop()
                answer = nil
                for reply in answers { reply.releaseBytes() }
                answers.removeAll()
                stub.keys.releaseBytes()
                events.removeAll()
            }
            host.start()
            try run(host)
        }
        try check(pageLive.bytes == initialLive.bytes, "An alert test leaked a Roc allocation.")
    }

    static func elem(_ name: String, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    static func attr(_ name: String, _ value: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }

    static func text(_ value: String, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [10]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func setText(_ value: String, at id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [12]
        Wire.putU32(&bytes, id)
        Wire.putStr(&bytes, value)
        return bytes
    }

    private static func button(_ title: String, _ role: String, _ id: UInt32, in parent: UInt32) -> [UInt8] {
        var listen: [UInt8] = [11]
        Wire.putU32(&listen, id)
        Wire.putU32(&listen, id + 100)
        Wire.putStr(&listen, "click")
        listen.append(0)
        Wire.putU32(&listen, 0)
        return elem("ui-alert-button", id, in: parent) + attr("role", role, at: id) + text(title, id + 1, in: id) + listen
    }

    static func alert(_ message: String, id: UInt32, firstRole: String = "destructive", in parent: UInt32 = 0) -> [UInt8] {
        var batch = elem("ui-alert", id, in: parent) + text(message, id + 1, in: id)
        batch += attr("style", "warning", at: id)
        batch += attr("detail", "Read carefully.", at: id)
        batch += button("Continue", firstRole, id + 2, in: id)
        batch += button("Go Back", firstRole == "cancel" ? "normal" : "cancel", id + 4, in: id)
        return batch
    }

    static func remove(_ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [5]
        Wire.putU32(&bytes, id)
        return bytes
    }

    /// An alert whose sheet is up. `presented` gives the sheets so far.
    private static func withSheet(_ run: (Host, NSAlert, () -> [NSAlert]) throws -> Void) throws {
        try withHost { host in
            let owner = host.primaryWindow
            var presented: [NSAlert] = []
            owner.didShowNativeAlert = { presented.append($0) }
            owner.window.makeKeyAndOrderFront(nil)
            defer { owner.window.orderOut(nil) }
            host.apply([0] + alert("Delete?", id: 10))
            let sheet = try require(presented.first, "The alert did not open.")
            try MainLoop.wait { owner.window.attachedSheet === sheet.window }
            try run(host, sheet) { presented }
            host.retire()
            try MainLoop.wait { owner.window.sheets.isEmpty }
        }
    }

    static let cases: [Case] = [
        Case("AlertTests.specUsesViewlessTreeAndBlocksOutsideActions") {
            try withHost { host in
                let outside = elem("ui-button", 90, in: 0) + text("Outside", 91, in: 90)
                host.apply([0] + outside + alert("Delete?", id: 10) + alert("Waiting", id: 20))
                let owner = host.primaryWindow
                try check(owner.window.sheets.isEmpty, "A driven alert opened a native sheet.")
                try check((host.root.view as? NSStackView)?.arrangedSubviews.count == 1,
                          "A viewless alert changed the layout.")
                let expected = ["(alert \"Delete?\" :style warning", "(button \"Continue\" :role destructive)",
                                "(button \"Go Back\" :role cancel)"]
                let dump = owner.dumpWindow().joined(separator: "\n")
                try check(expected.allSatisfy(dump.contains), "The dump omitted alert content.")
                let outsideLocator = ["1", "button", "Outside"]
                for verb in ["click", "fill", "toggle", "choose", "choose-at", "select", "press", "submit", "clear",
                             "focus", "drag-divider", "files", "slide", "scroll"] {
                    let result = host.perform(.init(k: 1, verb: verb, fields: outsideLocator))
                    guard case .failed(let message, _) = result, message.contains("an alert is up") else {
                        throw CheckFailure(message: "\(verb) reached the window under the alert.", file: #filePath, line: #line)
                    }
                }
                let old = owner.alerts.ordered.first?.id
                let click = ["2", "alert", "Delete?", "button", "Go Back"]
                let alertFact = try WindowHost.accessibleAlert(host.node(10))?.get()
                let buttonFact = try WindowHost.accessibleAlert(host.node(14))?.get()
                try check(alertFact == #"(window "alert" :enabled #f)"# && buttonFact == #"(button "Go Back")"#,
                          "The detached AppKit alert did not expose its native accessibility role and button name.")
                for locator in [["1", "alert", "Delete?"], click] {
                    guard case .next = host.perform(.init(k: 2, verb: "accessible", fields: locator)) else {
                        throw CheckFailure(message: "A driven accessibility step could not read a native alert control.",
                                           file: #filePath, line: #line)
                    }
                }
                try check(owner.window.sheets.isEmpty, "Reading alert accessibility opened a sheet.")
                guard case .next = host.perform(.init(k: 2, verb: "click", fields: click)) else {
                    throw CheckFailure(message: "A scoped click did not reach an alert button.", file: #filePath, line: #line)
                }
                try check(events == [QueuedEvent(node: 14, handler: 114, payload: [])],
                          "The alert button did not send a unit click once.")
                try check(owner.alerts.ordered.first?.node.alertMessage == "Waiting" &&
                          owner.alerts.ordered.last?.id != old, "The answered alert did not rejoin the end of the queue.")
            }
        },
        Case("AlertTests.drivenHoldsFocusUntilLastDismissal") {
            try withHost { host in
                let owner = host.primaryWindow
                host.apply([0] + elem("ui-text-field", 80, in: 0) + elem("ui-text-field", 90, in: 0))
                try check(owner.focus(host.node(80)), "The opener did not receive focus.")
                host.apply([0] + alert("One", id: 10) + alert("Two", id: 20))
                var focus: [UInt8] = [18, 1]
                Wire.putU32(&focus, 90)
                var select: [UInt8] = [18, 3]
                Wire.putU32(&select, 90)
                host.apply([0] + focus)
                try check(owner.focusResponder === host.node(80).view,
                          "A focus request reached the window under a driven alert.")
                host.apply([0] + remove(10) + select)
                try check(owner.focusResponder === host.node(80).view && owner.focusSheetCount == 1,
                          "Removing one alert released the focus hold of another.")
                host.apply([0] + remove(20))
                try check(owner.focusResponder === host.node(80).view && owner.focusSheetCount == 0,
                          "An ignored request outlived the last alert.")
                host.apply([0] + alert("Again", id: 30))
                host.apply([0] + remove(30) + focus)
                try check(owner.focusResponder === host.node(90).view,
                          "A request in the dismissal turn did not reach the new control.")
            }
        },
        Case("AlertTests.criticalPrecedence", process: .own) {
            try withHost { host in
                let owner = host.primaryWindow
                var presented: [NSAlert] = []
                owner.didShowNativeAlert = { presented.append($0) }
                owner.window.makeKeyAndOrderFront(nil)
                defer { owner.window.orderOut(nil) }
                host.apply([0] + alert("Warning", id: 10))
                try MainLoop.wait { owner.window.attachedSheet === presented.first?.window }
                host.apply([0] + alert("Urgent", id: 20, firstRole: "cancel") + attr("style", "critical", at: 20))
                try check(presented.count == 2, "Missing first critical sheet.")
                try check(owner.window.attachedSheet === presented[1].window &&
                          owner.alerts.drivenAlert?.node === host.node(20),
                          "The critical sheet did not take precedence over the warning.")
                host.apply([0] + alert("Second urgent", id: 30, firstRole: "cancel") + attr("style", "critical", at: 30))
                try check(presented.count == 3, "Missing second critical sheet.")
                let top = try require(owner.window.attachedSheet, "Expected an active sheet.")
                try check(top === presented[2].window && owner.alerts.drivenAlert?.node === host.node(30),
                          "The newest critical alert should receive input in AppKit and in specs.")
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: top.windowNumber, context: nil, characters: "\r",
                                           charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
                let event = try require(key, "Expected Return.")
                try check(owner.alertKey(event), "The active critical sheet did not handle Return.")
                try MainLoop.wait { events.count == 1 }
                try check(events[0].node == 32,
                          "Return chose the wrong critical sheet or button.")
                host.retire()
                try MainLoop.wait { owner.window.sheets.isEmpty }
            }
        },
        Case("AlertTests.nativeSheetsRetireAndAnswerAfterTheBatch", process: .own) {
            try withHost { host in
                let owner = host.primaryWindow
                var presented: [NSAlert] = []
                owner.didShowNativeAlert = { presented.append($0) }
                owner.window.makeKeyAndOrderFront(nil)
                defer { owner.window.orderOut(nil) }
                host.apply([0] + alert("First", id: 10) + alert("Queued", id: 20))
                try check(presented.count == 2, "The host did not submit both AppKit alerts.")
                let first = presented[0], queued = presented[1]
                try check(first.messageText == "First" && first.informativeText == "Read carefully." && first.alertStyle == .warning,
                          "AppKit did not receive the alert text or style.")
                try check(first.buttons.map(\.keyEquivalent) == ["\r", "\u{1b}"] && first.buttons[0].hasDestructiveAction,
                          "AppKit did not receive the declared keys and destructive role.")
                try MainLoop.wait { owner.window.attachedSheet === first.window }
                try check(owner.window.attachedSheet === first.window, "The first alert was not attached to its owner.")
                host.apply([0] + remove(20))
                try check(owner.window.attachedSheet === first.window && !owner.window.sheets.contains { $0 === queued.window },
                          "Removing a queued alert disturbed the visible sheet.")
                host.apply([0] + alert("Cancel is the default", id: 30, firstRole: "cancel"))
                let cancel = try require(presented.last, "The replacement alert was not queued.")
                host.apply {
                    owner.window.endSheet(first.window, returnCode: .alertFirstButtonReturn)
                    return [0] + remove(10)
                }
                try MainLoop.wait { host.pending.posted == 0 }
                try check(events.isEmpty && owner.alerts.ordered.count == 1, "A completion raced with removal and sent a stale click.")
                try MainLoop.wait { owner.window.attachedSheet === cancel.window && host.pending.posted == 0 }
                try check(cancel.buttons.map(\.keyEquivalent) == ["\u{1b}", ""], "The first Cancel button lost Escape.")
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: 0, windowNumber: cancel.window.windowNumber, context: nil,
                                            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
                let returnEvent = try require(key, "Could not construct a Return key event.")
                try check(owner.alertKey(returnEvent), "Return did not activate the first Cancel button.")
                try check(events.isEmpty, "The click ran inside AppKit's completion.")
                try MainLoop.wait { events.count == 1 }
                try check(events == [QueuedEvent(node: 32, handler: 132, payload: [])] && presented.count == 4,
                          "Return failed to send a unit click or the mounted alert did not open again.")

                host.apply([0] + alert("Queued on retirement", id: 50))
                host.retire()
                try MainLoop.wait { owner.window.sheets.isEmpty }
                try check(owner.window.sheets.isEmpty && owner.alerts.ordered.isEmpty && events.count == 1,
                          "Reload left an active or queued sheet, or sent another click.")
            }
        },
        // One chain of questions, because AppKit takes a while to move each sheet.
        Case("AlertTests.visibleSheetFollowsThePage", process: .own) {
            try withSheet { host, sheet, presented in
                for second in 1...3 {
                    let message = "Delete \(second)?", detail = "Closing in \(second) s."
                    host.apply([0] + setText(message, at: 11) + attr("detail", detail, at: 10))
                    try check(sheet.messageText == message && sheet.informativeText == detail, "The sheet kept its old text.")
                }
                try check(host.primaryWindow.window.attachedSheet === sheet.window && presented().count == 1, "The text opened another sheet.")
                try check(sheet.buttons.map(\.keyEquivalent) == ["\r", "\u{1b}"], "The new text took the keys of the buttons.")

                // A change of the buttons takes another sheet.
                host.apply([0] + setText("Delete All", at: 13))
                try check(presented().count == 2, "The sheet kept a button that the page no longer has.")
                let next = presented()[1]
                try check(next.buttons.map(\.title) == ["Delete All", "Go Back"], "The new sheet offers \(next.buttons.map(\.title)).")
                try MainLoop.wait { host.primaryWindow.window.attachedSheet === next.window }
                try check(events.isEmpty && host.primaryWindow.focusSheetCount == 1, "The old sheet answered or let go of the focus.")

                // The app also replaces the button that the person sees.
                host.apply([0] + remove(12) + button("Delete All", "destructive", 16, in: 10))
                next.buttons[0].performClick(nil)
                try MainLoop.wait { presented().count == 3 }
                try check(events == [QueuedEvent(node: 16, handler: 116, payload: [])], "One answer gave \(events).")

                // An answer never reaches another question.
                let again = presented()[2]
                try MainLoop.wait { host.primaryWindow.window.attachedSheet === again.window }
                again.buttons[0].performClick(nil)
                host.apply([0] + setText("Delete the other?", at: 11))
                try MainLoop.wait { presented().count == 4 }
                try check(events.count == 1, "The answer to one question reached another: \(events).")
                try check(host.primaryWindow.work.inputIgnored == 1, "The answer left no trace.")
                try check(presented().last?.messageText == "Delete the other?", "The alert did not ask again.")
            }
        },
        // The page changes between a click on the first button and its turn.
        Case("AlertTests.answerIsJudgedInItsTurn") {
            let sameText = remove(12) + button("Continue", "destructive", 16, in: 10)
            let otherRole = remove(12) + button("Continue", "normal", 16, in: 10)
            let twice = remove(12) + remove(14) + button("Continue", "destructive", 16, in: 10) + button("Continue", "destructive", 18, in: 10)
            let swapped = setText("Go Back", at: 13) + attr("role", "cancel", at: 12)
                + setText("Continue", at: 15) + attr("role", "destructive", at: 14)
            let changes: [([UInt8], UInt32?)] = [
                (setText("Delete the other?", at: 11), nil), (attr("detail", "Read again.", at: 10), 12),
                (sameText, 16), (otherRole, nil), (twice, nil), (swapped, 14),
            ]
            try withHost { host in
                let owner = host.primaryWindow
                for (index, (change, heard)) in changes.enumerated() {
                    let before = owner.work.inputIgnored
                    host.apply([0] + alert("Delete?", id: 10))
                    let sheet = try require(owner.drivenAlert, "The alert is not up.")
                    let alert = host.node(10)
                    try check(owner.alerts.choose(alert, id: sheet.id, index: 0), "The sheet did not take the answer.")
                    host.apply([0] + change)
                    owner.answerAlert(alert, id: sheet.id, host: host)
                    owner.closeAlert(alert, id: sheet.id, host: host)
                    try check(events.map(\.node) == (heard.map { [$0] } ?? []), "Change \(index) sent the answer to \(events).")
                    let lost = owner.work.inputIgnored - before
                    try check(lost == (heard == nil ? 1 : 0), "Change \(index) counted \(lost) lost answers.")
                    try check(owner.drivenAlert.map { $0.id != sheet.id } == true, "The alert did not ask again.")
                    host.apply([0] + remove(10))
                    events.removeAll()
                }
            }
        },
        Case("AlertTests.reentrantRemovalSkipsUnsubmittedAlert", process: .own) {
            try withHost { host in
                let owner = host.primaryWindow
                var shown: [NSAlert] = []
                owner.didShowNativeAlert = { alert in
                    shown.append(alert)
                    if alert.messageText == "First" { host.apply([0] + remove(20)) }
                }
                defer {
                    owner.didShowNativeAlert = nil
                    for sheet in owner.window.sheets.reversed() { owner.window.endSheet(sheet) }
                    owner.window.orderOut(nil)
                }
                owner.window.makeKeyAndOrderFront(nil)
                host.apply([0] + alert("First", id: 10) + alert("Removed", id: 20))
                try check(shown.map(\.messageText) == ["First"] && owner.window.sheets.count == 1,
                          "The sync submitted an alert removed while opening the first sheet.")
                host.apply([0] + remove(10))
                try MainLoop.wait { owner.window.sheets.isEmpty }
                try check(owner.window.sheets.isEmpty && events.isEmpty, "Closing the first alert exposed an orphan or delivered a click.")
            }
        },
        Case("AlertTests.reentrantStopSkipsUnsubmittedAlert", process: .own) {
            try withHost { host in
                let owner = host.primaryWindow
                var shown: [String] = []
                owner.didShowNativeAlert = { alert in
                    shown.append(alert.messageText)
                    if alert.messageText == "First" { host.stop() }
                }
                defer {
                    owner.didShowNativeAlert = nil
                    for sheet in owner.window.sheets.reversed() { owner.window.endSheet(sheet) }
                    owner.window.orderOut(nil)
                }
                owner.window.makeKeyAndOrderFront(nil)
                host.apply([0] + alert("First", id: 10) + alert("Retired", id: 20))
                try MainLoop.wait { owner.window.sheets.isEmpty }
                try check(shown == ["First"] && owner.window.sheets.isEmpty && events.isEmpty,
                          "A retired owner submitted another sheet.")
            }
        },
        Case("AlertTests.queuedTextAndAccessibilityWithNativeFocusRecovery", process: .own) {
            try withHost { host in
                let owner = host.primaryWindow
                var shown: [NSAlert] = []
                owner.didShowNativeAlert = { shown.append($0) }
                defer { owner.window.orderOut(nil) }
                owner.window.makeKeyAndOrderFront(nil)
                host.apply([0] + elem("ui-text-field", 80, in: 0) + attr("value", "Opener", at: 80)
                    + elem("ui-text-field", 90, in: 0) + attr("value", "Fallback", at: 90))
                try check(owner.focus(host.node(80)), "The opener did not get native focus.")
                host.apply([0] + alert("Visible", id: 10) + alert("Queued", id: 20))
                try check(shown.count == 2, "The host did not submit both sheets.")
                let first = shown[0], queued = shown[1]
                try MainLoop.wait { owner.window.attachedSheet === first.window }
                try check(owner.window.attachedSheet === first.window && owner.focusSheetCount == 1,
                          "Opening the alert queue did not hold the owner's focus.")
                let initialHeight = queued.window.frame.height
                let newMessage = "This waiting alert's new message is long enough to need more room."
                host.apply([0] + setText("Future message", at: 11) + attr("detail", "Future detail.", at: 10)
                    + setText(newMessage, at: 21) + attr("detail", "New queued detail.", at: 20))
                let original = try AccessibilityProbe.window(first.window).joined(separator: "\n")
                try check(original.contains(#"(sheet "alert""#) && original.contains(#":value "Future message""#) &&
                          original.contains(#":value "Future detail.""#), "A visible alert kept its old text or lost its native sheet role.")
                host.apply([0] + remove(80) + remove(10))
                try MainLoop.wait { owner.window.attachedSheet === queued.window }
                try check(owner.window.attachedSheet === queued.window && owner.focusSheetCount == 1,
                          "AppKit did not retain the focus hold while promoting the next alert.")
                let promoted = try AccessibilityProbe.window(queued.window).joined(separator: "\n")
                try check(promoted.contains(#"(sheet "alert""#) && promoted.contains(":value " + Host.quote(newMessage))
                          && promoted.contains(#":value "New queued detail.""#), "The promoted sheet still showed its old text.")
                try check(queued.window.frame.height > initialHeight, "The promoted sheet did not lay out the updated text.")
                let accessibleButton = try AccessibilityProbe.element(queued.buttons[0]).get()
                try check(accessibleButton.hasPrefix(#"(button "Continue""#),
                          "The native alert button has the wrong accessibility role or name.")
                host.apply([0] + remove(20))
                try MainLoop.wait { owner.window.attachedSheet == nil && owner.focusResponder === host.node(90).view }
                try check(owner.window.attachedSheet == nil && owner.focusSheetCount == 0 &&
                          owner.focusResponder === host.node(90).view && events.isEmpty,
                          "The owner's native focus did not move to the next control after the final sheet closed.")
            }
        },
        Case("AlertTests.rejectsOrphanButton", fatalMessage: "ui-alert-button: expected a ui-alert parent") {
            try withHost { $0.apply([0] + button("Orphan", "normal", 1, in: 0)) }
        },
        Case("AlertTests.rejectsEmptyAlert", fatalMessage: "ui-alert: expected 1 to 3 button children, got 0") {
            try withHost { $0.apply([0] + elem("ui-alert", 1, in: 0)) }
        },
        Case("AlertTests.rejectsTwoCancelButtons", fatalMessage: "ui-alert: expected at most one cancel button") {
            try withHost { host in
                let batch = elem("ui-alert", 1, in: 0) + button("A", "cancel", 2, in: 1) + button("B", "cancel", 4, in: 1)
                host.apply([0] + batch)
            }
        },
    ]
}
