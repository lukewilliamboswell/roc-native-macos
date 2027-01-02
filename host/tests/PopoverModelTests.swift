import AppKit
import EngineStub
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum PopoverModelTests {
    static let model = "popover"

    private static let witnesses: [(String, @MainActor @Sendable (Walk) throws -> Void)] = [
        ("openDismissCloseTest", { run in
            try run.open()
            try run.step("popoverShouldClose")
            try run.step("popoverShouldClose")
            try check(run.dismissals == 1 && run.presenter.showing, "Dismissal bypassed the engine or repeated.")
            try run.step("engineCloses")
            try run.step("batchEnds")
            try check(!run.presenter.showing && run.controller.holder == nil, "Dismissed content stayed mounted.")
        }),
        ("ignoredDismissStaysOpenTest", { run in
            try run.open()
            try run.step("popoverShouldClose")
            try run.step("engineIgnores")
            try run.step("batchEnds")
            try run.step("popoverShouldClose")
            try check(run.dismissals == 2 && run.presenter.showing, "Refusing dismissal closed the popover or precluded another request.")
        }),
        ("openBeforeContentTest", { run in
            try run.step("mountAnchor")
            try run.step("applyPresentation", "presented")
            try run.step("batchEnds")
            try check(!run.presenter.showing, "The popover showed before it got content.")
            try run.step("mountContent")
            try run.step("batchEnds")
            try check(run.presenter.showing, "Mounted content did not open the popover.")
        }),
        ("anchorRemovedWhileOpenTest", { run in
            try run.open()
            try run.step("unmountAnchor")
            try run.step("batchEnds")
            try check(!run.presenter.showing && run.dismissals == 0, "Removing the anchor did not close silently.")
        }),
        ("anchorDetachedWhileOpenTest", { run in
            try run.open()
            try run.step("detachAnchorFromWindow")
            try run.step("batchEnds")
            try check(!run.presenter.showing && run.dismissals == 0, "Detaching the anchor did not close silently.")
        }),
        ("reloadWhileOpenTest", { run in
            try run.open()
            try run.step("reload")
            try run.step("popoverShouldClose")
            try check(!run.presenter.showing && run.dismissals == 0, "A stale callback escaped reload.")
        }),
        ("drivenNeverShowsTest", { run in
            run.driven = true
            try run.open()
            let size = try require(run.controller.holder?.frame.size, "Driven content had no holder.")
            try check(!run.presenter.showing && size.width > 1 && size.height > 1,
                      "Driven content did not have its fitting size off-window.")
        }),
    ]

    static let cases: [Case] = witnesses.map { name, walk in
        Case("PopoverModelTests.\(name)") {
            let run = Walk()
            defer { run.clean() }
            try walk(run)
        }
    } + [
        Case("PopoverModelTests.seededWalk") { try seededWalk() },
        Case("PopoverModelTests.drivenLocatorRequiresContentAndDismissRequiresListener") {
            try drivenLocatorRequiresContent()
        },
        Case("PopoverModelTests.hiddenAnchorBlocksDrivenPresentation") {
            try AlertTests.withHost { host in
                host.specSteps = SpecSteps("roc-spec 1\n")
                var batch = [0] + element("ui-vstack", 9, 0) + element("ui-popover", 10, 9)
                batch += attr("presentation", "presented", 10) + attr("label", "Details", 10) + listen("dismiss", at: 10, handler: 70)
                batch += element("ui-popover-anchor", 11, 10) + element("ui-hstack", 12, 11) + element("ui-button", 15, 12)
                batch += element("ui-text-field", 13, 10) + listen("input", at: 13, handler: 42)
                host.apply(batch)
                let entry = try require(host.primaryWindow.popover(host.node(10)), "Missing popover.")
                let holder = try require(entry.presentedHolder, "Missing driven presentation.")
                let path = ["1", "popover", "Details"], locator = Host.locator(path).0
                let dismiss = SpecSteps.Line(k: 1, verb: "dismiss", fields: path)
                // A direct field locator must not bypass the unavailable parent presentation.
                let fill = SpecSteps.Line(k: 2, verb: "fill", fields: ["1", "text-field", "", "new"])
                for hidden in [12, 9] as [UInt32] {
                    host.turnQueue.beginApply()
                    let requested = entry.requestDismissal()
                    host.turnQueue.endApply()
                    try check(requested, "The shown popover refused dismissal.")
                    let id = try require(entry.dismissalID, "Missing queued dismissal.")
                    host.apply([0] + attr("visibility", "hidden", hidden))
                    try check(entry.holder === holder && entry.presentedHolder == nil && host.locate(locator).nodes.isEmpty,
                              "A hidden anchor still exposed a presentation or discarded its holder.")
                    try check(!entry.canDeliverDismissal(id) && !entry.requestDismissal(),
                              "A hidden anchor accepted pending or new dismissal.")
                    guard case .failed = host.perform(dismiss), case .failed = host.perform(fill) else {
                        throw ItfProblem("A hidden driven popover accepted input.")
                    }
                    host.apply([0] + attr("visibility", "visible", hidden))
                    host.drain()
                    try check(entry.presentedHolder === holder && host.locate(locator).nodes.first === host.node(10) &&
                              !entry.canDeliverDismissal(id) && AlertTests.events.isEmpty,
                              "Showing the anchor did not restore the presentation silently.")
                }
                guard case .next = host.perform(fill), case .next = host.perform(dismiss) else {
                    throw ItfProblem("The shown presentation did not accept input again.")
                }
                try check(AlertTests.events.map(\.handler) == [42, 70], "Only the new visible actions should reach the app.")
            }
        },
        Case("PopoverModelTests.hiddenLiveAnchorRejectsDismissalBeforeSync") {
            let run = Walk()
            defer { run.clean() }
            try run.open()
            try check(run.controller.requestDismissal(), "The live popover did not accept dismissal.")
            let id = try require(run.controller.dismissalID, "Missing dismissal.")
            run.anchor.isHidden = true
            try check(!run.controller.canDeliverDismissal(id) && run.controller.presentedHolder == nil,
                      "Hiding the live anchor left the dismissal deliverable before sync.")
            try run.step("batchEnds")
            try check(!run.presenter.showing && !run.controller.awaitingAnswer && !run.controller.requestDismissal(),
                      "The hidden anchor kept a live presentation.")
            run.anchor.isHidden = false
            try run.step("batchEnds")
            try check(run.presenter.showing && run.dismissals == 1, "Showing the anchor did not reopen silently.")
        },
        Case("PopoverModelTests.fillInDrivenHolder") {
            for kind in ["text-field", "text-area"] {
                try AlertTests.withHost { host in
                    host.specSteps = SpecSteps("roc-spec 1\n")
                    var batch = [0] + element("ui-popover", 10, 0)
                    batch += attr("presentation", "presented", 10) + attr("label", "Details", 10)
                    batch += element("ui-popover-anchor", 11, 10) + element("ui-button", 12, 11)
                    batch += element("ui-" + kind, 13, 10) + attr("value", "old", 13)
                    batch += listen("input", at: 13, handler: 42)
                    host.apply(batch)
                    let owner = host.primaryWindow
                    let before = owner.window.firstResponder
                    let parts = ["2", "popover", "Details", kind, ""]
                    let field = host.node(13)
                    try check(field.view?.window == nil, "A driven popover should not need a window.")
                    guard case .next = host.perform(.init(k: 1, verb: "fill", fields: parts + ["new"])) else {
                        throw ItfProblem("The detached \(kind) could not be filled.")
                    }
                    let shown = host.textEditing(field)?.editor?.string ?? (field.view as? NSTextField)?.stringValue
                    try check(AlertTests.events.count == 1 && AlertTests.events[0].handler == 42 &&
                              AlertTests.events[0].payload == Array("new".utf8),
                              "A detached fill must offer the replacement to the app once.")
                    try check(shown == "old" && owner.window.firstResponder === before,
                              "A refused replacement changed the field or stole keyboard focus.")
                    guard case .failed = host.perform(.init(k: 2, verb: "type", fields: parts + ["x"])) else {
                        throw ItfProblem("Typing without a focused editor should fail.")
                    }
                    try check(AlertTests.events.count == 1, "A failed key edit reached the app.")
                }
            }
        },
        Case("PopoverModelTests.aColourReachesTheEdges") { try aColourReachesTheEdges() },
        Case("PopoverModelTests.dismissalBelongsToThePresentedSheet") {
            try AlertTests.withHost { host in
                host.specSteps = SpecSteps("roc-spec 1\n")
                @MainActor func popover(_ id: UInt32, in parent: UInt32, label: String) -> [UInt8] {
                    var batch = element("ui-popover", id, parent)
                    batch += attr("presentation", "presented", id)
                    batch += attr("label", label, id)
                    batch += listen("dismiss", at: id, handler: id + 100)
                    batch += element("ui-popover-anchor", id + 1, id)
                    batch += element("ui-button", id + 2, id + 1)
                    batch += element("ui-text-field", id + 3, id)
                    return batch
                }
                var batch: [UInt8] = [0]
                batch += popover(10, in: 0, label: "Owner details")
                batch += element("ui-sheet", 20, 0)
                batch += attr("label", "Editor", 20)
                batch += listen("cancel", at: 20, handler: 120)
                batch += popover(30, in: 20, label: "Selection")
                host.apply(batch)

                let owner = host.primaryWindow
                let sheet = try require(owner.drivenSheet?.content, "Missing sheet.")
                let attached = try require(sheet.popover(host.node(30)), "The sheet lost its popover.")
                try check(attached.holder != nil && owner.popovers.count == 1,
                          "The detached holder must belong to the sheet alone.")
                let blocked = host.perform(.init(k: 1, verb: "dismiss", fields: ["1", "popover", "Owner details"]))
                guard case .failed(let reason, _) = blocked, reason.contains("under a sheet") else {
                    throw ItfProblem("A covered popover accepted dismissal.")
                }
                let path = ["2", "sheet", "Editor", "popover", "Selection"]
                guard case .next = host.perform(.init(k: 2, verb: "dismiss", fields: path)) else {
                    throw ItfProblem("The presented sheet's popover did not accept dismissal.")
                }
                guard case .next = host.perform(.init(k: 3, verb: "dismiss", fields: ["1", "sheet", "Editor"])) else {
                    throw ItfProblem("The sheet did not accept cancellation.")
                }
                try check(AlertTests.events.map(\.handler) == [130, 120],
                          "The driver sent the wrong dismissal or cancellation handler.")
                host.turnQueue.beginApply()
                _ = attached.requestDismissal()
                host.turnQueue.endApply()
                try check(host.turnQueue.queued.count(where: { $0.step == nil }) == 1, "A dismissal escaped its batch.")
                host.apply(remove(20))
                host.drain()
                try check(!attached.alive && attached.holder == nil && owner.popovers.count == 1 &&
                          AlertTests.events.count == 2, "Sheet teardown kept a popover or delivered a stale callback.")
            }
        },
        Case("PopoverModelTests.nativeDetachmentReloadAndWindowClose", process: .own) { try nativeSmoke() },
        Case("PopoverModelTests.hidingTheDeclaringStackDoesNotHideTheActiveSheet") {
            try AlertTests.withHost { host in
                host.specSteps = SpecSteps("roc-spec 1\n")
                var batch = [0] + element("ui-vstack", 9, 0) + element("ui-sheet", 20, 9)
                batch += attr("label", "Editor", 20) + listen("cancel", at: 20, handler: 120)
                batch += element("ui-vstack", 21, 20) + element("ui-button", 22, 21)
                batch += attr("title", "Apply", 22) + AlertTests.elem("ui-text", 23, in: 22)
                    + AlertTests.text("Apply", 24, in: 23) + listen("click", at: 22, handler: 122)
                batch += element("ui-popover", 30, 21) + attr("presentation", "presented", 30)
                batch += attr("label", "Selection", 30) + listen("dismiss", at: 30, handler: 130)
                batch += element("ui-popover-anchor", 31, 30) + element("ui-button", 32, 31)
                batch += element("ui-text-field", 33, 30)
                host.apply(batch)

                let active = try require(host.primaryWindow.drivenSheet, "The sheet did not present.")
                let popover = try require(active.content.popover(host.node(30)), "Missing sheet popover.")
                let holder = try require(popover.presentedHolder, "The sheet popover did not present.")
                host.apply([0] + attr("visibility", "hidden", 9))
                try check(host.primaryWindow.drivenSheet === active && popover.presentedHolder === holder,
                          "Hiding the declaring stack changed the active sheet or its popover.")
                let sheet = ["1", "sheet", "Editor"]
                let button = ["2", "sheet", "Editor", "button", "Apply"]
                let details = ["2", "sheet", "Editor", "popover", "Selection"]
                guard case .next = host.perform(.init(k: 1, verb: "click", fields: button)),
                      case .next = host.perform(.init(k: 2, verb: "dismiss", fields: details)),
                      case .next = host.perform(.init(k: 3, verb: "dismiss", fields: sheet)) else {
                    throw ItfProblem("The active sheet rejected input after its declaring stack hid.")
                }
                try check(AlertTests.events.map(\.handler) == [122, 130, 120],
                          "The active sheet did not receive its click, popover dismissal and cancellation.")
            }
        },
        Case("PopoverModelTests.behaviorMappingAndLiveUpdate") {
            let run = Walk()
            defer { run.clean() }
            try run.open()
            try check(run.node.popoverBehavior == .transient && run.presenter.behavior == .transient,
                      "Default popover behavior must be transient.")
            run.node.attrs["behavior"] = "semitransient"
            try run.step("batchEnds")
            try check(run.presenter.showing && run.presenter.behavior == .semitransient,
                      "Changing behavior to semitransient should update the open popover.")
            run.node.attrs["behavior"] = "application-defined"
            try run.step("batchEnds")
            try check(run.presenter.showing && run.presenter.behavior == .applicationDefined,
                      "Changing behavior to application-defined should update the open popover.")
        },
        Case("PopoverModelTests.rejectsUnknownBehavior", fatalMessage: "ui-popover: unknown behavior sticky") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.apply([0] + element("ui-popover", 10, 0) + attr("behavior", "sticky", 10))
        },
        Case("PopoverModelTests.rejectsUnknownPresentation", fatalMessage: "ui-popover: unknown presentation open") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.apply([0] + element("ui-popover", 10, 0) + attr("presentation", "open", 10))
        },
    ]

    /// The colour is behind all of the popover, and the content has the size and the place on the screen
    /// that it has without one. Nothing else opens the popover again.
    private static func aColourReachesTheEdges() throws {
        _ = NSApplication.shared
        try AlertTests.withHost(deferredWindow: false, nativeKeys: true) { host in
            let window = host.primaryWindow.window
            window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            var batch = [0] + element("ui-popover", 10, 0) + attr("presentation", "presented", 10) + listen("dismiss", at: 10, handler: 70)
            batch += element("ui-popover-anchor", 11, 10) + element("ui-button", 12, 11) + attr("width", "fixed:80", 12)
            batch += element("ui-box", 13, 10) + attr("width", "fixed:160", 13) + attr("height", "fixed:90", 13)
            host.apply(batch)
            @MainActor func look() throws -> (popover: NSWindow, holder: NSRect, content: NSRect) {
                let entry = try require(host.primaryWindow.popover(host.node(10)), "Missing popover.")
                let popover = try require(entry.nativeWindow, "The popover is not shown."), holder = try require(entry.holder, "Missing holder.")
                let content = try require(host.node(13).view, "Missing content.")
                holder.layoutSubtreeIfNeeded()
                return (popover, holder.convert(holder.bounds, to: nil), popover.convertToScreen(content.convert(content.bounds, to: nil)))
            }
            let usual = try look()
            try check(usual.holder.size == usual.content.size && usual.holder.width < usual.popover.frame.width, "AppKit's popover has \(usual).")
            for word in ["solid:adaptive:00ff00:00ff00", "solid:adaptive:0000ff:0000ff"] {
                host.apply([0] + attr("background", word, 10))
                let own = try look(), holder = try require(host.primaryWindow.popover(host.node(10))?.holder, "Missing holder.")
                try check(own.holder.size == own.popover.frame.size && own.content == usual.content, "With \(word) the popover has \(own), and \(usual) without.")
                let picture = try require(holder.bitmapImageRepForCachingDisplay(in: holder.bounds), "No picture.")
                holder.cacheDisplay(in: holder.bounds, to: picture)
                let corner = try require(picture.colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB), "No colour.")
                let (most, other) = word.contains("0000ff") ? (corner.blueComponent, corner.greenComponent) : (corner.greenComponent, corner.blueComponent)
                try check(corner.alphaComponent == 1 && most > max(other, corner.redComponent) + 0.3, "With \(word) the edge is \(corner).")
            }
            host.apply([0] + attr("width", "fixed:200", 13))
            try check(try look().content.width == 200, "Wider content has \(try look()).")
            host.apply([0] + attr("width", "fixed:160", 13) + AlertTests.attr("presentation", "dismissed", at: 10))
            host.apply([0] + attr("presentation", "presented", 10))
            try check(try look().content == usual.content, "Opened again, the popover has \(try look()).")
            host.apply([0] + attr("background", "standard", 10))
            let after = try look()
            try check(after.holder == usual.holder && after.content == usual.content, "Without the colour the popover has \(after).")
            try check(AlertTests.events.isEmpty, "The app heard of a dismissal.")
        }
    }

    private static func drivenLocatorRequiresContent() throws {
        try AlertTests.withHost { host in
            host.specSteps = SpecSteps("roc-spec 1\n")
            var batch = [0] + element("ui-popover", 10, 0) + attr("presentation", "presented", 10)
            batch += attr("label", "Details", 10) + element("ui-popover-anchor", 11, 10)
            batch += element("ui-button", 12, 11) + AlertTests.text("", 13, in: 10)
            host.apply(batch)

            let path = ["1", "popover", "Details"]
            let locator = Host.locator(path).0
            let dismissal = SpecSteps.Line(k: 1, verb: "dismiss", fields: path)
            try check(host.locate(locator).nodes.isEmpty, "An empty popover matched the locator.")
            guard case .failed = host.perform(dismissal) else {
                throw ItfProblem("The driver dismissed a popover with empty content.")
            }

            host.apply(remove(13) + element("ui-text-field", 14, 10))
            try check(host.locate(locator).nodes.first === host.node(10), "The mounted popover did not match.")
            guard case .failed = host.perform(dismissal) else {
                throw ItfProblem("The driver dismissed a popover with no listener.")
            }

            host.apply([0] + listen("dismiss", at: 10, handler: 70))
            guard case .next = host.perform(dismissal) else {
                throw ItfProblem("The driver did not send dismissal to the popover listener.")
            }
            try check(AlertTests.events.map(\.handler) == [70] && host.locate(locator).nodes.count == 1,
                      "The driver failed to dispatch one controlled dismissal request.")
        }
    }

    private final class Presenter: PopoverPresenting {
        var showing = false
        var behavior: NSPopover.Behavior?
        var window: NSWindow? { nil }
        func show(anchor: NSView, edge: NSRectEdge, holder: NSView, animates: Bool, behavior: NSPopover.Behavior) {
            precondition(!showing && anchor.window != nil && !anchor.bounds.isEmpty)
            self.behavior = behavior
            showing = true
        }
        func setBehavior(_ behavior: NSPopover.Behavior) {
            self.behavior = behavior
        }
        func resize(_ size: NSSize) {}
        func close() {
            precondition(showing)
            showing = false
        }
    }

    @MainActor
    private final class Walk {
        let owner: WindowHost
        let node = Node(.element("ui-popover"))
        let content = NSTextField(labelWithString: "Details")
        let item = LayoutItem(.leaf { _ in LayoutAnswer(width: 60, height: 16) })
        let anchor = NSView(frame: NSRect(x: 40, y: 40, width: 50, height: 30))
        let presenter = Presenter()
        lazy var controller = PopoverHost(node, presenter: presenter) { [weak self] _, _ in
            self?.dismissals += 1
            return true
        }
        var anchorMounted = false
        var contentMounted = false
        var driven = false
        var dismissals = 0
        var dispatched = false
        var settled = true

        init() {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160),
                                  styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
            window.orderFront(nil)
            owner = WindowHost(window)
        }

        func clean() {
            controller.retire()
            owner.window.close()
        }

        func open() throws {
            try step("mountAnchor")
            try step("mountContent")
            try step("applyPresentation", "presented")
            try step("batchEnds")
        }

        func step(_ action: String, _ presentation: String? = nil) throws {
            let count = dismissals
            switch action {
            case "init": break
            case "applyPresentation":
                node.attrs["presentation"] = try require(presentation, "Missing presentation.")
                settled = false
            case "mountAnchor":
                anchorMounted = true
                owner.window.contentView?.addSubview(anchor)
                settled = false
            case "unmountAnchor", "detachAnchorFromWindow":
                if action == "unmountAnchor" { anchorMounted = false }
                anchor.removeFromSuperview()
                settled = false
            case "mountContent", "unmountContent":
                contentMounted = action == "mountContent"
                settled = false
            case "batchEnds":
                controller.sync(anchor: anchorMounted ? anchor : nil, content: contentMounted ? (content, item) : nil,
                                owner: owner, driven: driven, measure: true)
                settled = true
            case "popoverShouldClose":
                _ = controller.requestDismissal()
            case "engineCloses":
                try step("applyPresentation", "dismissed")
                fallthrough
            case "engineIgnores":
                if let id = controller.dismissalID { controller.answerDismissal(id) }
            case "removeNode", "reload", "closeWindow":
                controller.retire()
                settled = true
            default: throw ItfProblem("Unknown popover action \(action)")
            }
            dispatched = dismissals > count
        }

        var observed: ItfValue {
            .record([
                "presentationAttr": .text(node.attrs["presentation"] ?? "dismissed"),
                "showing": .bool(presenter.showing),
                "anchorMounted": .bool(anchorMounted),
                "anchorInWindow": .bool(anchor.window != nil),
                "contentMounted": .bool(contentMounted),
                "contentParent": .text(content.superview == nil ? "none" : content.isDescendant(of: controller.holder ?? NSView()) ? "holder" : "window"),
                "alive": .bool(controller.alive),
                "dismissDispatched": .bool(dispatched),
                "dismissalCount": .int(dismissals),
                "awaitingAnswer": .bool(controller.awaitingAnswer),
                "driven": .bool(driven),
                "settled": .bool(settled),
            ])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Walk()
        defer { run.clean() }
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let state) = envelope["state"] else {
                    throw ItfProblem("Missing popover state")
                }
                let wanted = ItfValue.record(state)
                expected = wanted.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: run.observed, stopped: true).description))
                if index == 0, case .bool(let driving) = state["driven"] { run.driven = driving }
                let presentation: String?
                if case .text(let picked) = step.picks["presentation"] { presentation = picked } else { presentation = nil }
                try run.step(step.action, presentation)
                try check(run.observed == wanted, "Popover state differs after \(step.action).")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: run.observed)
            }
        }
        return trace.states.count - 1
    }

    private static func seededWalk() throws {
        var seed: UInt64 = 0x75ED8263
        for driven in [false, true] {
            let run = Walk()
            defer { run.clean() }
            run.driven = driven
            let actions = ["mountAnchor", "unmountAnchor", "detachAnchorFromWindow", "mountContent", "unmountContent",
                           "batchEnds", "applyPresentation", "popoverShouldClose", "engineIgnores", "engineCloses"]
            for _ in 0..<720 {
                seed = seed &* 6364136223846793005 &+ 1
                let action = actions[Int(seed >> 24) % actions.count]
                let before = run.dismissals
                let waiting = run.controller.awaitingAnswer
                try run.step(action, seed & 1 == 0 ? "presented" : "dismissed")
                if waiting || action != "popoverShouldClose" {
                    try check(run.dismissals == before, "A duplicate or unsolicited dismissal escaped.")
                }
                if run.settled {
                    let ready = run.node.popoverPresented && run.contentMounted && run.anchor.window != nil && !driven
                    try check(run.presenter.showing == ready, "AppKit presentation diverged after a batch.")
                    try check(run.controller.holder.map(run.content.isDescendant(of:)) ?? (run.content.superview == nil), "Content escaped its holder.")
                }
            }
        }
    }

    private static var nativeDismissals = 0
    private static var nativeSubmits = 0
    private static var nativeShortcuts = 0

    private static func nativeSmoke() throws {
        let app = try require(KeyWindowApplication.shared as? KeyWindowApplication, "Expected the popover test application.")
        let savedHeap = pageHeap, savedLive = pageLive
        defer {
            pageHeap = savedHeap
            pageLive = savedLive
            nativeDismissals = 0
            nativeSubmits = 0
            nativeShortcuts = 0
        }
        var stub = HostSplitTests.mountStub()
        stub.grantsCall = { .ownedBytes(MainActor.assumeIsolated { HttpOriginTests.response([]) }) }
        stub.eventCall = { _, handler, payload in
            MainActor.assumeIsolated {
                if handler == 70 { PopoverModelTests.nativeDismissals += 1 }
                if handler == 71 { PopoverModelTests.nativeSubmits += 1 }
                if handler == 72 { PopoverModelTests.nativeShortcuts += 1 }
            }
            payload.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        defer { stub.keys.releaseBytes() }
        let delegate = AppDelegate(spec: nil)
        delegate.grants.seal()
        let host = HostSplitTests.makeHost(services: delegate.grants.services, nativeKeys: true)
        delegate.host = host
        defer { delegate.host?.stop() }
        host.start()
        let window = host.primaryWindow.window
        window.setFrameOrigin(NSPoint(x: -2400, y: -1600))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let batch = commandBatch(element("ui-popover", 10, 0), attr("presentation", "presented", 10),
                                 listen("dismiss", at: 10, handler: 70), element("ui-popover-anchor", 17, 10))
        let anchorCommands = element("ui-button", 11, 17) + attr("width", "fixed:80", 11)
        var controls = anchorCommands + element("ui-tooltip", 12, 10) + element("ui-form", 15, 12)
        controls += listen("submit", at: 15, handler: 71) + element("ui-text-field", 13, 15)
        controls += element("ui-text-field", 14, 15) + attr("width", "fixed:180", 13)
        controls += element("ui-shortcut", 16, 0) + attr("keymap-down", "pa----P1:n", 16)
        controls += listen("keydown", at: 16, handler: 72, kind: 4, policies: 16)
        host.apply(batch)
        let entry = try require(host.primaryWindow.popover(host.node(10)), "Missing popover controller.")
        try check(entry.nativeWindow == nil, "AppKit showed before a valid anchor and content arrived.")
        host.apply([0] + controls)
        let native = try require(entry.nativeWindow, "The real popover did not attach.")
        let appKit = try require((entry.presenter as? NativePopover)?.popover, "The popover did not use AppKit.")
        try check(host.window(for: native) === host.primaryWindow && native !== window,
                  "The popover window did not route to its owner.")
        try check(host.node(13).view?.window === native, "Wrapped content did not appear inside the native popover.")
        try checkNativeKeyboard(host, native, appKit, app)
        let escaped = nativeDismissals

        host.turnQueue.beginApply()
        _ = entry.requestDismissal()
        _ = entry.requestDismissal()
        try check(host.turnQueue.queued.count(where: { $0.step == nil }) == 1, "Dismissal did not coalesce during a batch.")
        host.turnQueue.endApply()
        host.drain()
        try check(nativeDismissals == escaped + 1 && entry.nativeWindow === native, "Ignoring dismiss changed native presentation.")
        try MainLoop.wait { !entry.awaitingAnswer }
        appKit.performClose(nil)
        try check(nativeDismissals == escaped + 2 && appKit.isShown, "AppKit closed without the app's permission.")
        // The person clicked a row that has not loaded, and then closed the popover.
        host.requests.begin(900, kind: 0, handler: nil, allowsUpdates: false)
        host.loads[11] = Set(host.requests.open(since: 0))
        let view = try require(host.node(11).view, "Missing anchor view.")
        let gesture = try require(host.keepPlace(of: view) {}, "The gesture has no place.")
        appKit.performClose(nil)
        try MainLoop.wait { host.pending.posted == 0 }
        try check(nativeDismissals == escaped + 2, "A dismissal overtook a gesture that waits.")
        host.release(gesture)
        try MainLoop.wait { !entry.awaitingAnswer }
        try check(nativeDismissals == escaped + 3 && appKit.isShown, "A dismissal behind a gesture was lost.")
        let beforeDetach = nativeDismissals

        let commands = Commands(app, delegate, of: host, in: native)
        defer { commands.end() }
        try commands.goOnToTheMainWindow()
        try editCommandReachesTheApp(from: native, in: host)
        let late = try commands.waiting()
        let anchor = try require(host.node(11).view, "Missing anchor view.")
        anchor.removeFromSuperview()
        try check(nativeDismissals == beforeDetach, "AppKit dispatched a dismissal as the anchor detached.")
        host.sync()
        try check(entry.nativeWindow == nil && entry.holder?.window == nil && entry.holder?.trackingAreas.isEmpty == true,
                  "Detachment left a native popover window or tracking area.")
        try commands.countIgnored(late)
        host.markChildren(host.root)
        host.sync()
        try check(entry.nativeWindow != nil && nativeDismissals == beforeDetach, "A restored anchor did not reopen its popover silently.")
        host.apply(remove(11))
        let content = try require(host.node(13).view, "The app lost the held content after changing its anchor.")
        try check(entry.nativeWindow == nil && content.window == nil && nativeDismissals == beforeDetach,
                  "Removing only the anchor moved popover content into the document or sent dismiss.")
        host.apply([0] + anchorCommands)
        try check(entry.nativeWindow != nil && content.window === entry.nativeWindow && nativeDismissals == beforeDetach,
                  "Replacing only the anchor did not reopen the controlled popover.")
        host.turnQueue.beginApply()
        try check(entry.requestDismissal(), "The old anchor did not accept the request.")
        host.turnQueue.endApply()
        host.apply(remove(11) + anchorCommands)
        try check(entry.nativeWindow != nil && !entry.awaitingAnswer, "Reanchoring did not invalidate the old dismissal.")
        host.turnQueue.beginApply()
        try check(entry.requestDismissal(), "The new anchor did not accept a request.")
        host.turnQueue.endApply()
        host.drain()
        try check(nativeDismissals == beforeDetach + 1, "A stale dismissal was delivered after reanchoring.")
        try MainLoop.wait { !entry.awaitingAnswer }
        let afterReanchor = nativeDismissals

        host.turnQueue.beginApply()
        _ = entry.requestDismissal()
        try check(host.turnQueue.queued.count(where: { $0.step == nil }) == 1, "The engine did not queue the dismissal before removal.")
        host.turnQueue.endApply()
        host.apply(remove(10))
        host.apply(batch + controls)
        host.drain()
        try check(nativeDismissals == afterReanchor, "A queued dismissal escaped removal and reached the replacement node.")

        let replacement = try require(host.primaryWindow.popover(host.node(10)), "The replacement popover did not open.")
        let fresh = try require(delegate.reload(), "Reload did not replace the host.")
        try check(!replacement.alive && replacement.nativeWindow == nil && replacement.holder == nil && nativeDismissals == afterReanchor,
                  "Reload left the retired popover visible or dispatched dismiss.")
        fresh.apply(batch + controls)
        let reopened = try require(fresh.primaryWindow.popover(fresh.node(10)), "Reload could not open a new popover.")
        try check(reopened.nativeWindow != nil, "Reload did not attach the new popover.")
        window.close()
        try check(!reopened.alive && reopened.nativeWindow == nil && nativeDismissals == afterReanchor,
                  "Closing the owning window did not retire its popover silently.")
    }

    /// Undo in a popover that has nothing to take back itself.
    private static func editCommandReachesTheApp(from popover: NSWindow, in host: Host) throws {
        host.apply([0] + AlertTests.elem("ui-edit-command", 90, in: 0) + AlertTests.attr("command", "undo", at: 90))
        let item = NSMenuItem(title: "Undo", action: #selector(EditAnswers.undo(_:)), keyEquivalent: ""), focus = popover.firstResponder
        popover.makeFirstResponder(nil)
        defer { popover.makeFirstResponder(focus) }
        try check(Menus.target(of: item, in: popover, main: host.primaryWindow.window) === host.primaryWindow.editAnswers,
                  "Undo in a popover did not find the app's answer.")
        host.apply([0] + AlertTests.remove(90))

        // Delete is for the popover alone, also when nothing in it has the focus.
        let deleting = NSMenuItem(title: "Delete", action: #selector(EditAnswers.delete(_:)), keyEquivalent: "")
        let owner = host.primaryWindow, answers = owner.editAnswers
        func answer(_ id: UInt32, _ title: String, in parent: UInt32) -> [UInt8] {
            AlertTests.elem("ui-edit-command", id, in: parent) + AlertTests.attr("command", "delete", at: id)
                + AlertTests.attr("title", title, at: id) + InputOrderTests.listen("select", at: id)
        }
        host.apply([0] + answer(91, "Delete Row", in: 0))
        let app = try require(NSApp as? KeyWindowApplication, "Expected the application of the tests."), key = app.testKeyWindow
        app.testKeyWindow = popover
        defer { app.testKeyWindow = key }
        try check(!answers.hearDelete(in: popover) && !answers.validateMenuItem(deleting) && deleting.title == "Delete",
                  "Delete in a popover reached the page behind it.")
        host.apply([0] + answer(92, "Delete Tag", in: 10))
        try check(answers.hearDelete(in: popover) && answers.validateMenuItem(deleting) && deleting.title == "Delete Tag",
                  "The popover's own Delete was not heard, and the menu shows \(deleting.title).")
        app.testKeyWindow = owner.window
        owner.window.makeFirstResponder(nil)
        try check(answers.hearDelete(in: owner.window) && answers.validateMenuItem(deleting) && deleting.title == "Delete Row",
                  "Delete in the page did not run the page's command, and the menu shows \(deleting.title).")
        host.apply([0] + AlertTests.remove(91) + AlertTests.remove(92))
    }

    private final class Taker: NSView {
        var count = 0
        override var acceptsFirstResponder: Bool { true }
        @objc func takeCommand(_ sender: Any?) { count += 1 }
    }

    /// Commands without a target, chosen while a gesture waits for its row and
    /// another window than the document's has the keyboard.
    @MainActor
    private final class Commands {
        private let app: KeyWindowApplication, host: Host, popover: NSWindow
        private let previous: (any NSApplicationDelegate)?
        private let taker = Taker(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        private let menu = NSMenu()
        private var request: UInt64 = 950

        init(_ app: KeyWindowApplication, _ delegate: AppDelegate, of host: Host, in popover: NSWindow) {
            (self.app, self.host, self.popover) = (app, host, popover)
            previous = app.delegate
            app.delegate = delegate
            menu.autoenablesItems = false
            menu.addItem(withTitle: "Take", action: #selector(Taker.takeCommand(_:)), keyEquivalent: "")
            host.primaryWindow.window.contentView?.addSubview(taker)
            host.primaryWindow.window.makeFirstResponder(taker)
        }

        func end() {
            taker.removeFromSuperview()
            app.testKeyWindow = nil
            app.delegate = previous
        }

        func waiting(in window: NSWindow? = nil) throws -> InputStep {
            request += 1
            host.requests.begin(request, kind: 0, handler: nil, allowsUpdates: false)
            host.loads[11] = Set(host.requests.open(since: 0))
            let gesture = try require(host.keepPlace(of: try require(host.node(11).view, "Missing anchor view.")) {}, "The gesture has no place.")
            app.testKeyWindow = window ?? popover
            let before = taker.count
            menu.performActionForItem(at: 0)
            try check(taker.count == before && host.primaryWindow.keptKeys == 1, "The command did not wait.")
            return gesture
        }

        private func finish(_ gesture: InputStep) throws {
            host.release(gesture)
            try MainLoop.wait { host.pending.posted == 0 && host.primaryWindow.keptKeys == 0 }
        }

        /// The popover and a panel of AppKit's leave it to the main window.
        func goOnToTheMainWindow() throws {
            let ignored = host.primaryWindow.work.inputIgnored
            try finish(waiting())
            try check(taker.count == 1, "The command that the popover did not take was lost.")
            let panel = NSPanel(contentRect: NSRect(x: -2400, y: -1600, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
            panel.isReleasedWhenClosed = false
            panel.orderFront(nil)
            defer { panel.close() }
            try finish(waiting(in: panel))
            try check(taker.count == 2, "The command chosen with a panel in front was lost.")
            let own = Taker(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            panel.contentView?.addSubview(own)
            panel.makeFirstResponder(own)
            try finish(waiting(in: panel))
            try check(own.count == 1 && taker.count == 2, "The panel did not get its own command.")
            try check(host.primaryWindow.work.inputIgnored == ignored, "A command was counted as ignored.")
        }

        /// The popover has closed since.
        func countIgnored(_ gesture: InputStep) throws {
            let ignored = host.primaryWindow.work.inputIgnored
            try finish(gesture)
            try check(taker.count == 2 && host.primaryWindow.work.inputIgnored == ignored + 1,
                      "A command for a popover that closed acted on the main window \(taker.count - 2) times.")
        }
    }

    private final class MenuAction: NSObject {
        var count = 0
        @objc func run(_ sender: NSMenuItem) { count += 1 }
    }

    private static func checkNativeKeyboard(_ host: Host, _ window: NSWindow, _ popover: NSPopover,
                                            _ app: KeyWindowApplication) throws {
        let first = try require(host.node(13).view as? NSTextField, "The first popover field is missing.")
        let second = try require(host.node(14).view as? NSTextField, "The second popover field is missing.")
        window.recalculateKeyViewLoop()
        try check(window.makeFirstResponder(first), "The first popover field could not take focus.")
        let firstEditor = try require(first.currentEditor() as? NSTextView, "The first field did not start editing.")
        firstEditor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let editor = try require(second.currentEditor() as? NSTextView, "Tab did not move within the popover.")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try check(nativeSubmits == 1, "Return in the popover did not submit its form through the owner.")

        func send(_ characters: String, _ code: UInt16, in origin: NSWindow,
                  modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                      timestamp: 0, windowNumber: origin.windowNumber, context: nil,
                                                      characters: characters, charactersIgnoringModifiers: characters,
                                                      isARepeat: false, keyCode: code), "Could not construct a native key event.")
            try check(event.window === origin, "AppKit did not associate the event with its native window.")
            app.sendEvent(event)
        }

        let owner = host.primaryWindow.window
        app.testKeyWindow = owner
        defer { app.testKeyWindow = nil }
        try send("n", 45, in: owner, modifiers: .command)
        try check(nativeShortcuts == 1, "Command-N did not reach the shortcut from the owning window.")

        let unrelated = NSWindow(contentRect: NSRect(x: -2400, y: -1600, width: 100, height: 100),
                                 styleMask: [.titled], backing: .buffered, defer: true)
        unrelated.isReleasedWhenClosed = false
        unrelated.orderFront(nil)
        defer { unrelated.close() }
        app.testKeyWindow = unrelated
        try send("n", 45, in: unrelated, modifiers: .command)
        try send("n", 45, in: owner, modifiers: .command)
        try check(nativeShortcuts == 1, "Command-N was routed when its origin was unrelated or no longer key.")

        app.testKeyWindow = window
        try send("n", 45, in: window, modifiers: .command)
        try check(nativeShortcuts == 2, "Command-N from the key popup did not reach the document shortcut.")

        let previous = app.mainMenu
        let bar = HostMenuBar()
        bar.autoenablesItems = false
        let actions = MenuAction()
        for (name, characters, modifiers) in [
            ("Return", "\r", NSEvent.ModifierFlags()), ("Escape", "\u{1b}", []), ("Cancel", ".", .command),
        ] {
            let item = bar.addItem(withTitle: name, action: #selector(MenuAction.run(_:)), keyEquivalent: characters)
            item.keyEquivalentModifierMask = modifiers
            item.target = actions
        }
        app.mainMenu = bar
        defer { app.mainMenu = previous }
        for (characters, code, modifiers) in [
            ("\r", UInt16(36), NSEvent.ModifierFlags()), (".", 47, .command),
        ] {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     characters: characters, charactersIgnoringModifiers: characters,
                                                     isARepeat: false, keyCode: code), "Could not make the popover key.")
            try check(host.key(event) === event && !bar.performKeyEquivalent(with: event),
                      "A popover confirmation or cancellation key reached the menu.")
        }

        try check(window.makeFirstResponder(nil) && window.firstResponder === window,
                  "The popover should have no focused child.")
        host.apply([0] + attr("keymap-down", "pa----P1:npa-----10:ArrowRight", 16))
        let arrow = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}",
                                                 isARepeat: false, keyCode: 124), "Could not make the popover Right Arrow.")
        try check(host.key(arrow) === arrow, "The monitor should yield the plain key to the popover.")
        window.sendEvent(arrow)
        try check(nativeShortcuts == 3, "The AppKit popover without a focused child should forward Right Arrow once.")
        try check(window.makeFirstResponder(second), "Could not restore the popover field editor.")

        // Make the real popover window run the responder chain even though
        // the test app only exposes a test key window to its monitor.
        func pressEscape() throws {
            let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                     isARepeat: false, keyCode: 53), "Could not make the popover Escape.")
            app.postEvent(event, atStart: true)
            let queued = try require(app.nextEvent(matching: .keyDown, until: .distantPast,
                                                   inMode: .default, dequeue: true), "Could not retrieve the popover Escape.")
            try check(queued.window === window && queued.keyCode == 53 && app.currentEvent === queued,
                      "The popover responder must run with the scoped Escape as the current event.")
            if host.key(queued) != nil { window.sendEvent(queued) }
        }

        // The test observes the host's controlled dismissal handoff.
        let delegate = popover.delegate
        popover.delegate = nil
        defer { popover.delegate = delegate }
        host.apply([0] + attr("keymap-down", "pa----P1:npa-----6:Escape", 16))
        try pressEscape()
        try check(nativeShortcuts == 4 && nativeDismissals == 0 && popover.isShown,
                  "Only the document shortcut should hear the Escape that the field editor forwarded.")
        host.apply([0] + attr("keymap-down", "pa----P1:n", 16))
        try pressEscape()
        try check(nativeDismissals == 1 && popover.isShown && actions.count == 0,
                  "Escape should request controlled dismissal after the field editor leaves it available.")

    }

    private static func listen(_ name: String, at id: UInt32, handler: UInt32,
                               kind: UInt8 = 0, policies: UInt32 = 0) -> [UInt8] {
        var bytes: [UInt8] = [11]
        Wire.putU32(&bytes, id)
        Wire.putU32(&bytes, handler)
        Wire.putStr(&bytes, name)
        bytes.append(kind)
        Wire.putU32(&bytes, policies)
        return bytes
    }

    private static func remove(_ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [0, 5]
        Wire.putU32(&bytes, id)
        return bytes
    }

    private static func element(_ name: String, _ id: UInt32, _ parent: UInt32) -> [UInt8] {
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
