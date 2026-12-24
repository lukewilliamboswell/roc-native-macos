import EngineStub
import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import HostWorkers
import Network
import RocABI
@testable import RocHost
import Synchronization

/// Jobs that talk to a listener in this process, through the hosted functions
/// that `Tcp` calls, on the real worker runtime and Network.framework.
@MainActor
enum TcpConnectionTests {
    static let cases: [Case] = [
        Case("TcpConnectionTests.echoAndThePeersEnd") {
            try run(peer: { peer in
                peer.write(peer.read(5))
                peer.close()
            }) { port in
                let connection = try JobTcp(port)
                try answers(connection.write(Array("hello".utf8)), [0], "The write failed.")
                try check(connection.read(2) == [0] + Array("he".utf8), "A short read took something else.")
                try check(connection.readAll() == Array("llo".utf8), "The rest was lost.")
                try check(connection.read(9) == [72] && connection.read(0) == [0], "The peer's end is Closed.")
                try check(connection.read(UInt64(TcpState.mostRead) + 1).first == 76, "A read of more than 1 MiB is refused.")
                try check(connection.close() == 0 && connection.close() == 48 && connection.read(1) == [48] && connection.write([1]) == [48],
                          "A closed connection stays closed.")
            }
        },
        Case("TcpConnectionTests.refusals") {
            let free = Listener()
            let closed = free.port
            free.close()
            try run(peer: { _ in }, connections: 0) { port in
                // The time to connect is long, so an answer at its end would fail the case.
                try answers(JobTcp.connect(closed, patience: 60_000), [65], "A closed port is Refused.")
                try check(JobTcp.connect(0) == [70] && JobTcp.connect(port, host: "") == [70], "No port and no host are InvalidEndpoint.")
                TcpService.grants.withLock { $0 = TcpConnectionTests.table([(0, "localhost", port)]) }
                try answers(JobTcp.connect(port), [253], "An endpoint outside the list is NotGranted.")
                JobNetwork.isAbsent.store(true, ordering: .relaxed)
                defer { JobNetwork.isAbsent.store(false, ordering: .relaxed) }
                try answers(JobTcp.connect(port, host: "localhost"), [69, 0, 0, 0, 0, 0], "A spec without live effects has no network.")
                try answers(JobTcp.connect(port), [253], "The grant comes before the spec's answer.")
            }
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            try check(rocWait(roc_wait_tcp_connect(.ownedBytes([]))) == [254] && rocWait(roc_wait_tcp_read(1, 1)) == [254] && rocWait(roc_wait_tcp_line(1)) == [254], "The page is no job.")
            try check(rocWait(roc_wait_tcp_write(1, .ownedBytes([1]))) == [254] && roc_tcp_close(1) == 254, "The page is no job.")
        },
        // macOS would wait for another try. The time to connect is long, so an answer at its end would fail the case.
        Case("TcpConnectionTests.aServerWithoutTls") {
            try run(peer: { peer in
                peer.write(Array("hello\n".utf8))
                _ = peer.readAll()
            }) { port in
                let answer = JobTcp.connect(port, patience: 60_000, isTls: true)
                try check(answer.starts(with: [79, 5]), "A server that speaks no TLS is HandshakeFailed, and not \(named(answer)).")
            }
        },
        Case("TcpConnectionTests.aResetInTheHandshake") {
            try run(peer: { peer in
                _ = peer.read(1)
                peer.reset()
            }) { port in
                try answers(JobTcp.connect(port, patience: 60_000, isTls: true), [69, 1, UInt8(ECONNRESET), 0, 0, 0], "A handshake that is reset waited.")
            }
        },
        // Network.framework tries each address of a name before it says that all refused.
        Case("TcpConnectionTests.localhostWithOneAddress") {
            try run(peer: { $0.write([7]) }) { port in
                try check(JobTcp(port, host: "localhost").read(1) == [0, 7], "localhost did not reach 127.0.0.1.")
            }
        },
        Case("TcpConnectionTests.aPeerThatResets") {
            try run(peer: { peer in
                _ = peer.read(1)
                peer.reset()
            }) { port in
                let connection = try JobTcp(port)
                _ = connection.write([1])
                try answers(connection.read(1), [74], "A reset is Reset.")
            }
        },
        // macOS says that the connection failed while the bytes from before wait there.
        Case("TcpConnectionTests.bytesFromBeforeAReset") {
            try run(peer: { peer in
                peer.write([UInt8](repeating: 1, count: 100_000))
                usleep(50_000)
                peer.reset()
            }) { port in
                let connection = try JobTcp(port)
                usleep(150_000)
                var bytes = 0
                while case let answer = connection.read(65_536) {
                    guard answer[0] == 0 else {
                        try answers(answer, [74], "After the bytes comes the reset.")
                        break
                    }
                    bytes += answer.count - 1
                }
                try check(bytes == 100_000, "\(bytes) of 100000 bytes came before the reset.")
            }
        },
        // The job sees only after the reset that macOS took its write, as on a busy Mac.
        Case("TcpConnectionTests.aResetBeforeTheWriteIsSeen") {
            try run(peer: { peer in
                _ = peer.read(1)
                peer.write([UInt8](repeating: 1, count: 1000))
                peer.reset()
            }) { port in
                let connection = try JobTcp(port), native = try connection.native
                var sent = 0
                func write() -> TcpConnection.Written { [UInt8(1)].withUnsafeBytes { native.write($0, sent: &sent, counting: nil) } }
                guard case .wait = write() else { throw ItfProblem("The write did not wait for macOS.") }
                let latest = HostClock.now() + 4_000_000_000
                while native.state.sending > 0 || native.state.failure == nil {
                    try check(HostClock.now() < latest, "macOS did not take the write and report the reset.")
                    usleep(1_000)
                }
                guard case .all = write() else { throw ItfProblem("A write that macOS took failed.") }
                let bytes = connection.readAll().count
                try check(bytes == 1000, "\(bytes) of 1000 bytes came before the reset.")
            }
        },
        // What came before the loss comes first. Then macOS waits, and the host has to end that.
        Case("TcpConnectionTests.aReadAfterTheWayIsLost") {
            for (wait, isLine, isAsked) in [(nil, false, false), (nil, true, true), (1, true, false)] as [(UInt32?, Bool, Bool)] {
                try run(peer: { peer in
                    if !isAsked { peer.write([UInt8](repeating: 1, count: 100_000)) }
                    _ = peer.readAll()
                }) { port in
                    let connection = try JobTcp(port, wait: wait), native = try connection.native
                    if isAsked {
                        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { native.changed(nw_connection_state_waiting, nil) }
                    } else {
                        usleep(50_000)
                        native.changed(nw_connection_state_waiting, nil)
                    }
                    let name = "\(isLine ? "line" : "read") \(isAsked ? "before" : "after") the loss, \(wait == nil ? "without" : "with") a limit"
                    var bytes = 0
                    if isLine {
                        var answer = connection.line()
                        while answer == [75], wait != nil { answer = connection.line() }
                        try answers(answer, [74], "A \(name) did not end.")
                    }
                    while case let answer = connection.read(65_536) {
                        if answer == [75], wait != nil { continue }
                        guard answer[0] == 0 else {
                            try answers(answer, [74], "A \(name) did not end.")
                            break
                        }
                        bytes += answer.count - 1
                    }
                    try check(bytes == (isAsked ? 0 : 100_000), "\(bytes) bytes came for a \(name).")
                }
            }
        },
        Case("TcpConnectionTests.aReadPastItsTimeLosesNothing") {
            try run(peer: { peer in
                _ = peer.read(1)
                peer.write([1, 2, 3])
            }) { port in
                let connection = try JobTcp(port, wait: 50)
                try answers(connection.read(3), [75], "The read did not end at its time.")
                _ = connection.write([1])
                try check(connection.readAll() == [1, 2, 3], "A byte that came for the read before was lost.")
            }
        },
        Case("TcpConnectionTests.aWritePastItsTimeCloses") {
            try run(peer: { $0.waitForReset() }) { port in
                let connection = try JobTcp(port, wait: 200)
                try answers(connection.write([UInt8](repeating: 1, count: 32 << 20)), [75], "The write did not end at its time.")
                try answers(connection.read(1), [48], "The connection stayed open after half a write.")
            }
        },
        Case("TcpConnectionTests.aWriteThatMovesOnIsNotLate") {
            let bytes = 16 << 20
            try run(peer: { peer in
                for _ in 0..<16 {
                    usleep(40_000)
                    _ = peer.read(bytes / 16)
                }
            }) { port in
                let connection = try JobTcp(port, wait: 400)
                try answers(connection.write([UInt8](repeating: 1, count: bytes)), [0], "The write ended while the peer still read.")
            }
        },
        // Two small writes and a wait for the answer. With a delay of 40 ms or more in
        // each round, as without no-delay, this takes four seconds.
        Case("TcpConnectionTests.smallWritesDoNotWait") {
            try run(peer: { peer in
                while !peer.read(2).isEmpty { peer.write([1]) }
            }) { port in
                let connection = try JobTcp(port)
                let began = HostClock.now()
                for _ in 0..<100 {
                    _ = connection.write([1])
                    _ = connection.write([2])
                    try answers(connection.read(1), [0, 1], "The answer was lost.")
                }
                let took = (HostClock.now() - began) / 1_000_000
                try check(took < 2_000, "100 answers took \(took) ms.")
            }
        },
        Case("TcpConnectionTests.whatWasWrittenArrives") {
            // A length of 251 shows a piece that is lost or moved.
            let bytes = [UInt8](Array(repeating: Array(0..<251), count: 4_178).joined())
            for end in Ending.allCases {
                let got = Mutex<[UInt8]>([])
                try run(peer: { peer in
                    usleep(100_000)
                    let all = peer.readAll()
                    got.withLock { $0 = all }
                }) { port in
                    let connection = try JobTcp(port)
                    try answers(connection.write(bytes), [0], "The write failed.")
                    switch end {
                    case .close: try check(connection.close() == 0, "The close failed.")
                    case .drop:
                        connection.drop()
                        // The next hosted call closes it.
                        try answers(JobTcp.connect(0), [70], "Expected a refusal.")
                    case .job: break
                    }
                }
                try check(got.withLock { $0 } == bytes, "The peer did not get every byte after \(end).")
            }
        },
        Case("TcpConnectionTests.theLimitOfAJob") {
            // Many connections to one port are slow to open.
            let listeners = (0..<16).map { _ in Listener() }
            defer { listeners.forEach { $0.close() } }
            try run(peer: { _ in }, connections: 0) { port in
                let open = try (0..<256).map { try JobTcp(listeners[$0 % 16].port) }
                try answers(JobTcp.connect(port), [68, 0, 1, 0, 0, 0, 0, 0, 0], "The 257th is TooManyConnections.")
                try check(open[0].close() == 0, "The close failed.")
                // Its place is free once Roc lets go of it too.
                open[0].drop()
                _ = try JobTcp(port)
            }
        },
        // The peer splits its lines anywhere, and the job reads some bytes without lines.
        Case("TcpConnectionTests.lines") {
            let long = [UInt8](repeating: 97, count: TcpState.mostRead)
            try run(peer: { peer in
                peer.write(Array("one\r\n\n\r\ntw".utf8))
                _ = peer.read(1)
                peer.write(Array("o\nbytes and a line\n".utf8))
                for start in stride(from: 0, to: long.count, by: 1_000) { peer.write(Array(long[start..<min(start + 1_000, long.count)])) }
                peer.write([10])
                peer.write(long + [97, 10])
                _ = peer.read(1)
                peer.write(Array("last\r".utf8))
            }) { port in
                let connection = try JobTcp(port, wait: 200)
                try check(connection.line() == [0] + Array("one".utf8) && connection.line() == [0] && connection.line() == [0], "The first lines differ.")
                try check(connection.line() == [75], "Half a line was given.")
                _ = connection.write([1])
                try check(connection.line() == [0] + Array("two".utf8), "The time that ran out cost a part of the line.")
                try check(connection.read(6) == [0] + Array("bytes ".utf8) && connection.line() == [0] + Array("and a line".utf8),
                          "A read between two lines took something else.")
                try check(connection.line() == [0] + long, "A line of 1 MiB in small parts differs.")
                try check(connection.line() == [76, 0, 0, 16, 0, 0, 0, 0, 0] && connection.line().first == 76, "A longer line is TooLarge.")
                var left = long.count + 2
                while left > 0 { left -= connection.read(UInt64(min(left, long.count))).count - 1 }
                _ = connection.write([1])
                try check(connection.line() == [78] + Array("last\r".utf8) && connection.line() == [72], "A line without its end is Unended.")
                try check(connection.close() == 0 && [[48], [72]].contains(connection.line()), "A closed connection has no lines.")
            }
        },
        // Each part is late for the line's end and in time for the part before.
        Case("TcpConnectionTests.aLineThatKeepsComingIsNotLate") {
            try run(peer: { peer in
                for byte in Array("slow\n".utf8) {
                    usleep(150_000)
                    peer.write([byte])
                }
            }) { port in
                try check(JobTcp(port, wait: 400).line() == [0] + Array("slow".utf8), "The line ended while it still came.")
            }
        },
        Case("TcpConnectionTests.aBoxDroppedForTheLine") {
            try run(peer: { peer in
                peer.write(Array("a\n".utf8))
                usleep(50_000)
                peer.write(Array("b\n".utf8))
            }) { port in
                let connection = try JobTcp(port)
                _ = connection.line()
                connection.drop()
                try check(connection.line() == [0, 98], "The line read lost its connection.")
            }
        },
        Case("TcpConnectionTests.linesHoweverTheyAreSplit") {
            var seed: UInt64 = 0x11e5
            func draw(_ bound: Int) -> Int {
                seed = seed &* 6364136223846793005 &+ 1
                return Int(seed >> 32) % bound
            }
            for round in 0..<300 {
                let most = [2, 8, 300][round % 3]
                let bytes = (0..<4_000).map { _ in draw(most) == 0 ? UInt8(ascii: "\n") : UInt8(97 + draw(26)) }
                var buffer = LineBuffer(), state = TcpState(piece: 700, mostLine: 4_000)
                var came = 0, given: [UInt8] = [], copied = 0, looked = 0
                while given.count < bytes.count, came < bytes.count || state.kept + state.held > 0 {
                    if state.kept > 0 {
                        let part = bytes[(came - state.kept)..<came]
                        let target = buffer.grow(by: part.count, copied: &copied)
                        part.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                        copied += part.count
                    }
                    let step = state.line { range in
                        let next = buffer.ending(range)
                        looked += (next ?? range.upperBound) - range.lowerBound
                        return next
                    }
                    switch step {
                    case .take(let count), .last(let count):
                        let line = Array(buffer.bytes(count))
                        given += line
                        try check(line.firstIndex(of: UInt8(ascii: "\n")) == count - 1 || given.count == bytes.count, "A line holds the end of another.")
                        buffer.drop(count)
                    case .receive:
                        let count = min(1 + draw(round % 2 == 0 ? 3 : 700), bytes.count - came)
                        came += count
                        _ = state.received(count, isLast: came == bytes.count)
                    default: throw ItfProblem("The line read said \(step).")
                    }
                    try check(buffer.count == state.held, "The buffer and the state count differently.")
                }
                try check(given == bytes, "Lines were lost, repeated or moved.")
                try check(looked == bytes.count && copied <= 4 * bytes.count, "\(looked) bytes searched and \(copied) copied for \(bytes.count).")
            }
        },
        Case("TcpConnectionTests.aBoxDroppedForTheRead") {
            try run(peer: { peer in
                usleep(50_000)
                peer.write([4])
            }) { port in
                let connection = try JobTcp(port)
                connection.drop()
                try answers(connection.read(1), [0, 4], "The read lost its connection.")
            }
        },
        Case("TcpConnectionTests.stopEndsEachWait") {
            // A stop unwinds the job, so its body keeps nothing.
            for wait in 0..<4 {
                let ended = Atomic(false)
                let full = wait == 0 ? Listener(full: true) : nil
                defer { full?.close() }
                try run(peer: { peer in
                    if wait > 0 { ended.store(peer.waitForReset(), ordering: .relaxed) }
                }, connections: wait == 0 ? 0 : 1, stops: true) { port in
                    let port = full?.port ?? port
                    if wait == 0 { _ = JobTcp.connect(port, patience: 60_000) }
                    let connection = try JobTcp(port, wait: nil)
                    if wait == 1 { _ = connection.read(1) }
                    if wait == 3 { _ = connection.line() }
                    _ = connection.write([UInt8](repeating: 1, count: 32 << 20))
                }
                try check(wait == 0 || ended.load(ordering: .relaxed), "The peer of a stopped job saw no reset.")
            }
        },
        Case("TcpConnectionTests.closesRaceWhatComes") {
            try run(peer: { peer in
                while peer.write([UInt8](repeating: 1, count: 4096)) {}
            }, connections: 100) { port in
                for index in 0..<100 {
                    let connection = try JobTcp(port)
                    if index % 3 > 0 { _ = connection.read(100) }
                    if index % 2 == 0 { _ = connection.close() } else { connection.drop() }
                }
            }
        },
    ]

