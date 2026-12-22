import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum AnnouncementsModelTests {
    static let model = "announcements"

    @MainActor
    private final class LayoutProbe: Probe {
        var onLayout: (() -> Void)?

        func layoutEnded(measured: Bool, at: UInt64) {
            let callback = onLayout
            onLayout = nil
            callback?()
        }

        func host() -> Host {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                  styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return Host(window: window, probes: Probes([self]))
        }
    }

    private struct Message: Equatable {
        let id: UInt32
        let text: String
        let politeness: Announcer.Politeness

        var value: ItfValue {
            .record(["element": .int(Int(id)), "text": .text(text), "politeness": .text(politeness.rawValue)])
        }
    }

    @MainActor
    private final class Walk {
        let announcer = Announcer()
        var posted: [Message] = []

        func endBatch() {
            announcer.endBatch { posted.append(Message(id: $0, text: $1, politeness: $2)) }
        }

        private func pick<T>(_ name: String, _ picks: [String: ItfValue], decode: (ItfValue) -> T?) throws -> T {
            try require(picks[name].flatMap(decode), "Invalid announcement pick \(name)")
        }

        func step(_ action: String, _ picks: [String: ItfValue]) throws {
            func element() throws -> UInt32 {
                try pick("element", picks) { $0.int.flatMap(UInt32.init(exactly:)) }
            }
            func word(_ name: String) throws -> String {
                try pick(name, picks) {
                    if case .text(let word) = $0 { return word }
                    return nil
                }
            }
            switch action {
            case "init": break
            case "mount":
                let kind = try require(Announcer.Kind(rawValue: word("kind")), "Invalid announcement kind")
                try announcer.mount(element(), kind)
            case "setText": try announcer.setText(element(), word("text"))
            case "setSeq":
                let seq = try pick("seq", picks) { $0.int.flatMap(UInt64.init(exactly:)) }
                try announcer.setSeq(element(), seq)
            case "setPoliteness":
                let level = try require(Announcer.Level(rawValue: word("level")), "Invalid announcement priority")
                try announcer.setPoliteness(element(), level)
            case "forget": try announcer.forget(element())
            case "endBatch": endBatch()
            case "reload": announcer.reload()
            default: throw ItfProblem("Unknown announcement action \(action)")
            }
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let walk = Walk()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let state) = envelope["state"],
                      case .list(let posted) = state["posted"] else { throw ItfProblem("Missing posted announcements") }
                let wanted: ItfValue = try .list(posted.map {
                    guard case .record(let entry) = $0 else { throw ItfProblem("Invalid posted announcement") }
                    return .record(entry.filter { ["element", "text", "politeness"].contains($0.key) })
                })
                expected = wanted.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: .list(walk.posted.map(\.value)), stopped: true).description))
                try walk.step(step.action, step.picks)
                try check(ItfValue.list(walk.posted.map(\.value)) == wanted, "Announcements differ after \(step.action).")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: .list(walk.posted.map(\.value)))
            }
        }
        return trace.states.count - 1
    }

    static let cases: [Case] = [
        Case("AnnouncementsModelTests.seqBeforeTextTest") { try event(seqFirst: true) },
        Case("AnnouncementsModelTests.textBeforeSeqTest") { try event(seqFirst: false) },
        Case("AnnouncementsModelTests.changedTwiceTest") {
            let walk = Walk()
            walk.announcer.mount(1, .statusText)
            walk.endBatch()
            walk.announcer.setText(1, "Ready")
            walk.announcer.setPoliteness(1, .assertive)
            walk.announcer.setText(1, "Done")
            walk.endBatch()
            try check(walk.posted == [Message(id: 1, text: "Done", politeness: .assertive)], "A status spoke an intermediate value.")
        },
        Case("AnnouncementsModelTests.mountWithMessageTest") {
            let walk = Walk()
            walk.announcer.mount(1, .statusText)
            walk.announcer.setText(1, "Ready")
            walk.announcer.mount(2, .announce)
            walk.announcer.setText(2, "Done")
            walk.endBatch()
            try check(walk.posted == [Message(id: 2, text: "Done", politeness: .polite)], "The wrong element spoke at mount.")
        },
        Case("AnnouncementsModelTests.forgetInSameBatchTest") {
            let walk = Walk()
            walk.announcer.mount(1, .announce)
            walk.announcer.setText(1, "Ready")
            walk.announcer.forget(1)
            walk.endBatch()
            try check(walk.posted.isEmpty, "A forgotten element spoke.")
        },
        Case("AnnouncementsModelTests.quietTest") {
            let walk = Walk()
            walk.announcer.mount(1, .statusText)
            walk.endBatch()
            walk.announcer.setText(1, "Ready")
            walk.announcer.setPoliteness(1, .quiet)
            walk.endBatch()
            walk.announcer.setPoliteness(1, .polite)
            walk.endBatch()
            try check(walk.posted.isEmpty, "A quiet status or a change of policy spoke.")
        },
        Case("AnnouncementsModelTests.seededWalk") { try seededWalk() },
        Case("AnnouncementsModelTests.hostBatchAndWindow") { try hostBatchAndWindow() },
        Case("AnnouncementsModelTests.nestedLayoutKeepsBatchOrder") { try nestedLayoutKeepsBatchOrder() },
        Case("AnnouncementsModelTests.sharedLayoutCapsEachBatch") { try sharedLayoutCapsEachBatch() },
        Case("AnnouncementsModelTests.skippedHoverStillPostsAfterLayout") { try skippedHoverStillPostsAfterLayout() },
        Case("AnnouncementsModelTests.removalAndRetirementDropPreparedMessages") { try removalAndRetirementDropPreparedMessages() },
        Case("AnnouncementsModelTests.protocolPreservesExactPaths") { try protocolPreservesExactPaths() },
        Case("AnnouncementsModelTests.positionalContainersKeepEmptySlots") { try positionalContainersKeepEmptySlots() },
    ]

    private static func event(seqFirst: Bool) throws {
        let walk = Walk()
        let announcer = walk.announcer
        announcer.mount(1, .announce)
        walk.endBatch()
        if seqFirst { announcer.setSeq(1, 1) }
        announcer.setText(1, "Done")
        if !seqFirst { announcer.setSeq(1, 1) }
        walk.endBatch()
        announcer.setSeq(1, 2)
        walk.endBatch()
        announcer.setSeq(1, 1)
        walk.endBatch()
        let message = Message(id: 1, text: "Done", politeness: .polite)
        try check(walk.posted == [message, message], "An event was lost or repeated an already spoken sequence number.")
    }

    private static func seededWalk() throws {
        let walk = Walk()
        var seed: UInt64 = 103
        var expected: [Message] = []
        for id in UInt32(1)...200 {
            seed = seed &* 6364136223846793005 &+ 1
            let word = switch (seed >> 32) % 3 {
            case 0: " \t\n"
            case 1: "Saved \(id)"
            default: "Done"
            }
            let polite = seed >> 63 == 0
            walk.announcer.mount(id, .announce)
            walk.announcer.setSeq(id, UInt64.max - UInt64(id))
            walk.announcer.setText(id, word)
            walk.announcer.setPoliteness(id, polite ? .polite : .assertive)
            if id.isMultiple(of: 7) {
                walk.announcer.forget(id)
            } else if word != " \t\n", expected.count < 32 {
                expected.append(Message(id: id, text: word, politeness: polite ? .polite : .assertive))
            }
        }
        walk.endBatch()
        walk.endBatch()
        try check(expected.count == 32 && walk.posted == expected, "The batch exceeded its cap or changed message order.")
        walk.announcer.mount(201, .announce)
        walk.announcer.setText(201, "Old")
        walk.announcer.reload()
        walk.endBatch()
        try check(walk.posted == expected, "Reload kept a pending announcement.")
    }

    private static func hostBatchAndWindow() throws {
        try AlertTests.withHost(checkHostBatch)
    }

    private static func checkHostBatch(_ host: Host) throws {
        let steps = SpecSteps("roc-spec 1\n")
        host.specSteps = steps
        var mount: [UInt8] = [0]
        mount += element("ui-status-text", 10)
        mount += attr("text", "Ready", 10)
        mount += element("ui-sheet", 20)
        mount += element("ui-announce", 21, parent: 20)
        mount += attr("text", "Sheet opened", 21)
        mount += attr("politeness", "assertive", 21)
        mount += element("ui-announce", 22)
        host.apply(mount)
        let label = try require(host.node(10).view as? NSTextField, "Missing status label")
        let event = host.node(21)
        let id = try require(event.announcementID, "Missing announcement identity")
        try check(label.stringValue == "Ready" && event.view?.isHidden == true && host.shownView(event) == nil,
                  "The status or hidden announcement has the wrong view.")
        let sheet = try require(event.parent?.sheetWindow, "Missing sheet")
        let fallback = NSApp.mainWindow ?? host.primaryWindow.window
        try check(host.announcementWindow(id) === sheet.window && host.announcementWindow(UInt32.max) === fallback,
                  "The event was routed to the wrong window.")
        try check(steps.announcements.map(\.text) == ["Sheet opened"] && steps.announcements.first?.politeness == .assertive,
                  "Mount did not record the expected announcement.")
        let update = [0] + attr("text", "Intermediate", 10) + attr("text", "Done", 10)
        host.apply(update)
        try check(label.stringValue == "Done" && steps.announcements.map(\.text) == ["Sheet opened", "Done"],
                  "The host did not post the final label in the same batch.")
        var changes = SyncChanges()
        changes.write(host.node(10))
        changes.write(host.node(22))
        try check(changes.paths == ["ui-vstack/ui-status-text", "ui-vstack/ui-announce"],
                  "The new elements lost their paths in captured sync work.")
    }

    private static func nestedLayoutKeepsBatchOrder() throws {
        let probe = LayoutProbe()
        let host = probe.host()
        defer { host.stop() }
        let steps = SpecSteps("roc-spec 1\n")
        host.specSteps = steps
        host.apply([0] + element("ui-status-text", 10) + attr("text", "Ready", 10))
        var postedDuringLayout = false
        probe.onLayout = {
            host.apply([0] + attr("text", "Nested", 10))
            postedDuringLayout = !steps.announcements.isEmpty
        }
        host.apply([0] + attr("text", "Outer", 10))
        try check(!postedDuringLayout && steps.announcements.map(\.text) == ["Outer", "Nested"],
                  "A nested layout posted early or changed the order and contents of the two batches.")
    }

    private static func sharedLayoutCapsEachBatch() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let steps = SpecSteps("roc-spec 1\n")
        host.specSteps = steps
        var mount: [UInt8] = [0]
        for id in UInt32(1)...33 {
            mount += element("ui-announce", id)
            mount += attr("text", "Mount \(id)", id)
        }
        host.apply(mount, layout: false)
        host.apply([0] + attr("text", "Next event", 1) + attr("seq", "1", 1), layout: false)
        try check(steps.announcements.isEmpty, "A deferred batch posted before its shared layout.")
        host.apply([])
        let expected = (1...32).map { "Mount \($0)" } + ["Next event"]
        try check(steps.announcements.map(\.text) == expected,
                  "An empty final batch lost the deferred announcements or shared their cap.")
    }

    private static func skippedHoverStillPostsAfterLayout() throws {
        let probe = LayoutProbe()
        let host = probe.host()
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { _, _, payload in payload.releaseBytes() }
        stub.event.cmds = .ownedBytes([0] + attr("text", "Hover", 10))
        roc_test_engine_set_results(stub)
        defer {
            host.stop()
            stub.keys.releaseBytes()
            stub.event.cmds.releaseBytes()
        }
        let steps = SpecSteps("roc-spec 1\n")
        host.specSteps = steps
        host.start()
        host.apply([0] + element("ui-status-text", 10))
        var emptyDuringLayout: Bool?
        probe.onLayout = { emptyDuringLayout = steps.announcements.isEmpty }
        host.send([QueuedEvent(node: 10, handler: 1, payload: []),
                   QueuedEvent(node: 10, handler: 2, payload: [], sheetID: 500)], as: .hover)
        try check(emptyDuringLayout == true && steps.announcements.map(\.text) == ["Hover"],
                  "A skipped final hover event posted before layout or lost the preceding message.")
    }

    private static func removalAndRetirementDropPreparedMessages() throws {
        let probe = LayoutProbe()
        let host = probe.host()
        defer { host.stop() }
        let steps = SpecSteps("roc-spec 1\n")
        host.specSteps = steps
        probe.onLayout = {
            var replacement: [UInt8] = [0, 5]
            Wire.putU32(&replacement, 10)
            replacement += element("ui-announce", 10)
            replacement += attr("text", "Replacement", 10)
            host.apply(replacement)
        }
        host.apply([0] + element("ui-announce", 10) + attr("text", "Removed", 10))
        try check(steps.announcements.map(\.text) == ["Replacement"], "A prepared message survived ID reuse.")
        probe.onLayout = { host.stop() }
        host.apply([0] + attr("seq", "1", 10) + attr("text", "Stopped", 10))
        try check(steps.announcements.map(\.text) == ["Replacement"], "A prepared message escaped teardown.")

        let reloading = HostSplitTests.makeHost()
        reloading.specSteps = steps
        reloading.apply([0] + element("ui-announce", 10) + attr("text", "Retired", 10), layout: false)
        reloading.retire()
        reloading.sync()
        try check(steps.announcements.map(\.text) == ["Replacement"], "A deferred message escaped reload.")
    }

    private static func protocolPreservesExactPaths() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        let path = "/private/example app/with \"quotes\""
        host.specSteps = SpecSteps("roc-spec 1\n", appDirectory: path)
        var mount: [UInt8] = [0]
        mount += element("ui-announce", 10)
        mount += attr("text", path, 10)
        mount += element("ui-announce", 11)
        mount += attr("text", "<app>", 11)
        host.apply(mount)
        let actual = try NativeFieldsTests.specObservation(host, "announcements", ["1"])
        let literal = try NativeFieldsTests.specObservation(host, "announcements", ["2"])
        try check(actual == ["@1 obs", "|polite \(Host.quote(path))"] && literal == ["@1 obs", "|polite \"<app>\""],
                  "The announcement protocol replaced the app directory with a literal placeholder.")
    }

    private static func positionalContainersKeepEmptySlots() throws {
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.specSteps = SpecSteps("roc-spec 1\n")
        var mount: [UInt8] = [0]
        mount += element("ui-split", 10)
        mount += element("ui-announce", 11, parent: 10)
        mount += element("ui-text-field", 12, parent: 10)
        mount += attr("collapsed", "first", 10)
        mount += element("ui-overlay", 20)
        mount += element("ui-announce", 21, parent: 20)
        mount += element("ui-button", 22, parent: 20)
        mount += element("ui-form-grid", 30)
        mount += element("ui-form-row", 31, parent: 30)
        mount += element("ui-announce", 32, parent: 31)
        mount += element("ui-text-field", 33, parent: 31)
        host.apply(mount)

        let split = try require(host.node(10).view as? SplitBox, "Missing split.")
        let field = try require(host.node(12).view, "Missing split field.")
        try check(split.arrangedSubviews.count == 2 && field.superview === split.arrangedSubviews[1],
                  "The visible field must stay in the second pane.")
        try check(host.primaryWindow.focus(host.node(12)), "Collapsing the empty first pane blocked the second pane's field.")
        let overlay = try require(host.node(20).view as? Overlay, "Missing overlay.")
        try check(overlay.back == nil && overlay.front === host.node(22).view,
                  "The foreground moved into the overlay's empty background slot.")
        let grid = try require(host.node(30).view as? GridBox, "Missing form grid.").nativeGrid
        try check(grid.cell(atColumnIndex: 1, rowIndex: 0).contentView === host.node(33).view,
                  "The field shifted into the form row's empty first cell.")
    }

    private static func element(_ name: String, _ id: UInt32, parent: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [8]
        for value in [id, parent, 0] { Wire.putU32(&bytes, value) }
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(0)
        return bytes
    }

    private static func attr(_ name: String, _ value: String, _ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [9]
        Wire.putU32(&bytes, id)
        bytes.append(0)
        Wire.putStr(&bytes, "")
        Wire.putStr(&bytes, name)
        bytes.append(1)
        Wire.putStr(&bytes, value)
        return bytes
    }
}
