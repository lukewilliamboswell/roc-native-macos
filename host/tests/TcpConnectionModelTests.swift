import Foundation
@testable import HostCore
@testable import HostTestSupport

/// Replays `models/tcp_connection.qnt` against `TcpState`, whose pieces and
/// lines are here as small as the model's. The driver has the two events and the two calls that
/// wait, as `TcpConnection` has them.
@MainActor
enum TcpConnectionModelTests {
    static let model = "tcp_connection"
    nonisolated private static let piece = 3, line = 5

    static let cases: [Case] = [
        Case("TcpConnectionModelTests.seededWalk") {
            var seed: UInt64 = 0x7c9_ab1e
            func draw(_ bound: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int(seed >> 32) % bound
            }
            for _ in 0..<400 {
                var run = Run()
                var peerLeft = 60
                for _ in 0..<80 {
                    switch draw(10) {
                    case 0 where run.wants == 0: run.startRead(1 + draw(5))
                    case 1 where run.wants != 0 && run.readable: run.lookToRead()
                    case 2 where run.wants != 0 && draw(4) == 0: run.readTimesOut()
                    case 3 where run.left < 0: run.startWrite(draw(9))
                    case 4 where run.left >= 0 && run.writable: run.lookToWrite()
                    case 5 where run.state.isReceiving:
                        let count = min(draw(piece + 1), peerLeft), last = count == 0 || draw(20) == 0
                        peerLeft -= count
                        let ends = Set((0..<count).filter { _ in draw(4) == 0 })
                        run.received(count, ends: ends, last: last, fails: draw(30) == 0)
                    case 6 where run.state.sending > 0: run.sent(fails: draw(30) == 0)
                    case 7 where draw(20) == 0 && run.state.failure == nil && !run.state.isClosed: run.fails()
                    case 8 where draw(30) == 0 && !run.state.isClosed: run.shut()
                    case 9 where run.wants == 0: run.startLine()
                    default: break
                    }
                    let state = run.state
                    try check(run.wants >= 0 || state.held <= line && state.searched == state.held, "A line read waits with more than a line: \(run)")
                    try check(run.looked <= run.came, "A byte was searched twice: \(run)")
                    try check(run.readSaid != "line" || run.breaks.contains(run.read - 1), "A line has another end than its own: \(run)")
                    try check(state.isClosed || run.read + state.held + state.kept == run.came, "A byte was lost or came twice: \(run)")
                    try check(state.kept <= piece && !(state.isReceiving && state.kept > 0), "More than one receive was held: \(run)")
                    try check(run.receives <= run.reads + run.more && run.cancels == (state.isClosed ? 1 : 0), "A receive without a read, or a second end: \(run)")
                    let isOver = state.isClosed || state.isDrained && !state.isReceiving
                    try check(run.wants == 0 || run.readable || !(state.kept > 0 || isOver), "A read was not told: \(run)")
                    try check(run.left < 0 || run.writable || state.sending > 0 && !state.isClosed, "A write was not told: \(run)")
                }
            }
        },
        Case("TcpConnectionModelTests.aFailureComesAfterTheLastBytes") {
            var state = TcpState()
            try check(state.read(most: 9) == .receive, "The read asked for nothing.")
            state.fail(.reset)
            try check(state.read(most: 9) == .wait, "The failure did not wait for the receive.")
            try check(state.received(2, isLast: false, failure: .reset) && state.read(most: 9) == .take(2), "The last bytes were lost.")
            try check(state.read(most: 9) == .receive, "Bytes behind the failure were left with macOS.")
            try check(state.received(0, isLast: true, failure: .reset) && state.read(most: 9) == .end(.reset), "The failure was lost.")
        },
        Case("TcpConnectionModelTests.whyItDidNotOpen") {
            let causes: [(TcpCause, TcpRefusal)] = [
                (.posix(ECONNREFUSED), .refused), (.posix(ENETUNREACH), .unreachable), (.posix(EHOSTUNREACH), .unreachable),
                (.posix(ENETDOWN), .unreachable), (.posix(ETIMEDOUT), .timedOut), (.dns(-65538), .nameNotFound), (.dns(-65554), .nameNotFound),
                (.dns(-65563), .unavailable(.dns(-65563))), (.posix(EACCES), .unavailable(.posix(EACCES))),
                (.tls(-9836), .untrusted(.handshakeFailed(-9836))), (.tls(-9824), .untrusted(.handshakeFailed(-9824))),
                (.posix(ECONNRESET), .unavailable(.posix(ECONNRESET))), (.posix(EPIPE), .unavailable(.posix(ECONNRESET))),
                (.tls(-9805), .unavailable(.posix(ECONNRESET))), (.tls(-9806), .unavailable(.posix(ECONNRESET))),
                (.tls(-9816), .unavailable(.posix(ECONNRESET))),
            ]
            for (cause, refusal) in causes { try check(TcpRefusal(cause) == refusal, "\(cause) is \(TcpRefusal(cause)).") }
            let ends: [(TcpCause, TcpEnd)] = [
                (.posix(ECONNRESET), .reset), (.posix(EPIPE), .reset), (.posix(ETIMEDOUT), .timedOut), (.posix(EIO), .unavailable(.posix(EIO))),
                (.tls(-9816), .unavailable(.tls(-9816))),
            ]
            for (cause, end) in ends { try check(TcpEnd(cause) == end, "\(cause) is \(TcpEnd(cause)).") }

            // What macOS says while it waits, in order, and what the job hears before and at the end of its time.
            let waits: [([TcpRefusal?], Bool, TcpOpening?, TcpOpening)] = [
                ([], false, nil, .failed(.timedOut)),
                ([.unreachable], false, nil, .failed(.unreachable)),
                ([.unreachable, nil], false, nil, .failed(.unreachable)),
                ([.unreachable, .refused], false, .failed(.refused), .failed(.refused)),
                ([.nameNotFound, .unreachable], false, .failed(.nameNotFound), .failed(.nameNotFound)),
                ([.unreachable], true, nil, .failed(.localNetworkDenied)),
            ]
            for (said, isDenied, before, atTheEnd) in waits {
                var opening = TcpOpening.underWay(nil)
                for refusal in said { opening.stopped(refusal, forGood: false) }
                try check(opening.answer(isLate: false, isDeniedLocally: isDenied) == before, "\(said) answered too early.")
                try check(opening.answer(isLate: true, isDeniedLocally: isDenied) == atTheEnd, "\(said) has another answer at its end.")
            }
            var opening = TcpOpening.underWay(.unreachable)
            opening.stopped(nil, forGood: true)
            try check(opening == .failed(.timedOut), "macOS gave up and named no cause.")
            opening = .open
            opening.stopped(.unreachable, forGood: true)
            try check(opening.answer(isLate: true, isDeniedLocally: true) == .open, "An open connection was refused.")
        },
        Case("TcpConnectionModelTests.pieces") {
            var state = TcpState()
            try check(state.write(left: 100_000) == .send(65_536) && state.write(left: 34_464) == .wait, "A second piece was sent before macOS took the first.")
            state.sent()
            try check(state.write(left: 34_464) == .send(34_464), "The rest is not one piece.")
        },
        // The peer answered and reset before the job saw that macOS took its write.
        Case("TcpConnectionModelTests.aResetAfterTheWrite") {
            var state = TcpState()
            try check(state.write(left: 6) == .send(6), "Nothing was sent.")
            state.sent()
            state.fail(.reset)
            try check(state.write(left: 0) == .done, "A write that macOS took failed.")
            try check(state.read(most: 9) == .receive && state.received(4, isLast: false, failure: .reset) && state.read(most: 9) == .take(4), "The answer was lost.")
            try check(state.write(left: 6) == .end(.reset), "A failed connection took a write.")
        },
        Case("TcpConnectionModelTests.aPieceThatIsNotSent") {
            var state = TcpState()
            try check(state.write(left: 6) == .send(6), "Nothing was sent.")
            state.sent(failure: .reset)
            try check(state.write(left: 0) == .end(.reset), "A piece that macOS did not take counted as sent.")
        },
    ]