    private enum Ending: CaseIterable { case close, drop, job }

    nonisolated fileprivate static func table(_ endpoints: [(UInt8, String, UInt16)]) -> GrantTable {
        try! GrantTable.decode(HttpOriginTests.response([.tcp], endpoints: endpoints))
    }

    /// Run `job` as a job beside a listener that gives each connection to `peer` on
    /// a thread of its own. `stops`: cancel the job once it waits with its connections open.
    private static func run(peer: @escaping @Sendable (Peer) -> Void, connections: Int = 1, stops: Bool = false,
                            job: @escaping @Sendable (UInt16) throws -> Void) throws {
        let listener = Listener()
        TcpService.grants.withLock { $0 = table([(2, "", 0)]) }
        defer { TcpService.grants.withLock { $0 = .empty } }
        let peers = DispatchGroup()
        for _ in 0..<connections { peers.enter() }
        let accepted = Atomic(0)
        jobOpened.store(0, ordering: .relaxed)
        Thread.detachNewThread {
            for _ in 0..<connections {
                guard let one = listener.accept() else { return }
                accepted.add(1, ordering: .releasing)
                Thread.detachNewThread {
                    peer(one)
                    one.close()
                    peers.leave()
                }
            }
        }
        defer { listener.close() }
        let result = Mutex<String?>(nil)
        let port = listener.port
        tcpJob.withLock {
            $0 = {
                do {
                    try job(port)
                    result.withLock { $0 = "" }
                } catch { result.withLock { $0 = String(describing: error) } }
            }
        }
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try ServiceTableTests.recording(configure: { $0.workCall = runsTcpJob }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            var body: [UInt8] = []
            Wire.putStr(&body, "tcp")
            for _ in 0..<4 { Wire.putU32(&body, 0) }  // input, files, timeout, memory limit
            body += [1, 1, 0]  // quit, cancel, no preparation
            host.apply([0] + ServiceTableTests.effect(1, kind: 8, body: body), layout: false)
            if stops {
                try MainLoop.wait {
                    // A connect waits too, and a stop there can leave the listener without a
                    // peer. Ask this first: the wait that is seen then is the one after it.
                    let isOpen = jobOpened.load(ordering: .acquiring) == connections && accepted.load(ordering: .acquiring) == connections
                    service.heedWaits()
                    return isOpen && service.work.schedule.asleep == 1 || result.withLock { $0 } != nil
                }
                try check(result.withLock { $0 } == nil, "The job ended before its stop: \(result.withLock { $0 } ?? "")")
                // Let the peer's buffers fill.
                usleep(50_000)
                host.apply([0] + ServiceTableTests.cancel(1), layout: false)
                try MainLoop.wait { HandleKind.connection.open == 0 }
                try check(result.withLock { $0 } == nil, "The job went on after its stop.")
            } else {
                try MainLoop.wait { result.withLock { $0 } != nil && HandleKind.connection.open == 0 }
                let problem = result.withLock { $0 } ?? ""
                try check(problem.isEmpty, problem)
            }
            try MainLoop.wait { peers.wait(timeout: .now()) == .success }
        }
    }
}

