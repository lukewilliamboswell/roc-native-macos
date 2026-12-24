import Darwin
import HostCore
import RocABI
import Synchronization

/// What a job asked the host to start.
struct ProgramCommand {
    enum Errors: UInt8 { case pipe = 0, discard, merge }

    var program: String
    var arguments: [String] = []
    var folder: String?
    var environment: [(name: String, value: String)] = []
    var errors = Errors.pipe
}

/// A program that the host started, with the host's ends of its pipes. Only the job's
/// coroutine reads, writes and closes them. The watch and a quit use what the lock has.
/// Nothing here waits: a pipe that has nothing says so, and `changed` tells of more.
final class ChildProcess: ExclusiveResource, @unchecked Sendable {
    /// Set when it has ended, and when a pipe that was asked about is ready.
    let changed = ZlEvent()
    let life = Mutex(ProcessLife())
    /// Set once, before the watch knows of it.
    private(set) var number: pid_t = 0
    private var input: Int32 = -1, output: Int32 = -1, errors: Int32 = -1

    /// What a read asks for, which is all that a pipe holds.
    static let piece = 64 << 10

    enum Stream: UInt8 { case output = 0, errors }

    /// What line reads took from the output and no line has given yet, and how much of it
    /// was searched for an end.
    private var lines = LineBuffer()
    private var searched = 0

    /// How it ended, or nil while it runs.
    var exit: ProcessExit? { life.withLock { $0.exit } }

    // MARK: Starting

    /// Start `command`, or answer the system's error. No shell has a part in it.
    /// `hasInput`: the host writes its input, which is otherwise empty.
    func start(_ command: ProgramCommand, hasInput: Bool) -> Int32 {
        var theirs: [Int32] = []
        defer { for end in theirs { Darwin.close(end) } }
        /// The host's end of a pipe, and the program's, which closes here once it has started.
        func pipe(hostReads: Bool) -> (host: Int32, child: Int32)? {
            var ends: [Int32] = [-1, -1]
            guard roc_program_pipe(&ends, hostReads ? 0 : 1) == 0 else { return nil }
            theirs.append(ends[hostReads ? 1 : 0])
            return (ends[hostReads ? 0 : 1], ends[hostReads ? 1 : 0])
        }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return ENOMEM }
        defer { posix_spawn_file_actions_destroy(&actions) }
        if hasInput {
            guard let ends = pipe(hostReads: false) else { return __error().pointee }
            input = ends.host
            posix_spawn_file_actions_adddup2(&actions, ends.child, STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        guard let ends = pipe(hostReads: true) else { return __error().pointee }
        output = ends.host
        posix_spawn_file_actions_adddup2(&actions, ends.child, STDOUT_FILENO)
        switch command.errors {
        case .pipe:
            guard let ends = pipe(hostReads: true) else { return __error().pointee }
            errors = ends.host
            posix_spawn_file_actions_adddup2(&actions, ends.child, STDERR_FILENO)
        case .discard: posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        case .merge: posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        }
        posix_spawn_file_actions_addchdir_np(&actions, command.folder ?? "/")

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return ENOMEM }
        defer { posix_spawnattr_destroy(&attributes) }
        // Every descriptor of the app closes but the three above, and every signal does
        // what it does by default. The group is for ending what the program starts too.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = ~sigset_t(0), none = sigset_t(0)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)

        var argv = CStrings([command.program] + command.arguments), environ = CStrings(Self.environment(command.environment))
        defer {
            argv.free()
            environ.free()
        }
        let refusal = ProcessWatch.begin()
        guard refusal == 0 else { return refusal }
        var started: pid_t = 0
        let problem = posix_spawn(&started, command.program, &actions, &attributes, argv.pointers, environ.pointers)
        guard problem == 0 else {
            ProcessWatch.failed()
            return problem
        }
        number = started
        ProcessWatch.add(self)
        return 0
    }

