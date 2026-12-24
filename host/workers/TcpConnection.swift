import Dispatch
import HostCore
import HostObserve
import Network
import RocABI
import Synchronization

/// A connection of Network.framework. A job calls it on its own coroutine, and
/// macOS calls back on the connection's queue. No call waits: it uses what is
/// there and says which event to wait for.
final class TcpConnection: ExclusiveResource, @unchecked Sendable {
    /// Only the lock's holder has it, with the data and the memory in it.
    private struct Shared: ~Copyable, @unchecked Sendable {
        var opening = TcpOpening.underWay(nil)
        var state: TcpState
        /// It was open, and macOS found no way to the peer any more.
        var isLost = false
        /// Since the loss: when a receive has brought nothing for long enough, and whether
        /// the host ended the connection then.
        var quietAt: UInt64?, isGivenUp = false
        var steps: TcpSteps
        /// The last receive, and how much of it was read.
        var received: __DispatchData?
        var taken = 0
        /// What came for a line.
        var lines = LineBuffer()

        init(state: TcpState = TcpState()) {
            self.state = state
            steps = TcpSteps(record: Observe.current?.connection(), state: state)
        }

        mutating func note(_ action: String, _ args: @autoclosure () -> [Int]) { steps.note(action, args(), state) }

        /// The last receive has nothing more to read.
        mutating func holdReceived(copied: inout Int) {
            guard state.kept > 0, let data = received else { return }
            let rest = Bytes(data: data, start: taken, count: state.kept)
            rest.copy(to: UnsafeMutableRawBufferPointer(start: lines.grow(by: rest.count, copied: &copied), count: rest.count))
            copied += rest.count
            received = nil
        }
    }

    // The mutex guards all that changes. Any thread may call Network.framework
    // with a connection and set an event.
    private let shared = Mutex(Shared())
    var state: TcpState { shared.withLock { $0.state } }
    private let connection: nw_connection_t
    /// Set when the connection opened or failed, and when bytes came.
    private let readable = ZlEvent()
    /// Set when macOS took a piece.
    private let writable = ZlEvent()
    /// The longest that a read or a write waits, in nanoseconds.
    let patience: UInt64?
    /// Nil for a plain connection.
    private let trust: TcpTrust?

    init(host: String, port: UInt16, patience: UInt64?, trust: TcpTrust? = nil) {
        let parameters = nw_parameters_create()
        nw_parameters_set_prefer_no_proxy(parameters, true)
        let tcp = nw_tcp_create_options()
        // `write` gives whole values, so there is nothing to wait for.
        nw_tcp_options_set_no_delay(tcp, true)
        let stack = nw_parameters_copy_default_protocol_stack(parameters)
        nw_protocol_stack_set_transport_protocol(stack, tcp)
        if let trust { nw_protocol_stack_prepend_application_protocol(stack, trust.options()) }
        connection = nw_connection_create(nw_endpoint_create_host(host, String(Int(port))), parameters)
        self.patience = patience
        self.trust = trust
    }

    /// The handler holds the connection until macOS says that it is over.
    func start() {
        nw_connection_set_queue(connection, DispatchQueue(label: "roc-native-macos.tcp", qos: .userInitiated))
        nw_connection_set_state_changed_handler(connection) { [self] state, error in changed(state, error) }
        nw_connection_start(connection)
    }

    func changed(_ state: nw_connection_state_t, _ error: nw_error_t?) {
        switch state {
        case nw_connection_state_ready:
            shared.withLock { $0.opening = .open }
        case nw_connection_state_waiting, nw_connection_state_failed:
            let isOver = state == nw_connection_state_failed, cause = error.map(Self.cause)
            shared.withLock { shared in
                guard shared.opening == .open else {
                    let distrust = trust?.distrust.map(TcpRefusal.untrusted)
                    // A reset during a handshake doesn't change by waiting either.
                    let isCut = trust != nil && cause == .posix(ECONNRESET)
                    return shared.opening.stopped(distrust ?? cause.map(TcpRefusal.init), forGood: isOver || isCut)
                }
                shared.isLost = shared.isLost || !isOver
                shared.state.fail(cause.map(TcpEnd.init) ?? .reset)
                shared.note(isOver ? "fails" : "stalls", [])
            }
        case nw_connection_state_cancelled:
            nw_connection_set_state_changed_handler(connection, nil)
            return
        default: return
        }
        readable.set()
        writable.set()
    }

    enum Opened {
        case open
        case failed(TcpRefusal)
        case wait(OpaquePointer)
    }

    /// `isLate` says that the time to connect is over.
    func opened(isLate: Bool) -> Opened {
        switch shared.withLock({ $0.opening }).answer(isLate: isLate, isDeniedLocally: isDeniedLocally) {
        case nil, .underWay: return .wait(readable.raw)
        case .open: return .open
        case .failed(let refusal): return .failed(refusal)
        }
    }

