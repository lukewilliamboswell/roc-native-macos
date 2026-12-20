import Foundation

@MainActor
enum WindowOwnershipModelTests {
    static let model = "window_ownership"
    static let cases = [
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
        Case("WindowOwnershipModelTests.seededWalk") { try seededWalk() },
    ]

    @MainActor private final class Window {
        let alerts = AlertPresentations()
        /// This queue stands in for AppKit's beginSheet/endSheet calls.
        var queue: [Int] = []
    }

    @MainActor private final class Walk {
        let windows = [1: Window(), 2: Window()]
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
            for window in windows.values { window.alerts.retire() }
            slots.removeAll()
            retired = true
            syncPending = false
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
                            "lastDelivery": .int(lastDelivery), "syncPending": .bool(syncPending)])
        }

        func perform(_ step: ItfTrace.State) throws {
            var picks = step.picks
            func int(_ name: String) throws -> Int {
                guard let value = picks.removeValue(forKey: name)?.int else { throw ItfProblem("Missing \(name)") }
                return value
            }
            switch step.action {
            case "init": break
            case "mountAlert": mount(try int("alert"), owner: try int("owner"))
            case "sync": sync()
            case "chooseButton": choose(try int("alert"), id: try int("presentation"))
            case "dispatchAnswer": dispatch(try int("alert"), id: try int("presentation"))
            case "unmountAlert": unmount(try int("alert"))
            case "retire": retire()
            default: throw ItfProblem("Unknown alert action \(step.action)")
            }
            try check(picks.isEmpty && !staleCallback, "Unexpected picks or cancellation callback in \(step.action).")
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let run = Walk()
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
        for _ in 0..<12 {
            let run = Walk()
            for _ in 0..<150 {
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
