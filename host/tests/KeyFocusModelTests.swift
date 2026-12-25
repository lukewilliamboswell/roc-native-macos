import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum KeyFocusModelTests {
    static let model = "key_focus"
    static let cases: [Case] = [
        Case("KeyFocusModelTests.removeFocusedRowTest") { try removeFocusedRow() },
        Case("KeyFocusModelTests.removeLastRowTest") { try removeLastRow() },
        Case("KeyFocusModelTests.switchTabsTest") { try switchTabs() },
        Case("KeyFocusModelTests.openerRemovedUnderSheetTest") { try openerRemovedUnderSheet() },
        Case("KeyFocusModelTests.focusMountedSameTurnTest") { try focusMountedSameTurn() },
        Case("KeyFocusModelTests.forgetWholeTreeTest") { try forgetWholeTree() },
        Case("KeyFocusModelTests.focusAfterAddTest") { try focusAfterAdd() },
        Case("KeyFocusModelTests.focusThenForgetTest") { try focusThenForget() },
        Case("KeyFocusModelTests.twoRefsOneTurnTest") { try twoRefsOneTurn() },
        Case("KeyFocusModelTests.focusKeepsIssuedTargetTest") { try focusKeepsIssuedTarget() },
        Case("KeyFocusModelTests.focusSkipsReplacedTargetTest") { try focusSkipsReplacedTarget() },
        Case("KeyFocusModelTests.focusReissuedAfterRenameTest") { try focusReissuedAfterRename() },
        Case("KeyFocusModelTests.missingNameStaysUnresolvedTest") { try missingNameStaysUnresolved() },
        Case("KeyFocusModelTests.oldKeyMissesRecoveredTest") { try oldKeyMissesRecovered() },
        Case("KeyFocusModelTests.focusAfterRecoveryTest") { try focusAfterRecovery() },
        Case("KeyFocusModelTests.oldTabChoosesTest") { try oldTabChooses() },
        Case("KeyFocusModelTests.keysWithoutATimeAreNew") { try keysWithoutATimeAreNew() },
        Case("KeyFocusModelTests.manyRecoveries") { try manyRecoveries() },
        Case("KeyFocusModelTests.seededWalk") { try seededWalk() },
    ]

    private final class View: NSObject {
        let id: Int
        let slot: Int
        let parent: Int
        var enabled = true

        init(id: Int, slot: Int, parent: Int) {
            self.id = id
            self.slot = slot
            self.parent = parent
        }
    }

    private final class Window: FocusWindow {
        // Preserve identities for the replay's fallback observations, even after removal.
        private var views: [View] = []
        private(set) var time = 1.0
        private(set) lazy var focus = KeyFocus { [unowned self] in time }
        var mounted: [View] = []
        var loop: [View] = []
        var focusResponder: View?
        var names: [Int: View] = [:]
        var selected = false
        var sheet = false
        var takenBy = 0

        var responder: Int { focusResponder?.id ?? 0 }
        var fallback: Int { (focus.fallback as? View)?.id ?? 0 }

        private func view(in slot: Int) -> View { mounted.first { $0.slot == slot }! }

        var currentFocus: NSObject? { focusResponder }
        func focusOrder() -> [NSObject] { loop.filter { canFocus($0) } }
        func canRestoreFocus(_ view: NSObject) -> Bool { canFocus(view as! View) }
        func restoreFocus(_ view: NSObject?) -> Bool { setFocus(view as? View) }
        func selectFocusedText() { selected = true }

        func nameView(_ slot: Int, _ name: Int) {
            let target = view(in: slot)
            names = names.filter { $0.value !== target }
            if name != 0 { names[name] = target }
        }

        func ref(_ operation: KeyFocus.Operation, _ name: Int) {
            guard let target = names[name] else { return }
            focus.request(operation) { [weak target] in target }
        }

        func canFocus(_ view: View) -> Bool {
            view.enabled && mounted.contains { $0 === view }
        }

        @discardableResult func setFocus(_ view: View?) -> Bool {
            guard !sheet else { return false }
            if let view, !canFocus(view) { return false }
            if focusResponder !== view { selected = false }
            focusResponder = view
            return true
        }

        func mount(_ slot: Int, parent: Int) {
            let target = View(id: views.count + 1, slot: slot, parent: parent)
            views.append(target)
            mounted.append(target)
        }

        func forget(_ parent: Int) {
            focus.forget(in: self) { parent == 0 || ($0 as! View).parent == parent }
            mounted.removeAll { parent == 0 || $0.parent == parent }
            names = names.filter { parent != 0 && $0.value.parent != parent }
        }

        func removeRow(_ slot: Int) {
            guard let target = mounted.first(where: { $0.slot == slot }) else { return }
            focus.forget(in: self) { $0 === target }
            mounted.removeAll { $0 === target }
            names = names.filter { $0.value !== target }
        }

        func setEnabled(_ slot: Int, _ enabled: Bool) {
            let target = view(in: slot)
            if !enabled { focus.forget(in: self) { $0 === target } }
            target.enabled = enabled
        }

        func sync() {
            loop = mounted.filter { $0.enabled }
            time += 1
            focus.sync(in: self)
        }

        /// Whether the control that has the focus takes a key that was typed then.
        func takes(at time: Double) -> Bool {
            if case .focus = focus.target(ofKeyAt: time, in: self) { true } else { false }
        }

        func key(at time: Double) { takenBy = takes(at: time) ? responder : 0 }

        func newKey() {
            time += 1
            key(at: time)
        }

        func beginSheet() {
            focus.beginSheet(in: self)
            sheet = true
        }

        func endSheet() {
            sheet = false
            time += 1
            focus.endSheet(in: self)
        }

        func tab(back: Bool = false) {
            time += 1
            _ = takes(at: time)
            let order = back ? Array(loop.reversed()) : loop
            let next = order.firstIndex { $0 === focusResponder }.map { $0 + 1 } ?? 0
            setFocus(order.isEmpty ? nil : order[next % order.count])
        }

        var observed: ItfValue {
            .record([
                "loop": .list(loop.map { .int($0.id) }), "responder": .int(responder), "fallback": .int(fallback),
                "names": .map(Dictionary(uniqueKeysWithValues: names.map { (.int($0.key), .int($0.value.id)) })),
                "selected": .bool(selected), "takenBy": .int(takenBy), "recovered": .bool(!takes(at: 0.5)),
            ])
        }

        func perform(_ step: ItfTrace.State) throws {
            var picks = step.picks
            func int(_ name: String) throws -> Int {
                guard let value = picks.removeValue(forKey: name)?.int else { throw ItfProblem("Missing \(name)") }
                return value
            }
            switch step.action {
            case "init", "sync": sync()
            case "mount": mount(try int("view"), parent: try int("parent"))
            case "forget": forget(try int("subtree"))
            case "removeRow": removeRow(try int("row"))
            case "setEnabled":
                guard case .bool(let enabled) = picks.removeValue(forKey: "on") else { throw ItfProblem("Missing on") }
                setEnabled(try int("view"), enabled)
            case "applyAttr": _ = try int("view")
            case "tab": tab()
            case "backTab": tab(back: true)
            case "oldKey": key(at: 0.5)
            case "oldTab": focus.choose()
            case "newKey": newKey()
            case "nameView", "renameView": nameView(try int("view"), try int("name"))
            case "refFocus": ref(.focus, try int("name"))
            case "refBlur": ref(.blur, try int("name"))
            case "refSelect": ref(.selectText, try int("name"))
            case "beginSheet": beginSheet()
            case "endSheet": endSheet()
            default: throw ItfProblem("Unknown key focus action \(step.action)")
            }
            try check(picks.isEmpty, "Unexpected picks in \(step.action).")
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Window()
        let fields = Set(["loop", "responder", "fallback", "names", "selected", "takenBy", "recovered"])
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let envelope) = step.values, case .record(let state) = envelope["state"],
                      fields.isSubset(of: state.keys) else { throw ItfProblem("Missing key focus state") }
                let wanted = ItfValue.record(state.filter { fields.contains($0.key) })
                expected = wanted.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)", expected: expected,
                                               observed: run.observed, stopped: true).description))
                try run.perform(step)
                try check(run.observed == wanted, "Key focus state differs after \(step.action).")
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index, problem: String(describing: error),
                                    expected: expected, observed: run.observed)
            }
        }
        return trace.states.count - 1
    }

    private static func removeFocusedRow() throws {
        let run = Window()
        for id in 1...3 { run.mount(id, parent: 1) }
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        run.removeRow(1)
        run.sync()
        try check(run.responder == 2 && run.loop.map(\.id) == [2, 3], "Focus missed the row replacing the removed row.")
    }

    private static func removeLastRow() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        run.removeRow(1)
        run.sync()
        try check(run.responder == 2, "Focus missed the control after the list.")
    }

    private static func switchTabs() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.sync()
        run.forget(1)
        run.mount(2, parent: 2)
        run.sync()
        run.tab()
        try check(run.responder == 2 && run.loop.map(\.id) == [2], "A late page was missing from the loop.")
    }

    private static func openerRemovedUnderSheet() throws {
        let run = Window()
        for id in 1...3 { run.mount(id, parent: 1) }
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        run.beginSheet()
        run.removeRow(1)
        run.removeRow(2)
        run.sync()
        try check(run.responder == 1 && run.fallback == 2, "A live sheet lost its deferred recovery.")
        run.endSheet()
        try check(run.responder == 3, "The sheet did not skip the removed opener and its removed neighbour.")
        run.beginSheet()
        run.mount(4, parent: 2)
        run.sync()
        run.endSheet()
        try check(run.responder == 3, "The mounted opener did not keep focus.")
    }

    private static func focusMountedSameTurn() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        try check(run.responder == 1, "The focus request arrived before the control was mounted.")
    }

    private static func forgetWholeTree() throws {
        let run = Window()
        for id in 1...4 { run.mount(id, parent: 1) }
        run.nameView(3, 3)
        run.ref(.focus, 3)
        run.sync()
        run.forget(0)
        run.sync()
        try check(run.responder == 0 && run.loop.isEmpty, "Reload kept the responder from the old page.")
    }

    private static func focusAfterAdd() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.nameView(1, 1)
        run.sync()
        run.mount(2, parent: 2)
        run.ref(.focus, 1)
        try check(run.responder == 0, "The request ran before layout.")
        run.sync()
        try check(run.responder == 1 && run.loop.map(\.id) == [1, 2], "The draft did not regain focus after the add.")
    }

    private static func focusThenForget() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        run.ref(.focus, 1)
        run.removeRow(1)
        run.sync()
        try check(run.responder == 2 && run.names[1] == nil, "A removed view's name or focus survived layout.")
        run.nameView(2, 1)
        run.ref(.selectText, 1)
        run.sync()
        try check(run.responder == 2 && run.selected, "The next control could not claim the released name.")
    }

    private static func twoRefsOneTurn() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.nameView(2, 2)
        run.ref(.focus, 1)
        run.ref(.selectText, 2)
        run.sync()
        try check(run.responder == 2 && run.selected, "The second request did not focus and select the text.")
        run.ref(.blur, 1)
        run.ref(.focus, 5)
        run.ref(.focus, 1)
        run.setEnabled(1, false)
        run.sync()
        try check(run.responder == 2 && run.selected, "A stale request changed the responder or selection.")
    }

    private static func focusKeepsIssuedTarget() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.nameView(1, 2)
        run.nameView(2, 1)
        run.sync()
        try check(run.responder == 1 && run.names[1]?.id == 2, "A queued focus request followed a renamed reference.")
    }

    private static func focusSkipsReplacedTarget() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.nameView(2, 2)
        run.ref(.selectText, 2)
        run.sync()
        run.ref(.focus, 1)
        run.removeRow(1)
        try check(run.names[1] == nil, "Removing a view did not release its name in the same batch.")
        run.mount(1, parent: 1)
        run.nameView(1, 1)
        run.sync()
        try check(run.responder == 2 && run.selected, "A queued focus request reached the replacement view.")
        run.ref(.focus, 1)
        run.sync()
        try check(run.responder == 3 && !run.selected, "A new focus request missed the replacement view.")
    }

    private static func focusReissuedAfterRename() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.nameView(1, 2)
        run.nameView(2, 1)
        run.ref(.selectText, 1)
        run.nameView(2, 0)
        run.sync()
        try check(run.responder == 2 && run.selected, "Reissuing a reference did not select text on its new target.")
    }

    private static func missingNameStaysUnresolved() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.ref(.selectText, 1)
        run.sync()
        run.ref(.focus, 2)
        run.nameView(2, 2)
        run.sync()
        try check(run.responder == 1 && run.selected, "An unresolved request picked up a name registered later.")
    }

    /// Two controls, and the first had the focus before it left.
    private static func recovered(_ then: (Window) -> Void = { _ in }) -> Window {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        run.removeRow(1)
        then(run)
        run.sync()
        return run
    }

    private static func oldKeyMissesRecovered() throws {
        let run = recovered()
        run.key(at: 0.5)
        try check(run.responder == 2 && run.takenBy == 0, "A key for the removed control came to the next one.")
        run.beginSheet()
        run.endSheet()
        run.key(at: 0.5)
        try check(run.takenBy == 0, "A sheet made the next control a chosen one.")
        run.newKey()
        try check(run.takenBy == 2, "A key that was typed since did not come to the control.")
    }

    private static func focusAfterRecovery() throws {
        let run = recovered { run in
            run.mount(3, parent: 1)
            run.nameView(3, 3)
            run.ref(.focus, 3)
        }
        run.key(at: 0.5)
        try check(run.takenBy == 3, "A key missed the control to which the app moved the focus.")
    }

    private static func oldTabChooses() throws {
        let run = recovered()
        run.focus.choose()
        run.key(at: 0.5)
        try check(run.takenBy == 2, "A key after Tab missed the control.")
    }

    private static func keysWithoutATimeAreNew() throws {
        let run = recovered()
        run.key(at: 0)
        try check(run.takenBy == 2, "A key without a time was held back.")
        run.key(at: 0.5)
        try check(run.takenBy == 0, "A key without a time chose the control.")
        run.key(at: run.time)
        try check(run.takenBy == 2, "A key from the moment of the recovery was held back.")
    }

    /// Each key belongs to the control that had the focus when it was typed.
    private static func manyRecoveries() throws {
        let run = Window(), names = (1...20).map { NSNumber(value: $0) }
        for id in 1...20 { run.mount(id, parent: 1) }
        run.nameView(1, 1)
        run.ref(.focus, 1)
        run.sync()
        var times: [Double] = []
        for id in 1...19 {
            times.append(run.time)
            run.removeRow(id)
            run.focus.leave(run.focusResponder!, names[id - 1])
            run.sync()
        }
        let left: [Int?] = times.map { time in
            if case .left(let name) = run.focus.target(ofKeyAt: time, in: run) { (name as? NSNumber)?.intValue } else { 0 }
        }
        try check(left == Array(repeating: nil, count: 12) + (13...19).map { $0 }, "The keys belong to \(left).")
    }

    private static func seededWalk() throws {
        let run = Window()
        for id in 1...60 { run.mount(id, parent: id % 2 + 1) }
        run.sync()
        var seed: UInt64 = 23
        var walk = Coverage()
        for _ in 0..<80 {
            seed = seed &* 6364136223846793005 &+ 1
            let id = Int((seed >> 32) % 60) + 1
            run.setEnabled(id, true)
            run.nameView(id, id)
            run.ref(.focus, id)
            run.sync()
            let old = run.loop.map(\.id)
            let index = try require(old.firstIndex(of: id), "The requested view was absent from the loop.")
            run.setEnabled(id, false)
            run.sync()
            walk.reach(index + 1 == old.count ? "wrap to the first view" : "go to the next view")
            let expected = old.count == 1 ? 0 : old[(index + 1) % old.count]
            try check(run.responder == expected && run.loop.map(\.id) == old.filter { $0 != id },
                      "Disabling view \(id) broke forward focus recovery or layout order.")
            run.setEnabled(id, true)
            run.sync()
            try check(run.responder == expected, "Reenabling a view took focus from its successor.")
        }
        try walk.requireAll(["wrap to the first view", "go to the next view"])
    }
}