    /// macOS holds the connection back while it asks the person, and after they refused.
    private var isDeniedLocally: Bool {
        guard let path = nw_connection_copy_current_path(connection) else { return false }
        return nw_path_get_unsatisfied_reason(path) == nw_path_unsatisfied_reason_local_network_denied
    }

    /// After a loss a receive brings what came before, and then waits for a way back. macOS
    /// doesn't say when it has nothing more. It gives what it has at once, so this is long
    /// for that, also on a busy Mac, and short for a person. It only delays the failure:
    /// what macOS gave before is never dropped.
    private static let grace: UInt64 = 500_000_000

    enum Loss {
        case none
        /// The receive that is out can bring something until then.
        case quiet(until: UInt64)
        /// macOS did not end the receive of a connection that the host gave up.
        case over(TcpEnd)
    }

    /// For a read that found nothing. The time is the connection's, so that a job with a
    /// short limit reads all that came and still hears of the failure.
    func loss(at now: UInt64) -> Loss {
        let (loss, givesUp) = shared.withLock { shared -> (Loss, Bool) in
            guard shared.isLost else { return (.none, false) }
            if let until = shared.quietAt {
                if now < until { return (.quiet(until: until), false) }
                if shared.isGivenUp { return (.over(shared.state.failure ?? .reset), false) }
                shared.isGivenUp = true
            }
            shared.quietAt = now + Self.grace
            return (.quiet(until: now + Self.grace), shared.isGivenUp)
        }
        // This ends the receive, and the read then says why the connection failed.
        if givesUp { nw_connection_cancel(connection) }
        return loss
    }

    // MARK: Reading

    /// Bytes for one read, which nobody has copied yet.
    struct Bytes {
        fileprivate let data: __DispatchData
        fileprivate let start: Int
        let count: Int

        /// The data can be in several parts.
        func copy(to target: UnsafeMutableRawBufferPointer) {
            __dispatch_data_apply(data) { [start, count] _, offset, part, size in
                let from = max(start, offset), to = min(start + count, offset + size)
                if from < to { (target.baseAddress! + (from - start)).copyMemory(from: part + (from - offset), byteCount: to - from) }
                return offset + size < start + count
            }
        }
    }

    enum Read {
        case bytes(Bytes)
        /// So many of what the line reads hold. `copyHeld` takes them.
        case held(Int)
        case end(TcpEnd)
        case wait(OpaquePointer)
    }

    func read(most: Int, counting work: RequestWork?) -> Read {
        let (step, bytes) = shared.withLock { shared -> (TcpState.Read, Bytes?) in
            let step = shared.state.read(most: most)
            shared.note("read", [most] + step.numbers)
            guard case .take(let count) = step, let data = shared.received else { return (step, nil) }
            defer {
                shared.taken += count
                if shared.state.kept == 0 { shared.received = nil }
            }
            return (step, Bytes(data: data, start: shared.taken, count: count))
        }
        switch step {
        case .take: return .bytes(bytes!)
        case .takeHeld(let count): return .held(count)
        case .end(let end): return .end(end)
        case .receive:
            work?.count(.tcpReceive)
            receive()
            return .wait(readable.raw)
        case .wait: return .wait(readable.raw)
        }
    }

    enum Line {
        /// A line of so many bytes and what ends it. `copyHeld` takes them.
        case line(Int, ending: Int)
        /// So many bytes without the end of a line, and the peer sends no more.
        case unended(Int)
        case tooLarge
        case end(TcpEnd)
        /// `isLonger`: more of the line came.
        case wait(OpaquePointer, isLonger: Bool)
    }

    func line(counting work: RequestWork?) -> Line {
        var copied = 0, looked = 0
        let (step, ending) = shared.withLock { shared -> (TcpState.Line, Int) in
            shared.holdReceived(copied: &copied)
            // The state asks while it changes, so the two are apart.
            var state = shared.state
            let step = state.line { range in
                let next = shared.lines.ending(range)
                looked = (next ?? range.upperBound) - range.lowerBound
                return next
            }
            shared.state = state
            guard case .take(let count) = step else {
                shared.note("line", [step.number])
                return (step, 0)
            }
            shared.steps.gave(line: count)
            let line = shared.lines.bytes(count)
            return (step, count > 1 && line[count - 2] == UInt8(ascii: "\r") ? 2 : 1)
        }
        work?.count(.lineCopyBytes, by: copied)
        work?.count(.lineSearchBytes, by: looked)
        switch step {
        case .take(let count): return .line(count - ending, ending: ending)
        case .last(let count): return .unended(count)
        case .tooLarge: return .tooLarge
        case .end(let end): return .end(end)
        case .receive:
            work?.count(.tcpReceive)
            receive()
            return .wait(readable.raw, isLonger: copied > 0)
        case .wait: return .wait(readable.raw, isLonger: copied > 0)
        }
    }