private let tcpJob = Mutex<(@Sendable () -> Void)?>(nil)
/// How many connections the job of now has opened.
private let jobOpened = Atomic(0)

private func runsTcpJob(_ bytes: RocList, _ handles: RocList) -> RocList {
    bytes.releaseBytes()
    tcpJob.withLock { $0 }?()
    return .ownedBytes([0, 0, 0, 0])
}

/// A hosted function's answer, taken from Roc's heap.
private func rocWait(_ list: RocList) -> [UInt8] {
    defer { list.releaseBytes() }
    return list.bytes
}

/// What a hosted function's answer says, with its bytes.
private func named(_ answer: [UInt8]) -> String {
    let name = switch answer.first {
    case 0: "Ok"
    case 48, 72: "Closed"
    case 64: "NameNotFound"
    case 65: "Refused"
    case 66: "Unreachable"
    case 67, 75: "TimedOut"
    case 68: "TooManyConnections"
    case 69 where answer.dropFirst().first == 0: "Unavailable(NoFixture), as in a spec without live connections"
    case 69, 77: "Unavailable"
    case 70: "InvalidEndpoint"
    case 71: "LocalNetworkDenied"
    case 74: "Reset"
    case 76: "TooLarge"
    case 253: "NotGranted"
    case 254: "WrongContext"
    default: "an unknown status"
    }
    return "\(name) \(answer.prefix(9))"
}