    /// What a program needs to find its user's files, and nothing else of the app's.
    private static let inherited: [(name: String, value: String)] = ["HOME", "USER", "LOGNAME", "TMPDIR"].compactMap { name in
        getenv(name).map { (name, String(cString: $0)) }
    } + [("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")]

    private static func environment(_ changes: [(name: String, value: String)]) -> [String] {
        var all = inherited
        for change in changes {
            all.removeAll { $0.name == change.name }
            all.append(change)
        }
        return all.map { "\($0.name)=\($0.value)" }
    }

    // MARK: Its life

    /// Whether some of the group that was told to end can still run.
    var isEnding: Bool { life.withLock { $0.isEnding } }

    private func act(_ change: (inout ProcessLife) -> Bool) {
        let (isGone, pause) = life.withLock { life -> (Bool, Int?) in
            guard change(&life) else { return (false, nil) }
            // An error says that all of the group have ended, or are another user's.
            let isGone = life.signalled(noneIsLeft: killpg(number, SIGKILL) != 0)
            if isGone { while waitpid(number, nil, 0) < 0, __error().pointee == EINTR {} }
            // Until the program itself has ended, its end makes the watch look.
            return (isGone, life.pause)
        }
        if isGone { ProcessWatch.forget(self) }
        if let pause { ProcessWatch.lookAgain(number, after: pause) }
    }

    /// The watch has it in its list now, and still holds the list.
    func isWatched(isEnding: Bool) { act { $0.start(isEnding: isEnding) } }

    /// The watch and a quit end it like this. What the job reads and writes stays the job's.
    func kill() { act { $0.kill() } }

    /// `kill!`. What it started can be there for a moment, or in another group, with the
    /// other end of the input, and the job is told that nobody has it. The signal is
    /// first, because a program can end by itself when its input does.
    func killForJob() {
        kill()
        closeInput()
    }

    /// Look whether it has ended, and leave it its number. False when macOS has said so
    /// and does not have the end yet. After the end, end what is left of its group.
    func look() -> Bool {
        if let exit {
            act { $0.found(exit) }
            return true
        }
        var info = siginfo_t()
        // Only this thread takes the end of a program that `close` left running, so the
        // number is this program's.
        guard waitid(P_PID, id_t(number), &info, WEXITED | WNOWAIT | WNOHANG) == 0 else {
            if __error().pointee == EINTR { return false }
            fatal("macOS lost the end of program \(number) (error \(__error().pointee))")
        }
        guard info.si_pid == number else { return false }
        let code = UInt8(truncatingIfNeeded: info.si_status)
        act { $0.found(info.si_code == CLD_EXITED ? .exited(code) : .signalled(code)) }
        changed.set()
        return true
    }

    /// The signal is first here too, or a program could take the part of its input that it
    /// has for the whole.
    func close() {
        act { $0.close() }
        for end in [input, output, errors] where end >= 0 { Darwin.close(end) }
        (input, output, errors) = (-1, -1, -1)
        lines.clear()
    }

    // MARK: Its pipes

    enum Read {
        case bytes(Int)
        case ended
        case failed(Int32)
        /// `changed` is set when there is more.
        case wait
    }

    /// Read into `buffer` what the program has written.
    func read(_ stream: Stream, into buffer: UnsafeMutableRawBufferPointer) -> Read {
        guard stream == .output, lines.count > 0 else { return readPipe(stream == .output ? output : errors, into: buffer) }
        let count = min(lines.count, buffer.count)
        buffer.copyMemory(from: lines.bytes(count))
        lines.drop(count)
        searched = 0
        return .bytes(count)
    }

    private func readPipe(_ end: Int32, into buffer: UnsafeMutableRawBufferPointer) -> Read {
        guard end >= 0 else { return .ended }
        while true {
            let count = Darwin.read(end, buffer.baseAddress, buffer.count)
            if count > 0 { return .bytes(count) }
            if count == 0 { return .ended }
            let problem = __error().pointee
            if problem == EINTR { continue }
            guard problem == EAGAIN else { return .failed(problem) }
            return ProcessWatch.ask(end, EVFILT_READ, of: number) ? .wait : .failed(__error().pointee)
        }
    }

