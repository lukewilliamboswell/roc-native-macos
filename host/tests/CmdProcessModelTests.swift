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
            try check(!life.kill(), "A program that did not start was signalled.")
            _ = life.start(isEnding: false)
            try check(!life.found(.exited(3)) && life.kill(), "What a program started can't be ended after it.")
            try check(!life.signalled(noneIsLeft: true) && !life.found(.signalled(9)) && life.exit == .exited(3), "The end of a program changed.")
            try check(life.close() && !life.signalled(noneIsLeft: false) && life.found(.exited(3)), "A close forgot what still runs.")
            try check(life.signalled(noneIsLeft: true), "A close did not take the end.")
            try check(!life.kill() && !life.close() && !life.found(.exited(0)), "A number was used after its end was taken.")
        },
        Case("CmdProcessModelTests.theSignalsStop") {
            var life = ProcessLife()
            _ = life.start(isEnding: false)
            try check(life.close() && !life.signalled(noneIsLeft: false) && life.pause == nil, "The end of the program was not waited for.")
            var pauses: [Int] = []
            // Somebody in the group can't be ended.
            while life.found(.signalled(9)), !life.signalled(noneIsLeft: false) { pauses.append(life.pause ?? 0) }
            try check(pauses == (0..<10).map { 1 << $0 } && life.isReaped && !life.isEnding && life.pause == nil, "The signals went on: \(pauses)")
        },
    ]

    private struct Run {
        var life = ProcessLife()
        var leader = "Nothing", end = "Unknown", forks = false, isDoomed = false, helper = false, strayed = false
        var isQuitting = false, quitEnds = false, isGone = false

        private mutating func signal(_ signals: Bool) {
            guard signals else { return }
            let noneIsLeft = leader != "Runs" && !helper
            helper = false
            if leader == "Taken" { strayed = true }
            if leader == "Runs" {
                if forks { isDoomed = true } else { (leader, end) = ("Waits", "Killed") }
            }
            if life.signalled(noneIsLeft: noneIsLeft) { leader = "Taken" }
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
            case "list": signal(life.start(isEnding: isQuitting))
            case "envExits": (leader, end) = ("Waits", "Ended")
            case "envForks": forks = true
            case "envForked":
                (forks, helper) = (false, true)
                if isDoomed { (isDoomed, leader, end) = (false, "Waits", "Killed") }
            case "find": signal(life.found(end == "Killed" ? .signalled(9) : .exited(0)))
            case "kill": signal(life.kill())
            case "close": signal(life.close())
            case "quit": isQuitting = true
            case "quitEnd":
                quitEnds = true
                signal(life.kill())
            case "exit": isGone = true
            default: throw ItfProblem("Unknown action \(step.action)")
            }
            func variant(_ name: String) -> ItfValue { .variant(name, .tuple([])) }
            let mine: ItfValue = .record([
                "leader": variant(leader), "end": variant(end), "forks": .bool(forks), "doomed": .bool(isDoomed), "helper": .bool(helper),
                "listed": .bool(life.isStarted), "told": variant(name(life.exit)), "closed": .bool(life.isClosed), "ending": .bool(life.isEnding),
                "quitting": .bool(isQuitting), "quitEnds": .bool(quitEnds), "gone": .bool(isGone), "strayed": .bool(strayed),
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
