import Darwin
import HostCore
import RocABI
import RocHost
import class RocHost.Host
import Synchronization

@_cdecl("roc_grant_register_cmd")
nonisolated func rocGrantRegisterCmd() -> UInt8 {
    // After the jobs have been told to stop.
    Grants.register(.cmd, teardownOrder: 7) { CmdService(grants: $0.grants) }
}

/// The page starts no program, so this has no request. It keeps the grants where a job
/// reads them, and ends the programs with the app.
@MainActor
final class CmdService: ServiceHandler {
    let kinds: [ServiceKind] = []

    nonisolated static let grants = Mutex(GrantTable.empty)

    init(grants: GrantTable) {
        Self.grants.withLock { $0 = grants }
        ProcessWatch.open()
    }

    func teardown() { ProcessWatch.endAll() }
}

/// The status bytes that `platform/Cmd.roc` reads (docs/wire-numbers.adoc).
enum CmdAnswer {
    static let notGranted: [UInt8] = [253], notFound: [UInt8] = [160], notExecutable: [UInt8] = [161], invalidSetting: [UInt8] = [164]
    static let closed: [UInt8] = [48], wrongContext: [UInt8] = [254]
    static let noFixture: [UInt8] = [167, 0, 0, 0, 0, 0]

    static func number(_ status: UInt8, _ value: Int) -> [UInt8] {
        var bytes = [status]
        Wire.putU64(&bytes, UInt64(value))
        return bytes
    }

    static func invalidArgument(_ index: Int) -> [UInt8] { number(162, index) }
    static func fileArgument(_ index: Int) -> [UInt8] { number(163, index) }
    static func tooManyProcesses(_ most: Int) -> [UInt8] { number(165, most) }
    static func tooLarge(_ most: Int) -> [UInt8] { number(166, most) }

    /// Why the system did not start a program.
    static func notStarted(_ code: Int32) -> [UInt8] {
        switch code {
        case ENOENT, ENOTDIR: return notFound
        case EACCES, ENOEXEC, EPERM: return notExecutable
        default: return unavailable(code)
        }
    }

    static func unavailable(_ code: Int32) -> [UInt8] {
        var bytes: [UInt8] = [167, 1]
        Wire.putU32(&bytes, UInt32(bitPattern: code))
        return bytes
    }

    static func exit(_ exit: ProcessExit) -> [UInt8] {
        switch exit {
        case .exited(let status): [0, status]
        case .signalled(let signal): [1, signal]
        }
    }
}

extension ProgramCommand {
    enum Reading {
        case command(ProgramCommand)
        case refused([UInt8])
    }

    /// Read what `Cmd.roc` wrote, and refuse what no program can be given: `program:str
    /// has_folder:u8 [folder:str] errors:u8 count:u32 (0 text:str | 1 token:u64 start:u64
    /// length:u64)*count count:u32 (name:str value:str)*count`. The grant comes first.
    static func read(_ request: [UInt8], files table: HandleTable) -> Reading {
        var input = Reader(request)
        var command = ProgramCommand(program: input.str())
        guard CmdService.grants.withLock({ $0.admits(program: command.program) }) else { return .refused(CmdAnswer.notGranted) }
        func isText(_ text: String) -> Bool { !text.utf8.contains(0) }

        command.folder = input.presence()
        if let folder = command.folder {
            var info = stat()
            guard folder.hasPrefix("/"), isText(folder), stat(folder, &info) == 0, info.st_mode & 0o170000 == 0o040000 else { return .refused(CmdAnswer.invalidSetting) }
        }
        guard let errors = Errors(rawValue: input.u8()) else { fatal("a command has an unknown rule for its errors") }
        command.errors = errors
        for index in 0..<Int(input.u32()) {
            if input.u8() == 0 {
                let text = input.str()
                guard isText(text) else { return .refused(CmdAnswer.invalidArgument(index)) }
                command.arguments.append(text)
            } else {
                guard let file = table.batchFile(input.u64()), input.u64() == 0, input.u64() == file.size,
                      !file.isTemporary, let path = file.currentPath(), file.isFile(at: path) else { return .refused(CmdAnswer.fileArgument(index)) }
                command.arguments.append(path)
            }
        }
        for _ in 0..<Int(input.u32()) {
            let name = input.str(), value = input.str()
            // The system's loader would put other code into the program.
            guard !name.isEmpty, !name.utf8.contains(UInt8(ascii: "=")), !name.hasPrefix("DYLD_"), isText(name), isText(value) else {
                return .refused(CmdAnswer.invalidSetting)
            }
            command.environment.append((name, value))
        }
        return .command(command)
    }
}