    /// Copy the first bytes held, and drop them with the `ending` behind them. The
    /// state gave them to this job, so nothing changes them before.
    func copyHeld(_ count: Int, ending: Int, to target: UnsafeMutableRawPointer?) {
        shared.withLock { shared in
            if count > 0 { target!.copyMemory(from: shared.lines.bytes(count).baseAddress!, byteCount: count) }
            shared.lines.drop(count + ending)
        }
    }

    private func receive() {
        nw_connection_receive(connection, 1, UInt32(TcpState.piece)) { [self] data, _, isLast, error in
            shared.withLock { shared in
                let count = data.map { __dispatch_data_get_size($0) } ?? 0
                let isWanted = shared.state.received(count, isLast: isLast, failure: error.map { TcpEnd(Self.cause($0)) })
                shared.note("received", [count, isLast ? 1 : 0, error == nil ? 0 : 1])
                guard isWanted, count > 0 else { return }
                shared.received = data
                shared.taken = 0
                shared.quietAt = nil
            }
            readable.set()
        }
    }

    // MARK: Writing

    enum Written {
        /// macOS took all of it.
        case all
        case end(TcpEnd)
        case wait(OpaquePointer)
    }

    /// `sent` counts what macOS was given, across the calls of one write.
    func write(_ bytes: UnsafeRawBufferPointer, sent: inout Int, counting work: RequestWork?) -> Written {
        let left = bytes.count - sent
        let step = shared.withLock { shared in
            let step = shared.state.write(left: left)
            shared.note("write", [left] + step.numbers)
            return step
        }
        switch step {
        case .done: return .all
        case .end(let end): return .end(end)
        case .send(let count):
            work?.count(.tcpSend)
            work?.count(.tcpSendBytes, by: count)
            // A copy, which macOS keeps until it has sent the piece.
            send(DispatchData(bytes: UnsafeRawBufferPointer(rebasing: bytes[sent..<(sent + count)])) as __DispatchData)
            sent += count
            return .wait(writable.raw)
        case .wait: return .wait(writable.raw)
        }
    }

    private func send(_ piece: __DispatchData) {
        nw_connection_send(connection, piece, nw_content_context_create("write"), true) { [self] error in
            shared.withLock { shared in
                shared.state.sent(failure: error.map { TcpEnd(Self.cause($0)) })
                shared.note("sent", [error == nil ? 0 : 1])
            }
            writable.set()
            // A failure is for a read too.
            if error != nil { readable.set() }
        }
    }

    // MARK: The end

    /// macOS still delivers what `write` gave it, unless the job was stopped.
    func close() {
        let isStopped = WorkerContext.current.map { $0.pointee.stop.pointee.load(ordering: .relaxed) != 0 } ?? false
        end(orderly: !isStopped)
    }

    /// End with a reset, because the peer can't tell how much of a write is missing.
    func cut() { end(orderly: false) }

    private func end(orderly: Bool) {
        let isFirst = shared.withLock { shared in
            guard shared.state.close() else { return false }
            shared.received = nil
            shared.lines.clear()
            shared.note("close", [])
            return true
        }
        guard isFirst else { return }
        if orderly { nw_connection_cancel(connection) } else { nw_connection_force_cancel(connection) }
        readable.set()
        writable.set()
    }

    // MARK: Errors

    private static func cause(_ error: nw_error_t) -> TcpCause {
        let code = nw_error_get_error_code(error)
        return switch nw_error_get_error_domain(error) {
        case nw_error_domain_dns: .dns(code)
        case nw_error_domain_tls: .tls(code)
        default: .posix(code)
        }
    }
}

/// How a recorded step names what the state said.
private extension TcpState.Read {
    var numbers: [Int] {
        switch self {
        case .take(let count), .takeHeld(let count): [0, count]
        case .receive: [1, 0]
        case .wait: [2, 0]
        case .end(.closed): [3, 0]
        case .end: [4, 0]
        }
    }
}

private extension TcpState.Line {
    var number: Int {
        switch self {
        case .take, .last: 0
        case .receive: 1
        case .wait: 2
        case .end(.closed): 3
        case .end: 4
        case .tooLarge: 5
        }
    }
}

private extension TcpState.Write {
    var numbers: [Int] {
        switch self {
        case .done: [0, 0]
        case .send(let count): [1, count]
        case .wait: [2, 0]
        case .end(.closed): [3, 0]
        case .end: [4, 0]
        }
    }
}
