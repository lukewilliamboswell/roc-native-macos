import Foundation

@MainActor
enum KeyFocusModelTests {
    static let model = "key_focus"
    static let cases = [
        Case("KeyFocusModelTests.removeFocusedRowTest") { try removeFocusedRow() },
        Case("KeyFocusModelTests.removeLastRowTest") { try removeLastRow() },
        Case("KeyFocusModelTests.switchTabsTest") { try switchTabs() },
        Case("KeyFocusModelTests.openerRemovedUnderSheetTest") { try openerRemovedUnderSheet() },
        Case("KeyFocusModelTests.focusMountedSameTurnTest") { try focusMountedSameTurn() },
        Case("KeyFocusModelTests.forgetWholeTreeTest") { try forgetWholeTree() },
        Case("KeyFocusModelTests.seededWalk") { try seededWalk() },
    ]

    private final class View: NSObject {
        let id: Int
        var parent = 0
        var enabled = true
        init(_ id: Int) { self.id = id }
    }

    private final class Window: FocusWindow {
        let views: [View]
        let focus = KeyFocus()
        var mounted: [View] = []
        var loop: [View] = []
        var focusResponder: View?
        var refs: [View?] = []
        var sheet = false

        var responder: Int { focusResponder?.id ?? 0 }
        var fallback: Int { (focus.fallback as? View)?.id ?? 0 }

        init(_ count: Int = 4) {
            views = (1...count).map(View.init)
        }

        func view(_ id: Int) -> View { views[id - 1] }

        var currentFocus: NSObject? { focusResponder }
        func focusOrder() -> [NSObject] { loop.filter { canFocus($0) } }
        func canRestoreFocus(_ view: NSObject) -> Bool { canFocus(view as! View) }
        func restoreFocus(_ view: NSObject?) -> Bool { setFocus(view as? View) }

        func canFocus(_ view: View) -> Bool {
            view.enabled && mounted.contains { $0 === view }
        }

        @discardableResult func setFocus(_ view: View?) -> Bool {
            guard !sheet else { return false }
            if let view, !canFocus(view) { return false }
            focusResponder = view
            return true
        }

        func mount(_ id: Int, parent: Int) {
            let view = view(id)
            view.parent = parent
            view.enabled = true
            mounted.append(view)
        }

        func forget(_ parent: Int) {
            focus.forget(in: self) { parent == 0 || ($0 as! View).parent == parent }
            mounted.removeAll { parent == 0 || $0.parent == parent }
        }

        func removeRow(_ id: Int) {
            focus.forget(in: self) { ($0 as! View).id == id }
            mounted.removeAll { $0.id == id }
        }

        func setEnabled(_ id: Int, _ enabled: Bool) {
            if !enabled { focus.forget(in: self) { ($0 as! View).id == id } }
            view(id).enabled = enabled
        }

        func sync() {
            loop = mounted.filter { $0.enabled }
            focus.sync(in: self)
            for ref in refs { setFocus(ref) }
            refs.removeAll()
        }

        func beginSheet() {
            focus.beginSheet(in: self)
            sheet = true
        }

        func endSheet() {
            sheet = false
            focus.endSheet(in: self)
        }

        func tab(back: Bool = false) {
            let order = back ? Array(loop.reversed()) : loop
            let next = order.firstIndex { $0 === focusResponder }.map { $0 + 1 } ?? 0
            setFocus(order.isEmpty ? nil : order[next % order.count])
        }

        var observed: ItfValue {
            .record(["loop": .list(loop.map { .int($0.id) }), "responder": .int(responder), "fallback": .int(fallback)])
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
            case "refFocus": refs.append(view(try int("view")))
            case "refBlur": refs.append(nil)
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
        let fields = Set(["loop", "responder", "fallback"])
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
        run.refs.append(run.view(1))
        run.sync()
        run.removeRow(1)
        run.sync()
        try check(run.responder == 2 && run.loop.map(\.id) == [2, 3], "Focus missed the row replacing the removed row.")
    }

    private static func removeLastRow() throws {
        let run = Window()
        run.mount(1, parent: 1)
        run.mount(2, parent: 2)
        run.refs.append(run.view(1))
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
        run.refs.append(run.view(1))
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
        run.refs.append(run.view(1))
        run.sync()
        try check(run.responder == 1, "The focus request arrived before the control was mounted.")
    }

    private static func forgetWholeTree() throws {
        let run = Window()
        for id in 1...4 { run.mount(id, parent: 1) }
        run.refs.append(run.view(3))
        run.sync()
        run.forget(0)
        run.sync()
        try check(run.responder == 0 && run.loop.isEmpty, "Reload kept the responder from the old page.")
    }

    private static func seededWalk() throws {
        let run = Window(60)
        for id in 1...60 { run.mount(id, parent: id % 2 + 1) }
        run.sync()
        var seed: UInt64 = 23
        for _ in 0..<300 {
            seed = seed &* 6364136223846793005 &+ 1
            let id = Int((seed >> 32) % 60) + 1
            run.setEnabled(id, true)
            run.refs.append(run.view(id))
            run.sync()
            let old = run.loop.map(\.id)
            let index = try require(old.firstIndex(of: id), "The requested view was absent from the loop.")
            run.setEnabled(id, false)
            run.sync()
            let expected = old.count == 1 ? 0 : old[(index + 1) % old.count]
            try check(run.responder == expected && run.loop.map(\.id) == old.filter { $0 != id },
                      "Disabling view \(id) broke forward focus recovery or layout order.")
            run.setEnabled(id, true)
            run.sync()
            try check(run.responder == expected, "Reenabling a view took focus from its successor.")
        }
    }
}