    private struct Run {
        var state = TcpState(piece: TcpConnectionModelTests.piece, mostLine: TcpConnectionModelTests.line)
        var breaks: Set<Int> = []
        var came = 0, read = 0, gone = 0, left = -1, wants = 0
        var readable = false, writable = false
        var reads = 0, receives = 0, cancels = 0, looked = 0, more = 0
        var readSaid = "", writeSaid = ""

        mutating func startRead(_ most: Int) {
            reads += 1
            look(most)
        }

        mutating func startLine() {
            reads += 1
            lookForLine(goesOn: false)
        }

        mutating func lookToRead() {
            readable = false
            if wants < 0 { lookForLine(goesOn: true) } else { look(wants) }
        }

        private mutating func lookForLine(goesOn: Bool) {
            wants = 0
            var seen = 0
            let step = state.line { [breaks, read] range in
                let next = range.first { breaks.contains(read + $0) }.map { $0 + 1 }
                seen = (next ?? range.upperBound) - range.lowerBound
                return next
            }
            looked += seen
            switch step {
            case .take(let count): (read, readSaid) = (read + count, "line")
            case .last(let count): (read, readSaid) = (read + count, "last")
            case .tooLarge: readSaid = "too large"
            case .end(let end): readSaid = Self.name(end)
            case .wait: (wants, readSaid) = (-1, "waits")
            case .receive:
                receives += 1
                if goesOn { more += 1 }
                (wants, readSaid) = (-1, "receives")
            }
        }