    enum Line {
        /// A line of so many bytes and what ends it. `takeLine` copies them.
        case line(Int, ending: Int)
        case tooLarge
        case ended
        case failed(Int32)
        case wait
    }

    /// The next line of the output, with at most `most` bytes before its `\n`. The last
    /// one needs no `\n`.
    func line(most: Int, counting work: RequestWork?) -> Line {
        while true {
            let limit = min(lines.count, most + 1)
            if searched < limit {
                let next = lines.ending(searched..<limit)
                work?.count(.lineSearchBytes, by: (next ?? limit) - searched)
                if let next {
                    let ending = next > 1 && lines.bytes(next)[next - 2] == UInt8(ascii: "\r") ? 2 : 1
                    return .line(next - ending, ending: ending)
                }
                searched = limit
            }
            // Those bytes stay for a read.
            if limit > most { return .tooLarge }
            switch readMore(counting: work) {
            case .bytes: continue
            case .ended: return lines.count > 0 ? .line(lines.count, ending: 0) : .ended
            case .failed(let code): return .failed(code)
            case .wait: return .wait
            }
        }
    }

    private func readMore(counting work: RequestWork?) -> Read {
        withUnsafeTemporaryAllocation(byteCount: Self.piece, alignment: 1) { buffer in
            let read = readPipe(output, into: buffer)
            if case .bytes(let count) = read {
                var copied = count
                lines.grow(by: count, copied: &copied).copyMemory(from: buffer.baseAddress!, byteCount: count)
                work?.count(.lineCopyBytes, by: copied)
            }
            return read
        }
    }

    /// Copy the line that `line` found, and drop it.
    func takeLine(_ count: Int, ending: Int, to target: UnsafeMutableRawPointer) {
        if count > 0 { target.copyMemory(from: lines.bytes(count).baseAddress!, byteCount: count) }
        lines.drop(count + ending)
        searched = 0
    }

    enum Written {
        case all
        /// Nobody reads any more, the program was killed or its input was closed.
        case closed
        case failed(Int32)
        case wait
    }

    /// What one call writes to a program that keeps up. The rest goes after a wait, which
    /// lets other jobs have the thread and ends a job that was stopped.
    private static let part = 1 << 20

    /// `sent` counts what the pipe took, across the calls of one write.
    func write(_ bytes: UnsafeRawBufferPointer, sent: inout Int) -> Written {
        // One that ended by itself can have left its input to what it started.
        if case .signalled = exit { closeInput() }
        guard input >= 0 else { return .closed }
        let limit = min(bytes.count, sent + Self.part)
        while sent < limit {
            let count = Darwin.write(input, bytes.baseAddress! + sent, limit - sent)
            if count >= 0 {
                sent += count
                continue
            }
            let problem = __error().pointee
            if problem == EINTR { continue }
            if problem == EPIPE { return .closed }
            guard problem == EAGAIN else { return .failed(problem) }
            break
        }
        if sent == bytes.count { return .all }
        return ProcessWatch.ask(input, EVFILT_WRITE, of: number) ? .wait : .failed(__error().pointee)
    }

    func closeInput() {
        if input >= 0 { Darwin.close(input) }
        input = -1
    }
}

/// Strings as C takes them, with a null pointer at the end.
private struct CStrings {
    private(set) var pointers: [UnsafeMutablePointer<CChar>?]

    init(_ strings: [String]) {
        pointers = strings.map { string in
            let bytes = string.utf8CString
            let copy = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
            for (index, byte) in bytes.enumerated() { copy[index] = byte }
            return copy
        } + [nil]
    }

    mutating func free() {
        for pointer in pointers { pointer?.deallocate() }
        pointers = []
    }
}
