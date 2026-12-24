import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum SplitPanesModelTests {
    static let model = "split_panes"
    private static var events: [QueuedEvent] = []

    static let cases: [Case] = [
        Case("SplitPanesModelTests.dragPastMinimumCollapsesTest") {
            let run = Run()
            run.finish()
            run.beginDrag(handled: true)
            run.split.moveDivider(to: -30)
            try check(run.split.actual == .first && run.split.wants == .expanded && run.emitted == nil,
                      "AppKit should let the first pane collapse during a handled drag.")
            run.endDrag(accept: true)
            try check(run.split.actual == .first && run.split.wants == .first && run.emitted == .first,
                      "Ending the drag should deliver one accepted collapse request.")
        },
        Case("SplitPanesModelTests.appKeepsPaneOpenTest") {
            let run = Run()
            run.finish()
            run.beginDrag(handled: true)
            run.split.moveDivider(to: 650)
            run.endDrag(accept: false)
            try check(run.emitted == .second && run.split.actual == .expanded && run.split.primaryPoints == 260,
                      "Declining a collapse should restore the previous divider.")
            run.beginDrag(handled: false)
            run.split.moveDivider(to: -30)
            run.endDrag(accept: false)
            try check(run.emitted == nil && run.split.actual == .expanded && run.split.primaryPoints == 140,
                      "An ignored drag should clamp to the minimum and never request collapse.")
        },
        Case("SplitPanesModelTests.collapseDuringDragTest") {
            let run = Run()
            run.finish()
            run.beginDrag(handled: true)
            run.split.moveDivider(to: 240)
            run.split.setCollapsed(.second)
            try check(run.split.actual == .second && run.emitted == nil, "An engine collapse must apply without echo.")
            run.endDrag(accept: false)
            run.split.setCollapsed(.expanded)
            try check(run.split.primaryPoints == 240 && run.emitted == nil, "An engine restore should keep the last divider.")
        },
        Case("SplitPanesModelTests.resizeBelowMinimumsTest") {
            let run = Run()
            defer { run.clean() }
            run.restoreSaved(350)
            run.finish()
            try check(run.split.primaryPoints == 350, "AppKit's saved position should take precedence.")
            run.resize(87)
            let frames = run.split.arrangedSubviews.map(\.frame)
            try check(run.split.actual == .expanded && frames.allSatisfy { $0.width >= 0 } &&
                      frames[0].width + frames[1].width == 87,
                      "A narrow view should still contain two nonnegative panes. \(frames)")
            run.resize(600)
            run.finish()
            try check(run.split.primaryPoints == 350, "Re-expanding the window should recover the last divider.")
        },
        Case("SplitPanesModelTests.narrowWindowKeepsTheSavedDivider") {
            let run = Run()
            defer { run.clean() }
            run.restoreSaved(350)
            run.finish(extent: 400)
            try check(run.split.primaryPoints == 220, "A window too narrow for the saved divider should show as much as fits.")
            run.resize(600)
            try check(run.split.primaryPoints == 350, "Widening the window should bring the saved divider back.")
        },
        Case("SplitPanesModelTests.narrowWindowKeepsTheOpeningPosition") {
            let run = Run()
            defer { run.clean() }
            for (extent, points) in [(200, 140), (330, 150), (600, 260), (330, 150)] {
                run.mounted ? run.resize(extent) : run.finish(extent: extent)
                try check(run.split.primaryPoints == points, "The divider is at \(run.split.primaryPoints) of \(extent) points, not at \(points).")
            }
            run.split.dragDivider(to: 145)
            run.resize(600)
            try check(run.split.primaryPoints == 145, "The person's position should replace the app's.")
            // AppKit asks for this again after the layout, too.
            run.split.setFrameSize(NSSize(width: 800, height: run.split.frame.height))
            run.split.resizeSubviews(withOldSize: run.split.frame.size)
            try check(run.split.primaryPoints == 145, "The second pane should take a new width at once, and the first has \(run.split.primaryPoints).")
        },
        Case("SplitPanesModelTests.narrowWindowKeepsThePersonsPosition") {
            let run = Run()
            defer { run.clean() }
            run.restoreSaved(350)
            for (extent, points) in [(300, 140), (600, 350), (300, 140), (600, 350)] {
                run.mounted ? run.resize(extent) : run.finish(extent: extent)
                try check(run.split.primaryPoints == points, "The divider is at \(run.split.primaryPoints) of \(extent) points, not at \(points).")
            }
            run.resize(300)
            run.split.dragDivider(to: 60)
            try check(run.split.primaryPoints == 60, "A drag in a narrow window should stay, not go to \(run.split.primaryPoints).")
            run.resize(310)
            try check(run.split.primaryPoints == 140, "In other room the first pane should have its minimum, not \(run.split.primaryPoints).")
        },
        Case("SplitPanesModelTests.damagedPositionIsIgnored") {
            for text in ["", "wide", "350 points", "nan", "inf", "-350"] {
                let run = Run()
                defer { run.clean() }
                run.restoreSaved(350)
                run.replaceSaved(text)
                run.finish()
                try check(run.split.primaryPoints == 260, "\(Host.quote(text)) should leave the opening position, not \(run.split.primaryPoints).")
            }
        },
        Case("SplitPanesModelTests.restoresSavedDividerInResizedWindow") {
            for collapse: SplitCollapse in [.expanded, .first, .second] {
                let run = Run()
                defer { run.clean() }
                run.restoreSaved(350, collapsed: collapse)
                run.finish(extent: 800)
                let panes = run.split.arrangedSubviews
                try check(run.split.actual == .expanded && run.split.primaryPoints == 350 &&
                          panes[1].frame.width == 450,
                          "Restoring a saved \(collapse) layout should keep the 350-point divider in the wider window.")
            }
        },
        Case("SplitPanesModelTests.stackedSpecDragAndDump") {
            let stub = HostSplitTests.mountStub()
            defer { stub.keys.releaseBytes(); stub.`init`.cmds.releaseBytes() }
            roc_test_engine_set_results(stub)
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.drive(SpecSteps("roc-spec 1"))
            host.start()
            host.apply(wire(children: 2))
            let split = try require(host.node(1).view as? SplitBox, "ui-split should create a native split view.")
            let window = host.primaryWindow
            window.window.contentView?.layoutSubtreeIfNeeded()
            try check(!split.isVertical && split.dividerStyle == .thick,
                      "The stacked split should use a thick divider.")
            let step = SpecSteps.Line(k: 1, verb: "drag-divider", fields: ["1", "split#", "1", "-30"])
            guard case .next = host.perform(step) else { throw ItfProblem("The split spec drag failed.") }
            try check(split.primaryPoints == 80 && split.actual == .expanded, "The stacked split should clamp to its 80-point minimum.")
            try check(window.dumpWindow().contains(where: { $0.contains("(split :axis stacked :primary 80 :collapsed expanded") }),
                      "The dump should report the stacked split's native divider state.")
        },
        Case("SplitPanesModelTests.dispatchesOnlyLiveHandledRequests") {
            var stub = HostSplitTests.mountStub()
            stub.eventCall = { node, handler, payload in
                MainActor.assumeIsolated {
                    SplitPanesModelTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
                }
                payload.releaseBytes()
            }
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
                events.removeAll()
            }
            roc_test_engine_set_results(stub)
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.start()
            host.apply(wire(children: 2, handled: true))
            let split = try require(host.node(1).view as? SplitBox, "Expected a native split.")
            host.primaryWindow.window.contentView?.layoutSubtreeIfNeeded()
            split.dragDivider(to: 120)
            try check(events.isEmpty, "An ordinary drag must send zero Roc turns.")
            split.dragDivider(to: -30)
            try check(events == [QueuedEvent(node: 1, handler: 42, payload: Array("first".utf8))] && split.actual == .expanded,
                      "The live split must send one text payload and restore the declined collapse.")
            host.setAttr(host.node(1), "collapsed", "second")
            try check(events.count == 1 && split.actual == .second, "An engine update must not echo.")
            host.remove(host.node(1))
            split.dragDivider(to: -30)
            try check(events.count == 1, "A removed split cannot send a request.")
        },
    ] + [0, 1, 3].map { count in
        Case("SplitPanesModelTests.rejectsChildCount\(count)", fatalMessage: "ui-split: expected exactly 2 element children, got \(count)") {
            let host = HostSplitTests.makeHost()
            host.apply(wire(children: count))
        }
    }

    private static func wire(children: Int, handled: Bool = false, remember: String = "") -> [UInt8] {
        var batch: [UInt8] = [0]
        func element(_ id: UInt32, parent: UInt32, name: String) {
            batch.append(8)
            for value in [id, parent, 0] { Wire.putU32(&batch, value) }
            batch.append(0)
            Wire.putStr(&batch, "")
            Wire.putStr(&batch, name)
            batch.append(0)
        }
        element(1, parent: 0, name: "ui-split")
        for (name, value) in [("axis", "stacked"), ("divider", "thick"),
                              ("width", "fill"), ("height", "fixed:320"),
                              ("min-primary", "80"), ("min-secondary", "100"),
                              ("opening-primary", "150"), ("remember", remember)] where !value.isEmpty {
            batch.append(9)
            Wire.putU32(&batch, 1)
            batch.append(0)
            Wire.putStr(&batch, "")
            Wire.putStr(&batch, name)
            batch.append(1)
            Wire.putStr(&batch, value)
        }
        if handled {
            batch.append(11)
            Wire.putU32(&batch, 1)
            Wire.putU32(&batch, 42)
            Wire.putStr(&batch, "collapse")
            batch.append(0)
            Wire.putU32(&batch, 0)
        }
        for index in 0..<children { element(UInt32(index + 2), parent: 1, name: "ui-spacer") }
        return batch
    }

    @MainActor
    private final class Run {
        let split = SplitBox()
        private var name: String?
        private(set) var mounted = false
        private var handled = false
        private var accept = false
        private(set) var emitted: SplitCollapse?

        init() {
            _ = NSApplication.shared
            split.hold(NSView(), NSView())
            split.handlesCollapse = { [weak self] in self?.handled == true }
            split.onCollapse = { [weak self] request in
                guard let self else { return }
                self.emitted = request
                if self.accept { self.split.setCollapsed(request) }
            }
        }

        func clean() {
            guard let name else { return }
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasSuffix(name) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        func resize(_ extent: Int) {
            split.setFrameSize(NSSize(width: CGFloat(extent) + split.dividerThickness, height: 250))
            split.needsLayout = true
            split.layoutSubtreeIfNeeded()
        }

        func restoreSaved(_ position: Int, collapsed: SplitCollapse = .expanded) {
            let saved = SplitBox()
            let name = "roc-native-split-test-\(UUID().uuidString)"
            self.name = name
            saved.setAttribute("remember", name)
            saved.setFrameSize(.init(width: 600 + saved.dividerThickness, height: 250))
            saved.layoutSubtreeIfNeeded()
            saved.dragDivider(to: CGFloat(position))
            saved.setCollapsed(collapsed)
            split.setAttribute("remember", name)
        }

        func replaceSaved(_ text: String) {
            guard let name else { return }
            LocalStorage.current.set(LocalStorage.splitPrefix + name, text)
        }

        func finish(extent: Int = 600) {
            if !mounted { mounted = true; resize(extent) }
        }

        func beginDrag(handled: Bool) {
            self.handled = handled
            emitted = nil
            split.beginDividerDrag()
        }

        func endDrag(accept: Bool) {
            self.accept = accept
            split.endDividerDrag()
        }

        func perform(_ step: ItfTrace.State) throws {
            emitted = nil
            var picks = step.picks
            func number(_ key: String) throws -> Int {
                guard let number = picks.removeValue(forKey: key)?.int else { throw ItfProblem("Missing integer pick \(key)") }
                return number
            }
            func boolean(_ key: String) throws -> Bool {
                guard case .bool(let flag) = picks.removeValue(forKey: key) else { throw ItfProblem("Missing Boolean pick \(key)") }
                return flag
            }
            switch step.action {
            case "init": break
            case "finish": finish()
            case "restoreSaved": restoreSaved(try number("saved"))
            case "beginDrag": beginDrag(handled: try boolean("handled"))
            case "dragTo": split.moveDivider(to: CGFloat(try number("points")))
            case "endDrag": endDrag(accept: try boolean("accept"))
            case "resize": resize(try number("extent"))
            case "engineSetCollapsed":
                guard case .text(let word) = picks.removeValue(forKey: "wanted"), let value = SplitCollapse(rawValue: word) else {
                    throw ItfProblem("Missing collapse pick")
                }
                split.setCollapsed(value)
            default: throw ItfProblem("Unknown split action \(step.action)")
            }
            try check(picks.isEmpty, "Unexpected picks in \(step.action).")
        }

        var observed: [String: ItfValue] {
            [
                "actual": .text(split.actual.rawValue), "wants": .text(split.wants.rawValue),
                "position": .int(split.primaryPoints), "emitted": .text(emitted?.rawValue ?? ""),
            ]
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Run()
        defer { run.clean() }
        for index in trace.states.indices {
            let step = try trace.state(at: index)
            guard case .record(let envelope) = step.values, case .record(let fields) = envelope["state"] else {
                throw ItfProblem("Missing split model state")
            }
            try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                           problem: "Swift stopped during \(step.action)", expected: step.values.description,
                                           observed: ItfValue.record(run.observed), stopped: true).description))
            do {
                try run.perform(step)
                for (key, value) in run.observed {
                    try check(fields[key] == value, "Split model field \(key) differs after \(step.action).")
                }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: step.values.description, observed: ItfValue.record(run.observed))
            }
        }
        return trace.states.count - 1
    }
}
