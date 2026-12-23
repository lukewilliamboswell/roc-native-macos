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
    let kinds: [UInt16] = []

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
    private static let piece = 64 << 10

    /// What `output!` has of a stream.
    private struct Gathered {
        var bytes: [UInt8] = []
        var isOver = false
    }

    private enum Doing {
        case output(ChildProcess, UnsafeMutableRawPointer)
        case answered([UInt8])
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
        switch ProgramCommand.read(request, files: table) {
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
        case .answered, .gathered: break
        }
        return nil
    }

    /// Take what is there, or say what ends the call.
    private static func gather(_ stream: ChildProcess.Stream, of child: ChildProcess, into gathered: inout Gathered) -> [UInt8]? {
        if gathered.isOver { return nil }
        return withUnsafeTemporaryAllocation(byteCount: piece, alignment: 1) { buffer -> [UInt8]? in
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
        case .output: fatal("a call of a program was asked for an answer that it does not have")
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
    // Before the files that Roc has dropped close, because the command can name one.
    thread.call = CmdCall.output(bytes, in: thread.table)
    thread.table.closeDropped()
}

// Swift checks each exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkCmdSignatures() {
    zl_host_cmd_output(RocList())
}
