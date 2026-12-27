import Foundation
import HostCore

@MainActor
final class TraceProbe: Probe {
    private struct Turn {
        let start: UInt64
        var engineDone: UInt64 = 0
        var bytes = 0
    }

    private var turns: [Turn] = []

    func turnBegan(_ kind: TurnKind, at: UInt64) {
        turns.append(Turn(start: at))
    }

    func engineReturned(batchBytes: Int, at: UInt64) {
        let current = turns.count - 1
        turns[current].engineDone = at
        turns[current].bytes = batchBytes
    }

    func turnEnded(at: UInt64) {
        guard let turn = turns.popLast() else { return }
        let engineMS = Int(HostClock.elapsed(from: turn.start, to: turn.engineDone) / 1_000_000)
        let hostMS = Int(HostClock.elapsed(from: turn.engineDone, to: at) / 1_000_000)
        note { "turn: engine \(engineMS) ms, host \(hostMS) ms, \(turn.bytes) bytes" }
    }

    func requestEnded(id: UInt64, kind: UInt16, outcome: RequestEnd, elapsed: UInt64, at: UInt64) {
        note { "request \(id) kind \(Int(kind)) \(outcome.rawValue) in \(elapsed) ns" }
    }

    func note(_ line: () -> String) {
        fputs(line() + "\n", __stderrp)
    }
}
