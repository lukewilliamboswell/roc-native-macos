import Dispatch
import HostCore
import Network
import RocABI
import Synchronization

/// A connection of Network.framework. A job calls it on its own coroutine, and
/// macOS calls back on the connection's queue. No call waits: it uses what is
/// there and says which event to wait for.
final class TcpConnection: ExclusiveResource, @unchecked Sendable {
    private struct Shared {
        var opening = TcpOpening.underWay(nil)
        var state = TcpState()
        /// The last receive, and how much of it was read.
        var received: __DispatchData?
        var taken = 0
    }

    // The mutex guards all that changes. Any thread may call Network.framework
    // with a connection and set an event.
    private let shared = Mutex(Shared())
    private let connection: nw_connection_t
    /// Set when the connection opened or failed, and when bytes came.
    private let readable = ZlEvent()
    /// Set when macOS took a piece.
    private let writable = ZlEvent()
    /// The longest that a read or a write waits, in nanoseconds.
    let patience: UInt64?

    init(host: String, port: UInt16, patience: UInt64?) {
        let parameters = nw_parameters_create()
        nw_parameters_set_prefer_no_proxy(parameters, true)
        let tcp = nw_tcp_create_options()
        // `write` gives whole values, so there is nothing to wait for.
        nw_tcp_options_set_no_delay(tcp, true)
        nw_protocol_stack_set_transport_protocol(nw_parameters_copy_default_protocol_stack(parameters), tcp)
        connection = nw_connection_create(nw_endpoint_create_host(host, String(Int(port))), parameters)
        self.patience = patience
    }

    /// The handler holds the connection until macOS says that it is over.
    func start() {
        nw_connection_set_queue(connection, DispatchQueue(label: "roc-native-macos.tcp", qos: .userInitiated))
        nw_connection_set_state_changed_handler(connection) { [self] state, error in changed(state, error) }
        nw_connection_start(connection)
    }

    private func changed(_ state: nw_connection_state_t, _ error: nw_error_t?) {
        switch state {
        case nw_connection_state_ready:
            shared.withLock { $0.opening = .open }
        case nw_connection_state_waiting, nw_connection_state_failed:
            let isOver = state == nw_connection_state_failed, cause = error.map(Self.cause)
            let wasOpen = shared.withLock { shared in
                guard shared.opening == .open else {
                    shared.opening.stopped(cause.map(TcpRefusal.init), forGood: isOver)
                    return false
                }
                shared.state.fail(cause.map(TcpEnd.init) ?? .reset)
                return true
            }
            // A read waits for the end of a receive, and one that waits for a way back has none.
            if wasOpen, !isOver { nw_connection_cancel(connection) }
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
        case end(TcpEnd)
        case wait(OpaquePointer)
    }

    func read(most: Int, counting work: RequestWork?) -> Read {
        let (step, bytes) = shared.withLock { shared -> (TcpState.Read, Bytes?) in
            let step = shared.state.read(most: most)
            guard case .take(let count) = step, let data = shared.received else { return (step, nil) }
            defer {
                shared.taken += count
                if shared.state.kept == 0 { shared.received = nil }
            }
            return (step, Bytes(data: data, start: shared.taken, count: count))
        }
        switch step {
        case .take: return .bytes(bytes!)
        case .end(let end): return .end(end)
        case .receive:
            work?.count(.tcpReceive)
            receive()
            return .wait(readable.raw)
        case .wait: return .wait(readable.raw)
        }
    }

    private func receive() {
        nw_connection_receive(connection, 1, UInt32(TcpState.piece)) { [self] data, _, isLast, error in
            shared.withLock { shared in
                let count = data.map { __dispatch_data_get_size($0) } ?? 0
                guard shared.state.received(count, isLast: isLast, failure: error.map { TcpEnd(Self.cause($0)) }), count > 0 else { return }
                shared.received = data
                shared.taken = 0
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
        switch shared.withLock({ $0.state.write(left: left) }) {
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
            shared.withLock { $0.state.sent(failure: error.map { TcpEnd(Self.cause($0)) }) }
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
            shared.received = nil
            return shared.state.close()
        }
        guard isFirst else { return }
        if orderly { nw_connection_cancel(connection) } else { nw_connection_force_cancel(connection) }
        readable.set()
        writable.set()
    }

    // MARK: Errors

    private static func cause(_ error: nw_error_t) -> TcpCause {
        let code = nw_error_get_error_code(error)
        return nw_error_get_error_domain(error) == nw_error_domain_dns ? .dns(code) : .posix(code)
    }
}
