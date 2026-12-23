import Foundation
@testable import HostCore
@testable import HostTestSupport

/// Replays `models/cmd_process.qnt` against `ProcessLife`, with a system that does what
/// each step asks for. `CmdTests` has real programs.
@MainActor
enum CmdProcessModelTests {
    static let model = "cmd_process"

    static let cases: [Case] = [
        Case("CmdProcessModelTests.theNumberIsLeftAlone") {
            var life = ProcessLife()
            try check(life.kill() == .init(), "A program that did not start was signalled.")
            _ = life.start(isEnding: false)
            try check(life.found(.exited(3)) == .init() && life.kill().signals, "What a program started can't be ended after it.")
            try check(life.found(.signalled(9)) == .init() && life.exit == .exited(3), "The end of a program changed.")
            try check(life.close() == .init(signals: true, reaps: true), "A close did not take the end.")
            try check(life.kill() == .init() && life.close() == .init() && life.found(.exited(0)) == .init(), "A number was used after its end was taken.")
        },
    ]

    private struct Run {
        var life = ProcessLife()
        var leader = "Nothing", end = "Unknown", helper = false, strayed = false, isQuitting = false, isGone = false

        private mutating func act(_ step: ProcessLife.Step) {
            if step.signals {
                helper = false
                if leader == "Taken" { strayed = true }
                if leader == "Runs" { (leader, end) = ("Waits", "Killed") }
            }
            if step.reaps { leader = "Taken" }
        }

        private func name(_ exit: ProcessExit?) -> String {
            switch exit {
            case nil: "Unknown"
            case .exited: "Ended"
            case .signalled: "Killed"
            }
        }

        mutating func perform(_ step: ItfTrace.State) throws {
            guard case .record(let values) = step.values, case .record(let state) = values["state"] else { throw ItfProblem("Expected a state") }
            switch step.action {
            case "init": self = Run()
            case "spawn": leader = "Runs"
            case "list": act(life.start(isEnding: isQuitting))
            case "envExits": (leader, end) = ("Waits", "Ended")
            case "envStartsHelper": helper = true
            case "find": act(life.found(end == "Killed" ? .signalled(9) : .exited(0)))
            case "kill": act(life.kill())
            case "close": act(life.close())
            case "quit": isQuitting = true
            case "exit":
                isGone = true
                act(life.kill())
            default: throw ItfProblem("Unknown action \(step.action)")
            }
            func variant(_ name: String) -> ItfValue { .variant(name, .tuple([])) }
            let mine: ItfValue = .record([
                "leader": variant(leader), "end": variant(end), "helper": .bool(helper), "listed": .bool(life.isStarted),
                "told": variant(name(life.exit)), "closed": .bool(life.isClosed), "quitting": .bool(isQuitting), "gone": .bool(isGone), "strayed": .bool(strayed),
            ])
            guard mine == .record(state) else { throw ItfProblem("\(mine) differs from \(ItfValue.record(state))") }
            try check(life.isReaped == (leader == "Taken"), "The host and the system differ about the number.")
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Run()
        for index in trace.states.indices {
            let expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: .text(run.leader), stopped: true).description))
                try run.perform(step)
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: .text(run.leader))
            }
        }
        return trace.states.count - 1
    }
}
