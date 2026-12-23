import HostCore
import RocABI
import RocHost
import class RocHost.Host
import Synchronization

@_cdecl("roc_grant_register_tcp")
nonisolated func rocGrantRegisterTcp() -> UInt8 {
    Grants.register(.tcp, teardownOrder: 6) { TcpService(grants: $0.grants) }
}

/// The page opens no connection, so this has no request. It keeps the grants
/// where a job reads them.
@MainActor
final class TcpService: ServiceHandler {
    let kinds: [UInt16] = []

    nonisolated static let grants = Mutex(GrantTable.empty)

    init(grants: GrantTable) { Self.grants.withLock { $0 = grants } }
}

/// The status bytes that `platform/Tcp.roc` reads (docs/wire-numbers.adoc).
private enum TcpAnswer {
    static let wrongContext: [UInt8] = [254], notGranted: [UInt8] = [253], closed: [UInt8] = [48]
    static let invalidEndpoint: [UInt8] = [70]
    /// Before the bytes of a line that the peer did not end.
    static let unended: UInt8 = 78

    static func number(_ status: UInt8, _ value: Int) -> [UInt8] {
        var bytes = [status]
        Wire.putU64(&bytes, UInt64(value))
        return bytes
    }

    static func unavailable(_ status: UInt8, _ cause: TcpCause) -> [UInt8] {
        let (source, code): (UInt8, Int32) = switch cause {
        case .noFixture: (0, 0)
        case .posix(let code): (1, code)
        case .dns(let code): (2, code)
        case .tls(let code): (3, code)
        }
        var bytes = [status, source]
        Wire.putU32(&bytes, UInt32(bitPattern: code))
        return bytes
    }

    static func refused(_ refusal: TcpRefusal) -> [UInt8] {
        switch refusal {
        case .nameNotFound: [64]
        case .refused: [65]
        case .unreachable: [66]
        case .timedOut: [67]
        case .localNetworkDenied: [71]
        case .untrusted(let distrust): untrusted(distrust)
        case .unavailable(let cause): unavailable(69, cause)
        }
    }

    static func untrusted(_ distrust: TcpDistrust) -> [UInt8] {
        let (kind, code): (UInt8, Int32) = switch distrust {
        case .unknownIssuer: (1, 0)
        case .expired: (2, 0)
        case .nameMismatch: (3, 0)
        case .invalidRoots: (4, 0)
        case .handshakeFailed(let code): (5, code)
        }
        var bytes = [79, kind]
        Wire.putU32(&bytes, UInt32(bitPattern: code))
        return bytes
    }

    static func ended(_ end: TcpEnd) -> [UInt8] {
        switch end {
        case .closed: [72]
        case .reset: [74]
        case .timedOut: [75]
        case .unavailable(let cause): unavailable(77, cause)
        }
    }
}

/// A call of `TcpHost` that waits, from its start to its answer. The worker keeps
/// it, and a job that is stopped leaves it there. Only the job's coroutine uses it.
private final class TcpCall {
    private enum Doing {
        case connect(TcpConnection, UnsafeMutableRawPointer)
        case read(TcpConnection, UInt64, most: Int)
        case write(TcpConnection, UInt64, RocList, sent: Int)
        /// `begun`: the event of a look that has yet to be waited for.
        case line(TcpConnection, UInt64, begun: OpaquePointer?)
        case answered([UInt8])
        case listed(RocList)
        case received(TcpConnection.Bytes)
    }

    private var doing: Doing
    private let patience: UInt64?
    private var deadline: UInt64?

    /// When the host gives up a connection that lost its way.
    private var givesUpAt: UInt64?

    private init(_ doing: Doing, patience: UInt64? = nil) {
        self.doing = doing
        self.patience = patience
        deadline = patience.map { HostClock.now() + $0 }
    }