/// A call of `CmdHost`, from its start to its answer.
final class CmdCall: WaitingCall {
    /// The most bytes of one stream that `output!` holds.
    static let mostOutput = 16 << 20
    /// The most bytes of a line before its `\n`.
    static let mostLine = 1 << 20

    /// What `output!` has of a stream.
    private struct Gathered {
        var bytes: [UInt8] = []
        var isOver = false
    }

    private enum Doing {
        case output(ChildProcess, UnsafeMutableRawPointer)
        case read(ChildProcess, UInt64, ChildProcess.Stream)
        case line(ChildProcess, UInt64)
        case write(ChildProcess, UInt64, RocList, sent: Int)
        case wait(ChildProcess, UInt64)
        case answered([UInt8])
        case listed(RocList)
        case gathered(ProcessExit)
    }

    private var doing: Doing
    private var output = Gathered(), errors = Gathered()

    private init(_ doing: Doing) { self.doing = doing }

    /// The job's own timeout ends a program that takes too long.
    var milliseconds: UInt64 { UInt64(ZL_NO_DEADLINE) }

    /// Start a program in a slot of the job's table, which ends it when the job is stopped.
    private static func start(_ request: [UInt8], hasInput: Bool, in table: HandleTable) -> Result<(ChildProcess, UnsafeMutableRawPointer), Refusal> {
        let command: ProgramCommand
        let read = ProgramCommand.read(request, files: table)
        // Not before, because the command can name a file that Roc has dropped, and not
        // later, because a dropped program leaves room for this one.
        table.closeDropped()
        switch read {
        case .command(let read): command = read
        case .refused(let answer): return .failure(Refusal(answer: answer))
        }
        if JobPrograms.isAbsent.load(ordering: .relaxed) { return .failure(Refusal(answer: CmdAnswer.noFixture)) }
        let child = ChildProcess(), kind = HandleKind.process
        guard let box = table.mint(child, as: kind) else {
            return .failure(Refusal(answer: CmdAnswer.tooManyProcesses(kind.open >= kind.perApp ? kind.perApp : table.liveCount(of: kind))))
        }
        let problem = child.start(command, hasInput: hasInput)
        guard problem == 0 else {
            table.releaseUnsent(box)
            return .failure(Refusal(answer: CmdAnswer.notStarted(problem)))
        }
        return .success((child, box))
    }

    private struct Refusal: Error { let answer: [UInt8] }

    static func output(_ request: [UInt8], in table: HandleTable) -> CmdCall {
        switch start(request, hasInput: false, in: table) {
        case .failure(let refusal): CmdCall(.answered(refusal.answer))
        case .success(let (child, box)): CmdCall(.output(child, box))
        }
    }

    /// `spawn!`, which does not wait.
    static func spawn(_ request: [UInt8], in table: HandleTable) -> [UInt8] {
        switch start(request, hasInput: true, in: table) {
        case .failure(let refusal): refusal.answer
        case .success(let (_, box)): CmdAnswer.number(0, Int(truncatingIfNeeded: RocBoxU64.value(of: box)))
        }
    }

    /// The program is pinned until the answer.
    static func read(_ child: ChildProcess, _ token: UInt64, _ stream: ChildProcess.Stream) -> CmdCall { CmdCall(.read(child, token, stream)) }
    static func line(_ child: ChildProcess, _ token: UInt64) -> CmdCall { CmdCall(.line(child, token)) }
    static func write(_ child: ChildProcess, _ token: UInt64, _ bytes: RocList) -> CmdCall { CmdCall(.write(child, token, bytes, sent: 0)) }
    static func wait(_ child: ChildProcess, _ token: UInt64) -> CmdCall { CmdCall(.wait(child, token)) }