        private mutating func look(_ most: Int) {
            wants = 0
            switch state.read(most: most) {
            case .take(let count), .takeHeld(let count): (read, readSaid) = (read + count, "bytes")
            case .end(let end): readSaid = Self.name(end)
            case .receive:
                receives += 1
                (wants, readSaid) = (most, "receives")
            case .wait: (wants, readSaid) = (most, "waits")
            }
        }

        mutating func readTimesOut() { (wants, readSaid) = (0, "timed out") }

        mutating func startWrite(_ count: Int) { lookAt(count) }

        mutating func lookToWrite() {
            writable = false
            lookAt(left)
        }

        private mutating func lookAt(_ rest: Int) {
            left = -1
            switch state.write(left: rest) {
            case .send(let count): (left, writeSaid) = (rest - count, "sends")
            case .wait: (left, writeSaid) = (rest, "waits")
            case .done: writeSaid = "sent"
            case .end(let end):
                writeSaid = Self.name(end)
                shut()
            }
        }

        mutating func writeTimesOut() {
            (left, writeSaid) = (-1, "timed out")
            shut()
        }

        mutating func received(_ count: Int, ends: Set<Int>, last: Bool, fails: Bool) {
            if state.received(count, isLast: last, failure: fails ? .reset : nil) {
                for end in ends where end < count { breaks.insert(came + end) }
                came += count
            }
            readable = true
        }

        mutating func sent(fails: Bool) {
            if !fails { gone += state.sending }
            state.sent(failure: fails ? .reset : nil)
            writable = true
            if fails { readable = true }
        }

        mutating func fails() {
            state.fail(.reset)
            (readable, writable) = (true, true)
        }

        mutating func shut() {
            guard state.close() else { return }
            cancels += 1
            (readable, writable) = (true, true)
        }

        private static func name(_ end: TcpEnd) -> String {
            switch end {
            case .closed: "closed"
            case .reset, .timedOut, .unavailable: "failed"
            }
        }

        mutating func perform(_ step: ItfTrace.State) throws {
            func int(_ key: String) throws -> Int { try require(step.picks[key]?.int, "Missing \(key) in \(step.action).") }
            func bool(_ key: String) throws -> Bool {
                guard case .bool(let value) = step.picks[key] else { throw ItfProblem("Missing \(key) in \(step.action)") }
                return value
            }
            switch step.action {
            case "init": break
            case "startRead": try startRead(int("count"))
            case "startLine": startLine()
            case "lookToRead": lookToRead()
            case "readTimesOut": readTimesOut()
            case "startWrite": try startWrite(int("amount"))
            case "lookToWrite": lookToWrite()
            case "writeTimesOut": writeTimesOut()
            case "received":
                // Two of the model's choices end a receive, and one of them has no bytes.
                let broken = try bool("broken"), last = try bool("last")
                guard case .record(let values) = step.values, case .record(let after) = values["state"], let total = after["came"]?.int,
                      case .set(let places) = after["breaks"] else {
                    throw ItfProblem("Expected a state")
                }
                let ends = Set(places.compactMap(\.int).map { $0 - came }.filter { $0 >= 0 })
                received(state.isClosed ? 1 : total - came, ends: ends, last: last, fails: broken)
            case "sent": try sent(fails: bool("broken"))
            case "fails": fails()
            case "close": shut()
            default: throw ItfProblem("Unknown action \(step.action)")
            }
        }

        var value: ItfValue {
            .record(["state": .record([
                "n": .record([
                    "kept": .int(state.kept), "held": .int(state.held), "searched": .int(state.searched),
                    "receiving": .bool(state.isReceiving), "sending": .int(state.sending),
                    "drained": .bool(state.isDrained), "failed": .bool(state.failure != nil), "closed": .bool(state.isClosed), "unsent": .bool(state.isUnsent),
                ]),
                "came": .int(came), "read": .int(read), "breaks": .set(Set(breaks.map(ItfValue.int))), "gone": .int(gone), "left": .int(left), "wants": .int(wants),
                "readable": .bool(readable), "writable": .bool(writable),
                "reads": .int(reads), "receives": .int(receives), "cancels": .int(cancels),
                "looked": .int(looked), "more": .int(more),
                "readSaid": .text(readSaid), "writeSaid": .text(writeSaid),
            ])])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Run()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index, problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.value, stopped: true).description))
                try run.perform(step)
                guard run.value == step.values else { throw ItfProblem("State differs after \(step.action) \(step.picks)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.value)
            }
        }
        return trace.states.count - 1
    }
}