private func answers(_ answer: [UInt8], _ wanted: [UInt8], _ problem: String, file: StaticString = #filePath, line: UInt = #line) throws {
    try check(answer == wanted, "\(problem) Expected \(named(wanted)), and it was \(named(answer)).", file: file, line: line)
}

/// What the platform's `Tcp.Connection` does, on the job's coroutine. The box goes
/// with the last reference, as Roc's does.
private final class JobTcp {
    let token: UInt64
    private var box: UnsafeMutableRawPointer?

    init(_ port: UInt16, host: String = "127.0.0.1", wait: UInt32? = 10_000) throws {
        let answer = Self.connect(port, host: host, wait: wait)
        guard answer.count == 9, answer[0] == 0 else { throw ItfProblem("The connect to port \(port) answered \(named(answer)).") }
        token = answer.dropFirst().reversed().reduce(0) { $0 << 8 | UInt64($1) }
        box = roc_tcp_boxed(token)
        jobOpened.add(1, ordering: .releasing)
    }

    static func connect(_ port: UInt16, host: String = "127.0.0.1", patience: UInt32 = 5_000, wait: UInt32? = 10_000, isTls: Bool = false) -> [UInt8] {
        var request: [UInt8] = []
        Wire.putU16(&request, port)
        Wire.putU32(&request, patience)
        request.append(wait == nil ? 0 : 1)
        Wire.putU32(&request, wait ?? 0)
        Wire.putStr(&request, host)
        request.append(isTls ? 1 : 0)
        return rocWait(roc_wait_tcp_connect(.ownedBytes(request)))
    }