    func next(in context: UnsafeMutablePointer<WorkerContext>) -> OpaquePointer? {
        switch doing {
        case .output(let child, let box):
            // Both, so that a program that fills one goes on to write the other.
            let problem = Self.gather(.output, of: child, into: &output) ?? Self.gather(.errors, of: child, into: &errors)
            if let problem {
                doing = .answered(problem)
            } else {
                // It can end while something that it started still writes, and it can close
                // its streams and run on. The answer has all of the output and the end.
                guard output.isOver, errors.isOver, let exit = child.exit else { return child.changed.raw }
                doing = .gathered(exit)
            }
            context.pointee.thread.table.releaseUnsent(box)
        case .read(let child, let token, let stream):
            guard let answer = Self.read(stream, of: child, in: context) else { return child.changed.raw }
            finish(answer, token, in: context)
        case .line(let child, let token):
            switch child.line(most: Self.mostLine, counting: context.pointee.thread.files.work) {
            case .wait: return child.changed.raw
            case .ended: finish(.answered(CmdAnswer.closed), token, in: context)
            case .failed(let code): finish(.answered(CmdAnswer.unavailable(code)), token, in: context)
            case .tooLarge: finish(.answered(CmdAnswer.tooLarge(Self.mostLine)), token, in: context)
            case .line(let count, let ending):
                let list = context.list(count: 1 + count) { target in
                    target[0] = 0
                    child.takeLine(count, ending: ending, to: target.baseAddress! + 1)
                }
                finish(.listed(list), token, in: context)
            }
        case .write(let child, let token, let bytes, var sent):
            let answer: [UInt8]
            switch child.write(UnsafeRawBufferPointer(start: bytes.elements, count: bytes.length), sent: &sent) {
            case .wait:
                doing = .write(child, token, bytes, sent: sent)
                return child.changed.raw
            case .all: answer = [0]
            case .closed: answer = CmdAnswer.closed
            case .failed(let code): answer = CmdAnswer.unavailable(code)
            }
            bytes.releaseBytes()
            finish(.answered(answer), token, in: context)
        case .wait(let child, let token):
            guard let exit = child.exit else { return child.changed.raw }
            finish(.answered([0] + CmdAnswer.exit(exit)), token, in: context)
        case .answered, .listed, .gathered: break
        }
        return nil
    }

    private func finish(_ answer: Doing, _ token: UInt64, in context: UnsafeMutablePointer<WorkerContext>) {
        doing = answer
        context.pointee.thread.table.unpin(token, as: .process)
    }

    /// What is there of a stream, or nil to wait for some.
    private static func read(_ stream: ChildProcess.Stream, of child: ChildProcess, in context: UnsafeMutablePointer<WorkerContext>) -> Doing? {
        withUnsafeTemporaryAllocation(byteCount: ChildProcess.piece, alignment: 1) { buffer -> Doing? in
            switch child.read(stream, into: buffer) {
            case .wait: return nil
            case .ended: return .answered(CmdAnswer.closed)
            case .failed(let code): return .answered(CmdAnswer.unavailable(code))
            case .bytes(let count):
                return .listed(context.list(count: 1 + count) { target in
                    target[0] = 0
                    (target.baseAddress! + 1).copyMemory(from: buffer.baseAddress!, byteCount: count)
                })
            }
        }
    }

    /// Take what is there, or say what ends the call.
    private static func gather(_ stream: ChildProcess.Stream, of child: ChildProcess, into gathered: inout Gathered) -> [UInt8]? {
        if gathered.isOver { return nil }
        return withUnsafeTemporaryAllocation(byteCount: ChildProcess.piece, alignment: 1) { buffer -> [UInt8]? in
            while true {
                switch child.read(stream, into: buffer) {
                case .bytes(let count):
                    guard gathered.bytes.count + count <= mostOutput else { return CmdAnswer.tooLarge(mostOutput) }
                    gathered.bytes.append(contentsOf: UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(buffer)[..<count]))
                case .ended:
                    gathered.isOver = true
                    return nil
                case .failed(let code): return CmdAnswer.unavailable(code)
                case .wait: return nil
                }
            }
        }
    }

    func answer(in context: UnsafeMutablePointer<WorkerContext>) -> RocList {
        switch doing {
        case .answered(let bytes): return context.list(bytes)
        case .gathered(let exit):
            // `0 how:u8 code:u8 length:u64 output errors`
            var head: [UInt8] = [0] + CmdAnswer.exit(exit)
            Wire.putU64(&head, UInt64(output.bytes.count))
            return context.list(count: head.count + output.bytes.count + errors.bytes.count) { target in
                target.copyBytes(from: head)
                var at = head.count
                for part in [output.bytes, errors.bytes] {
                    UnsafeMutableRawBufferPointer(rebasing: target[at...]).copyBytes(from: part)
                    at += part.count
                }
            }
        case .listed(let list): return list
        case .output, .read, .line, .write, .wait: fatal("a call of a program was asked for an answer that it does not have")
        }
    }
}