    /// `port:u16 connect_ms:u32 has_io_timeout:u8 io_ms:u32 host:str security:u8`, where
    /// 1 is TLS with the Mac's authorities and 2 has more behind it, as `length:u32 pem`.
    static func connect(_ request: [UInt8], in table: HandleTable) -> TcpCall {
        var input = Reader(request)
        let port = input.u16(), connectMs = input.u32(), hasPatience = input.u8() == 1, ioMs = input.u32(), host = input.str(), security = input.u8()
        guard port != 0, !host.isEmpty else { return TcpCall(.answered(TcpAnswer.invalidEndpoint)) }
        guard TcpService.grants.withLock({ $0.admits(host: host, port: port) }) else { return TcpCall(.answered(TcpAnswer.notGranted)) }
        var trust: TcpTrust?
        if security != 0 {
            trust = TcpTrust(host: host, pem: security == 2 ? input.raw(Int(input.u32())) : nil)
            guard trust != nil else { return TcpCall(.answered(TcpAnswer.untrusted(.invalidRoots))) }
        }
        guard !JobNetwork.isAbsent.load(ordering: .relaxed) else { return TcpCall(.answered(TcpAnswer.unavailable(69, .noFixture))) }
        // The slot comes first, so a refused connect looks up nothing.
        let connection = TcpConnection(host: host, port: port, patience: hasPatience ? UInt64(ioMs) * 1_000_000 : nil, trust: trust)
        guard let box = table.mint(connection, as: .connection) else {
            let kind = HandleKind.connection, isAppFull = kind.open >= kind.perApp
            return TcpCall(.answered(TcpAnswer.number(68, isAppFull ? kind.perApp : table.liveCount(of: kind))))
        }
        connection.start()
        return TcpCall(.connect(connection, box), patience: UInt64(connectMs) * 1_000_000)
    }

    /// `connection` is pinned until the answer, or nil when it went away.
    static func read(_ connection: TcpConnection?, _ token: UInt64, most: UInt64, in table: HandleTable) -> TcpCall {
        guard let connection else { return TcpCall(.answered(TcpAnswer.closed)) }
        guard most <= UInt64(TcpState.mostRead) else {
            table.unpin(token, as: .connection)
            return TcpCall(.answered(TcpAnswer.number(76, TcpState.mostRead)))
        }
        return TcpCall(.read(connection, token, most: Int(most)), patience: connection.patience)
    }

    static func write(_ connection: TcpConnection?, _ token: UInt64, _ bytes: RocList) -> TcpCall {
        guard let connection else {
            bytes.releaseBytes()
            return TcpCall(.answered(TcpAnswer.closed))
        }
        return TcpCall(.write(connection, token, bytes, sent: 0), patience: connection.patience)
    }

    /// A line that has come needs no wait, and then no pin and no step of the table,
    /// which could be one for each few bytes.
    static func line(_ token: UInt64, in context: UnsafeMutablePointer<WorkerContext>) -> TcpCall {
        let thread = context.pointee.thread
        guard let connection = thread.table.batchResource(token) as? TcpConnection else {
            _ = context.pin(token, as: .connection)
            return TcpCall(.answered(TcpAnswer.closed))
        }
        switch look(at: connection, in: context) {
        case .answer(let answer): return TcpCall(answer)
        case .wait(let event, _):
            _ = context.pin(token, as: .connection)
            return TcpCall(.line(connection, token, begun: event), patience: connection.patience)
        }
    }

    private enum Look {
        case answer(Doing)
        case wait(OpaquePointer, isLonger: Bool)
    }

    private static func look(at connection: TcpConnection, in context: UnsafeMutablePointer<WorkerContext>) -> Look {
        let work = context.pointee.thread.files.work
        switch connection.line(counting: work) {
        case .wait(let event, let isLonger): return .wait(event, isLonger: isLonger)
        case .tooLarge: return .answer(.answered(TcpAnswer.number(76, TcpState.mostRead)))
        case .end(let end): return .answer(.answered(TcpAnswer.ended(end)))
        case .line(let count, let ending):
            work?.count(.tcpReceiveBytes, by: count + ending)
            return .answer(.listed(held(count, ending: ending, of: connection, in: context)))
        case .unended(let count):
            work?.count(.tcpReceiveBytes, by: count)
            return .answer(.listed(held(count, status: TcpAnswer.unended, of: connection, in: context)))
        }
    }