    var native: TcpConnection {
        get throws { try require(WorkerContext.task()?.pointee.thread.table.batchResource(token) as? TcpConnection, "The job has no such connection.") }
    }

    func read(_ most: UInt64) -> [UInt8] { rocWait(roc_wait_tcp_read(token, most)) }
    func write(_ bytes: [UInt8]) -> [UInt8] { rocWait(roc_wait_tcp_write(token, .ownedBytes(bytes))) }
    func line() -> [UInt8] { rocWait(roc_wait_tcp_line(token)) }
    func close() -> UInt8 { roc_tcp_close(token) }
    func drop() {
        guard let box else { return }
        self.box = nil
        rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
    }

    deinit { drop() }

    func readAll() -> [UInt8] {
        var all: [UInt8] = []
        while case let answer = read(65_536), answer[0] == 0 { all += answer.dropFirst() }
        return all
    }
}

/// One side of a connection, with the system's own calls.
private final class Peer: Sendable {
    private let fd: Mutex<Int32>

    init(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        self.fd = Mutex(fd)
    }

    private var socket: Int32 { fd.withLock { $0 } }

    /// `count` bytes, or fewer at the end.
    func read(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count), have = 0
        while have < count {
            let got = bytes.withUnsafeMutableBytes { Darwin.read(socket, $0.baseAddress! + have, count - have) }
            guard got > 0 else { break }
            have += got
        }
        return Array(bytes.prefix(have))
    }

    func readAll() -> [UInt8] {
        var all: [UInt8] = []
        while case let some = read(65_536), !some.isEmpty { all += some }
        return all
    }

    @discardableResult
    func write(_ bytes: [UInt8]) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let count = bytes.withUnsafeBytes { Darwin.write(socket, $0.baseAddress! + sent, bytes.count - sent) }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }

    /// Read nothing until the other side is gone. True for a reset.
    @discardableResult
    func waitForReset() -> Bool {
        while true {
            var event = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
            poll(&event, 1, 10)
            if event.revents & Int16(POLLHUP | POLLERR) != 0 { break }
            usleep(1_000)
        }
        var error: Int32 = 0, size = socklen_t(4)
        getsockopt(socket, SOL_SOCKET, SO_ERROR, &error, &size)
        return error == ECONNRESET
    }

    func reset() {
        var linger = linger(l_onoff: 1, l_linger: 0)
        setsockopt(socket, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<Darwin.linger>.size))
        close()
    }

    func close() {
        fd.withLock {
            if $0 >= 0 { Darwin.close($0) }
            $0 = -1
        }
    }
}