// The worker runtime begins a call with one of these (host/zig/src/cmd.zig). Each returns
// before the coroutine lets its thread go.

@_cdecl("zl_host_cmd_output")
public func cmdOutputs(_ request: RocList) {
    guard let context = WorkerContext.task() else { return request.releaseBytes() }
    context.checkStop()
    let bytes = request.bytes, thread = context.pointee.thread
    request.releaseBytes()
    thread.call = CmdCall.output(bytes, in: thread.table)
}

/// Begin a call on a program that `spawn!` started, which stays open until its answer.
private func begins(_ effect: String, _ token: UInt64, _ call: (ChildProcess) -> CmdCall) -> Bool {
    guard WorkerContext.task() != nil else { return false }
    let (context, child) = program(effect, token)
    context.pointee.thread.call = call(child)
    return true
}

private func program(_ effect: String, _ token: UInt64) -> (UnsafeMutablePointer<WorkerContext>, ChildProcess) {
    let (context, resource) = WorkerContext.job(effect, uses: token, as: .process)
    guard let child = resource as? ChildProcess else { fatal("a program stays in the job that started it") }
    return (context, child)
}

@_cdecl("zl_host_cmd_read")
public func cmdReads(_ token: UInt64, _ stream: UInt8) {
    guard let stream = ChildProcess.Stream(rawValue: stream) else { fatal("a job reads an unknown stream of a program") }
    _ = begins("Cmd.stdout", token) { .read($0, token, stream) }
}

@_cdecl("zl_host_cmd_line")
public func cmdReadsLine(_ token: UInt64) { _ = begins("Cmd.stdout_lines", token) { .line($0, token) } }

@_cdecl("zl_host_cmd_write")
public func cmdWrites(_ token: UInt64, _ bytes: RocList) {
    if !begins("Cmd.write!", token, { .write($0, token, bytes) }) { bytes.releaseBytes() }
}

@_cdecl("zl_host_cmd_wait")
public func cmdWaits(_ token: UInt64) { _ = begins("Cmd.wait!", token) { .wait($0, token) } }

extension RocHosted {
    static func cmdHostSpawn(_ request: RocList) -> RocList {
        let bytes = request.bytes
        request.releaseBytes()
        guard let context = WorkerContext.task() else { return WorkerContext.answer(CmdAnswer.wrongContext) }
        context.checkStop()
        return context.list(CmdCall.spawn(bytes, in: context.pointee.thread.table))
    }

    static func cmdHostBoxed(_ token: UInt64) -> UnsafeMutableRawPointer {
        let context = WorkerContext.job("Cmd.spawn!")
        if let box = context.pointee.thread.table.box(token, as: .process) { return box }
        context.fault(.contract, "contract: a program that Cmd started has no box")
    }

    static func cmdHostCloseInput(_ token: UInt64) -> UInt8 { act(on: token, "Cmd.close_input!") { $0.closeInput() } }

    static func cmdHostKill(_ token: UInt64) -> UInt8 { act(on: token, "Cmd.kill!") { $0.killForJob() } }

    private static func act(on token: UInt64, _ effect: String, _ body: (ChildProcess) -> Void) -> UInt8 {
        guard WorkerContext.task() != nil else { return CmdAnswer.wrongContext[0] }
        let (context, child) = program(effect, token)
        body(child)
        context.pointee.thread.table.unpin(token, as: .process)
        return 0
    }
}

// Swift checks each exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkCmdSignatures() {
    zl_host_cmd_output(RocList())
    zl_host_cmd_read(0, 0)
    zl_host_cmd_line(0)
    zl_host_cmd_write(0, RocList())
    zl_host_cmd_wait(0)
}