    /// The bytes held go with the connection, so this comes before the end of its pin.
    private static func held(_ count: Int, status: UInt8 = 0, ending: Int = 0, of connection: TcpConnection, in context: UnsafeMutablePointer<WorkerContext>) -> RocList {
        context.list(count: 1 + count) { target in
            target[0] = status
            connection.copyHeld(count, ending: ending, to: target.baseAddress! + 1)
        }
    }

    /// The event to wait for, or nil once there is an answer.
    func next(in context: UnsafeMutablePointer<WorkerContext>) -> OpaquePointer? {
        let thread = context.pointee.thread, table = thread.table, work = thread.files.work
        let isLate = deadline.map { HostClock.now() >= $0 } ?? false
        switch doing {
        case .connect(let connection, let box):
            switch connection.opened(isLate: isLate) {
            case .wait(let event): return event
            case .open: doing = .answered(TcpAnswer.number(0, Int(truncatingIfNeeded: RocBoxU64.value(of: box))))
            case .failed(let refusal):
                table.releaseUnsent(box)
                doing = .answered(TcpAnswer.refused(refusal))
            }
        case .read(let connection, let token, let most):
            if most == 0 {
                doing = .answered([0])
            } else {
                switch connection.read(most: most, counting: work) {
                case .wait(let event):
                    guard let end = endOfWait(for: connection) else { return event }
                    doing = .answered(TcpAnswer.ended(end))
                case .end(let end): doing = .answered(TcpAnswer.ended(end))
                case .bytes(let bytes):
                    work?.count(.tcpReceiveBytes, by: bytes.count)
                    doing = .received(bytes)
                case .held(let count):
                    work?.count(.tcpReceiveBytes, by: count)
                    doing = .listed(Self.held(count, of: connection, in: context))
                }
            }
            table.unpin(token, as: .connection)
        case .line(let connection, let token, let begun):
            if let begun {
                // It can have lost its way before this read asked.
                guard let end = endOfWait(for: connection) else {
                    doing = .line(connection, token, begun: nil)
                    return begun
                }
                doing = .answered(TcpAnswer.ended(end))
                table.unpin(token, as: .connection)
                return nil
            }
            switch Self.look(at: connection, in: context) {
            case .answer(let answer): doing = answer
            case .wait(let event, let isLonger):
                // More of the line came, so the read moves on.
                if isLonger { deadline = patience.map { HostClock.now() + $0 } }
                guard let end = endOfWait(for: connection) else { return event }
                doing = .answered(TcpAnswer.ended(end))
            }
            table.unpin(token, as: .connection)
        case .write(let connection, let token, let bytes, var sent):
            let end: TcpEnd?, before = sent
            switch connection.write(UnsafeRawBufferPointer(start: bytes.elements, count: bytes.length), sent: &sent, counting: work) {
            case .wait(let event):
                // macOS took a piece, so the write moves on.
                if sent > before { deadline = patience.map { HostClock.now() + $0 } }
                guard isLate, sent == before else {
                    doing = .write(connection, token, bytes, sent: sent)
                    return event
                }
                end = .timedOut
            case .end(let reason): end = reason
            case .all: end = nil
            }
            table.unpin(token, as: .connection)
            bytes.releaseBytes()
            doing = .answered(end.map(TcpAnswer.ended) ?? [0])
            if end != nil {
                connection.cut()
                table.close(token)
            }
        case .answered, .listed, .received: break
        }
        return nil
    }

    /// What ends a read that found nothing, or nil while it can wait.
    private func endOfWait(for connection: TcpConnection) -> TcpEnd? {
        let now = HostClock.now()
        givesUpAt = nil
        switch connection.loss(at: now) {
        case .none: break
        case .quiet(let until): givesUpAt = until
        case .over(let end): return end
        }
        return deadline.map { now >= $0 } == true ? .timedOut : nil
    }

    /// How long the wait can last from now.
    var milliseconds: UInt64 {
        guard let first = givesUpAt.map({ min($0, deadline ?? .max) }) ?? deadline else { return UInt64(ZL_NO_DEADLINE) }
        return HostClock.elapsed(from: HostClock.now(), to: first) / 1_000_000 + 1
    }