/// Listens on 127.0.0.1 alone, at a port that macOS chose.
private final class Listener: Sendable {
    private let fd: Int32
    private let crowd: [Int32]
    let port: UInt16

    /// `full`: nobody accepts, and the queue takes no more, so a connect waits.
    init(full: Bool = false) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var small: Int32 = 32_768
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &small, 4)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = in_addr_t(INADDR_LOOPBACK).bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { name in
                guard bind(fd, name, size) == 0, listen(fd, full ? 1 : 256) == 0, getsockname(fd, name, &size) == 0 else {
                    fatal("the test's listener did not start (errno \(errno))")
                }
            }
        }
        var crowd: [Int32] = []
        while full, crowd.count < 32 {
            let one = socket(AF_INET, SOCK_STREAM, 0)
            _ = fcntl(one, F_SETFL, O_NONBLOCK)
            crowd.append(one)
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = connect(one, $0, size) }
            }
            var event = pollfd(fd: one, events: Int16(POLLOUT), revents: 0)
            if poll(&event, 1, 100) == 0 { break }
        }
        self.crowd = crowd
        self.fd = fd
        port = UInt16(bigEndian: address.sin_port)
    }

    func accept() -> Peer? {
        let accepted = Darwin.accept(fd, nil, nil)
        return accepted < 0 ? nil : Peer(accepted)
    }

    func close() { for one in crowd + [fd] { Darwin.close(one) } }
}