    func answer(in context: UnsafeMutablePointer<WorkerContext>) -> RocList {
        switch doing {
        case .answered(let bytes): return context.list(bytes)
        case .listed(let list): return list
        case .received(let bytes):
            return context.list(count: 1 + bytes.count) { target in
                target[0] = 0
                bytes.copy(to: UnsafeMutableRawBufferPointer(rebasing: target[1...]))
            }
        default: fatal("a TCP call was asked for an answer that it does not have")
        }
    }
}

// The worker runtime asks for these between its waits (host/zig/src/tcp.zig).
// Each returns before the coroutine lets its thread go.

@_cdecl("zl_host_tcp_connect")
public func tcpConnects(_ request: RocList) {
    guard let context = WorkerContext.task() else { return request.releaseBytes() }
    _ = WorkerContext.job("Tcp.connect!")
    let bytes = request.bytes
    request.releaseBytes()
    let thread = context.pointee.thread
    thread.call = TcpCall.connect(bytes, in: thread.table)
}

@_cdecl("zl_host_tcp_read")
public func tcpReads(_ token: UInt64, _ most: UInt64) {
    guard let context = WorkerContext.task() else { return }
    let (_, resource) = WorkerContext.job("Tcp.read!", uses: token, as: .connection)
    let thread = context.pointee.thread
    thread.call = TcpCall.read(resource as? TcpConnection, token, most: most, in: thread.table)
}

@_cdecl("zl_host_tcp_write")
public func tcpWrites(_ token: UInt64, _ bytes: RocList) {
    guard let context = WorkerContext.task() else { return bytes.releaseBytes() }
    let (_, resource) = WorkerContext.job("Tcp.write!", uses: token, as: .connection)
    context.pointee.thread.call = TcpCall.write(resource as? TcpConnection, token, bytes)
}

@_cdecl("zl_host_tcp_line")
public func tcpReadsLine(_ token: UInt64) {
    guard let context = WorkerContext.task() else { return }
    context.pointee.thread.call = TcpCall.line(token, in: context)
    // This closes what Roc has dropped, which can be the connection of this call.
    _ = WorkerContext.job("Tcp.lines")
}

@_cdecl("zl_host_tcp_next")
public func tcpNext(_ milliseconds: UnsafeMutablePointer<UInt64>?) -> OpaquePointer? {
    guard let context = WorkerContext.task(), let call = context.pointee.thread.call as? TcpCall else { return nil }
    guard let event = call.next(in: context) else { return nil }
    milliseconds?.pointee = call.milliseconds
    return event
}

@_cdecl("zl_host_tcp_answer")
public func tcpAnswer() -> RocList {
    guard let context = WorkerContext.task(), let call = context.pointee.thread.call as? TcpCall else {
        return WorkerContext.answer(TcpAnswer.wrongContext)
    }
    context.pointee.thread.call = nil
    return call.answer(in: context)
}

extension RocHosted {
    static func tcpHostBoxed(_ token: UInt64) -> UnsafeMutableRawPointer {
        let context = WorkerContext.job("Tcp.connect!")
        if let box = context.pointee.thread.table.box(token, as: .connection) { return box }
        context.fault(.contract, "contract: a connection that Tcp opened has no box")
    }

    static func tcpHostClose(_ token: UInt64) -> UInt8 {
        guard let context = WorkerContext.task() else { return 254 }
        let (_, resource) = WorkerContext.job("Tcp.close!", uses: token, as: .connection)
        guard resource != nil else { return 48 }
        let table = context.pointee.thread.table
        table.unpin(token, as: .connection)
        table.close(token)
        return 0
    }
}

// Swift checks each exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkTcpSignatures() {
    zl_host_tcp_connect(RocList())
    zl_host_tcp_read(0, 0)
    zl_host_tcp_write(0, RocList())
    zl_host_tcp_line(0)
    _ = zl_host_tcp_next(nil)
    _ = zl_host_tcp_answer()
}
