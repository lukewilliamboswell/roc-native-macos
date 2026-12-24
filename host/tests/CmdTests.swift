import EngineStub
import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

/// Jobs that run programs which every Mac has, through the hosted functions that `Cmd`
/// calls, on the real worker runtime.
@MainActor
enum CmdTests {
    static let cases: [Case] = [
        Case("CmdTests.howAProgramEnds") {
            try run { _ in
                try check(output("/bin/echo", ["a b", "", "$HOME;"]) == ended(0, "a b  $HOME;\n"), "An argument changed on its way.")
                try check(output("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"]) == ended(3, "out\n", "err\n"), "The parts of an answer are mixed up.")
                try check(output("/bin/sh", ["-c", "exit 255"]) == ended(255), "The largest status is another one.")
                try check(output("/bin/sh", ["-c", "kill -TERM $$"]) == [0, 1, 15] + [UInt8](repeating: 0, count: 8), "A signal is no status.")
                try check(output("/bin/sh", ["-c", "echo 1; echo 2 >&2; echo 3"], errors: 2) == ended(0, "1\n2\n3\n"), "The errors are not in the output.")
                try check(output("/bin/sh", ["-c", "echo 2 >&2"], errors: 1) == ended(0), "The errors were not discarded.")
                try check(output("/bin/sh", ["-c", "(sleep 0.2; echo late) & echo soon"]) == ended(0, "soon\nlate\n"), "What the program started was cut off.")
                // It reads its input to the end.
                try check(output("/bin/cat") == ended(0), "The input is not empty.")
            }
        },
        // A pipe holds 64 KiB, so a program waits when nobody reads one of them.
        Case("CmdTests.bothStreamsFill") {
            try run { _ in
                let answer = output("/bin/sh", ["-c", "head -c 300000 /dev/zero >&2; head -c 300000 /dev/zero; head -c 300000 /dev/zero >&2"])
                try check(answer.count == 11 + 900_000 && answer[..<11] == ended(0, [UInt8](repeating: 0, count: 300_000))[..<11], "Bytes were lost.")
                try check(output("/usr/bin/yes") == CmdAnswer.tooLarge(16 << 20), "A program that writes for ever was not ended.")
            }
        },
        Case("CmdTests.linesOfAProgram") {
            try run { _ in
                try check(try lines("printf 'one\\r\\n\\nthree\\nlast'") == ["one", "", "three", "last"] && lines("printf 'one\\n'") == ["one"] && lines(":") == [], "The lines are others.")
                // A line that comes in parts, and one of the most bytes that a line can have.
                try check(try lines("printf a; sleep 0.1; printf 'b\\nc'") == ["ab", "c"], "A line was cut in two.")
                let long = try JobProgram("head -c 1048576 /dev/zero; echo; head -c 1048577 /dev/zero; echo")
                try check(long.line().count == 1 + 1_048_576, "A line of the most bytes is too long.")
                try check(long.line() == CmdAnswer.tooLarge(1 << 20), "A line has no limit.")
                var left = 0
                while case let part = long.read(), part != [48] { left += part.count - 1 }
                try check(left == 1_048_578, "A read has \(left) bytes of the line that was too long.")
                // A read goes on where the lines stopped.
                let both = try JobProgram("printf 'one\\ntwo\\nthree'")
                try check(both.line() == [0] + Array("one".utf8) && both.read() == [0] + Array("two\nthree".utf8), "Bytes between lines and reads were lost.")
            }
        },
        Case("CmdTests.talkWithAProgram") {
            try run { _ in
                let program = try JobProgram("cat")
                for text in ["a\n", "b\n"] {
                    try check(program.write(Array(text.utf8)) == [0], "A write failed.")
                    try check(program.line() == [0] + Array(text.utf8.dropLast()), "The answer is another.")
                }
                try check(program.closeInput() == 0 && program.line() == [48], "The input did not end.")
                try check(program.end() == [0, 0, 0] && program.end() == [0, 0, 0], "The end changed.")
                try check(program.write([1]) == [48], "A write reached a closed input.")
                // More than a pipe holds, to one that starts late.
                let late = try JobProgram("sleep 0.1; wc -c")
                try check(late.write([UInt8](repeating: 1, count: 3_000_000)) == [0], "A long write failed.")
                _ = late.closeInput()
                try check(String(decoding: late.line().dropFirst(), as: UTF8.self).contains("3000000"), "A long write lost bytes.")
                // One that has gone reads nothing, and its signal must not reach the app.
                let gone = try JobProgram("exit 4")
                try check(gone.end() == [0, 0, 4] && gone.write([1]) == [48], "A write to nobody succeeded.")
                let killed = try JobProgram("echo a; sleep 60")
                try check(killed.line() == [0, UInt8(ascii: "a")] && killed.kill() == 0, "It was not killed.")
                try check(killed.line() == [48] && killed.end() == [0, 1, 9] && killed.kill() == 0, "A kill has another end.")
                let errors = try JobProgram("echo err >&2; echo out", errors: 0)
                try check(errors.read(1) == [0] + Array("err\n".utf8) && errors.read() == [0] + Array("out\n".utf8), "The streams are mixed up.")
            }
        },
        // The helper is in a group of its own, so it has the other end of the input for as
        // long as the host has this one, whatever happens to the program.
        Case("CmdTests.whoReadsTheInputAfterTheEnd") {
            let helper = "set -m; cat <&0 & set +m; "
            try run { _ in
                let killed = try JobProgram(helper + "echo a; sleep 60")
                try check(killed.write(Array("b\n".utf8)) == [0], "A write failed.")
                try check(Set([killed.line(), killed.line()]) == [[0] + Array("a".utf8), [0] + Array("b".utf8)], "The helper did not read.")
                try check(killed.kill() == 0 && killed.write([1]) == [48], "A write reached what a killed program started.")
                try check(killed.end() == [0, 1, 9] && killed.write([1]) == [48], "A write reached what a killed program started, after its end.")
                try check(killed.line() == [48], "The helper has the input still.")
                // Somebody else killed it.
                let ended = try JobProgram(helper + "kill -KILL $$")
                try check(ended.end() == [0, 1, 9] && ended.write([1]) == [48] && ended.line() == [48], "A write reached what a killed program started, though `kill!` was not called.")
                // It came to its end and left its input to the helper.
                let left = try JobProgram(helper + "exit 0")
                try check(left.end() == [0, 0, 0] && left.write(Array("c\n".utf8)) == [0] && left.line() == [0] + Array("c".utf8), "What a program left its input to can't read it.")
                try check(left.kill() == 0 && left.write([1]) == [48] && left.line() == [48], "A kill after the end left the input open.")
            }
        },
        // The close waits for the lock in front of the signal. A program whose input ended
        // before that has all this time to act on it.
        Case("CmdTests.aCloseSignalsFirst") {
            let mark = NSTemporaryDirectory() + "roc-input-ended-\(getpid())"
            defer { unlink(mark) }
            let child = ChildProcess(), isClosed = DispatchSemaphore(value: 0)
            let command = ProgramCommand(program: "/bin/sh", arguments: ["-c", "echo a; cat >/dev/null; : >\"$1\"", "sh", mark])
            try check(child.start(command, hasInput: true) == 0, "It did not start.")
            var byte: UInt8 = 0
            let limit = DispatchTime.now() + 5
            reading: while DispatchTime.now() < limit {
                if case .bytes = withUnsafeMutableBytes(of: &byte, { child.read(.output, into: $0) }) { break reading }
                usleep(1000)
            }
            child.life.withLock { _ in
                Thread.detachNewThread {
                    child.close()
                    isClosed.signal()
                }
                usleep(200_000)
            }
            try check(isClosed.wait(timeout: .now() + 5) == .success, "The close did not end.")
            try check(byte == UInt8(ascii: "a") && access(mark, F_OK) != 0, "The program saw the end of its input before it was killed.")
        },
        Case("CmdTests.mostProgramsOfAJob") {
            try run { _ in
                var running = try (0..<16).map { _ in try JobProgram("sleep 60") }
                try check(rocWait(roc_cmd_spawn(.ownedBytes(request("/bin/sleep", ["60"])))) == CmdAnswer.tooManyProcesses(16), "A job runs more than \(running.count) programs.")
                // One that nobody holds is killed while the job goes on.
                running.removeLast()
                running.append(try JobProgram("sleep 60"))
                let isKilled = DispatchTime.now() + 5
                while ProcessWatch.count > 16, DispatchTime.now() < isKilled { usleep(1000) }
                try check(ProcessWatch.count == 16, "A program that was dropped still runs.")
            }
        },
        Case("CmdTests.whatIsRefused") {
            try run { _ in
                for path in ["/bin/ls", "/BIN/echo", "/bin/../bin/echo", "/bin//echo", "echo", "", "/bin/echo\0"] {
                    try check(output(path) == [253], "\(path) is not in the grant.")
                }
                try check(output("/usr/bin/nothing-here") == [160] && output("/etc/hosts") == [161] && output("/usr") == [161], "A path without a program has another answer.")
                try check(output("/bin/echo", ["a", "b\0c"]) == CmdAnswer.invalidArgument(1), "A NUL byte cut an argument off.")
                for (name, value) in [("", "a"), ("A=B", "c"), ("A", "b\0"), ("DYLD_INSERT_LIBRARIES", "/a")] {
                    try check(output("/bin/echo", variables: [(name, value)]) == [164], "\(name) was set.")
                }
                for folder in ["", "bin", "/etc/hosts", "/nothing-here"] { try check(output("/bin/echo", folder: folder) == [164], "\(folder) is a folder.") }
                JobPrograms.isAbsent.store(true, ordering: .relaxed)
                defer { JobPrograms.isAbsent.store(false, ordering: .relaxed) }
                try check(output("/bin/echo") == CmdAnswer.noFixture && output("/bin/ls") == [253], "A spec started a program.")
            }
            try check(rocWait(roc_wait_cmd_output(.ownedBytes(request("/bin/echo")))) == [254], "The page started a program.")
        },
        Case("CmdTests.whatAProgramHasOfTheApp") {
            // A descriptor that the app forgot to keep to itself.
            let file = open("/dev/null", O_RDONLY), high = fcntl(file, F_DUPFD, 200)
            defer { for end in [file, high] { Darwin.close(end) } }
            setenv("ROC_TEST_SECRET", "a", 1)
            defer { unsetenv("ROC_TEST_SECRET") }
            try run { _ in
                try check(output("/bin/sh", ["-c", "for i in 0 1 2 3 4 5 6 7 8 9 \(file) \(high); do [ -e /dev/fd/$i ] && echo $i; done; exit 0"]) == ended(0, "0\n1\n2\n"),
                          "A program has a descriptor of the app.")
                let text = String(decoding: output("/usr/bin/env", variables: [("A", "1"), ("A", "2"), ("HOME", "/h")]).dropFirst(11), as: UTF8.self)
                let lines = Set(text.split(separator: "\n").map(String.init))
                try check(lines.isSuperset(of: ["A=2", "HOME=/h", "PATH=/usr/bin:/bin:/usr/sbin:/sbin"]) && !lines.contains("A=1"), "The variables are \(lines).")
                let names = Set(lines.map { String($0.prefix { $0 != "=" }) })
                try check(names.isSubset(of: ["A", "HOME", "PATH", "USER", "LOGNAME", "TMPDIR"]), "A program has \(names).")
                try check(output("/bin/pwd") == ended(0, "/\n") && output("/bin/pwd", folder: "/usr") == ended(0, "/usr\n"), "A program started in another folder.")
            }
        },
        // A process that left the program's group goes on after the app has gone. It must
        // not hold the app's folder.
        Case("CmdTests.aProgramThatStaysLetsGoOfTheRun") {
            let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            defer { try? FileManager.default.removeItem(atPath: parent) }
            try run { _ in
                var app: RunFolder? = RunFolder(in: parent)
                let folder = try require(app, "There is no run.").path()
                let answer = output("/bin/sh", ["-c", "set -m; /bin/sleep 60 </dev/null >/dev/null 2>&1 & echo $!"])
                let process = try require(Int32(String(decoding: answer.dropFirst(11), as: UTF8.self).trimmingCharacters(in: .newlines)), "The program did not start.")
                defer { kill(process, SIGKILL) }
                RunFolder.removeLeft(in: parent)
                try check(FileManager.default.fileExists(atPath: folder), "A start removed the folder of a run that goes on.")
                app = nil
                RunFolder.removeLeft(in: parent)
                try check(kill(process, 0) == 0, "The program ended with the app.")
                try check(!FileManager.default.fileExists(atPath: folder), "A program holds the folder of an app that has gone.")
            }
        },
        Case("CmdTests.aProgramEndsWhileOthersHaveTheThreads", process: .own(threads: 1), sanitizerSkip: .coroutineStackSwitch, endsWithoutAThread),
        Case("CmdTests.aStopEndsWhatItStarted") { try ends { $0.apply([0] + ServiceTableTests.cancel(1), layout: false) } },
        Case("CmdTests.aQuitEndsWhatItStarted") {
            defer { ProcessWatch.open() }
            try ends { _ in ProcessWatch.endAll() }
        },
        Case("CmdTests.aStartDuringAQuit") {
            defer { ProcessWatch.open() }
            ProcessWatch.endAll()
            try run { _ in try check(output("/bin/sleep", ["60"]) == CmdAnswer.unavailable(ECANCELED), "A program started during a quit.") }
        },
        // The app is gone after a quit, so nothing can end what starts later.
        Case("CmdTests.aQuitWaitsForAStart") {
            defer { ProcessWatch.open() }
            try check(ProcessWatch.begin() == 0, "No program can start.")
            let isOver = Atomic(false)
            Thread.detachNewThread {
                usleep(50_000)
                isOver.store(true, ordering: .relaxed)
                ProcessWatch.failed()
            }
            ProcessWatch.endAll()
            try check(isOver.load(ordering: .relaxed), "The quit went on while a program started.")
        },
    ]

    /// A program that has started another one is ended with it by `end`.
    private static func ends(_ end: @escaping @MainActor (Host) -> Void) throws {
        let note = NSTemporaryDirectory() + "roc-cmd-\(getpid())"
        defer { unlink(note) }
        let numbers = { (try? String(contentsOfFile: note, encoding: .utf8))?.split(separator: "\n").compactMap { pid_t($0) } ?? [] }
        try run(during: { host in
            try MainLoop.wait { numbers().count == 2 }
            end(host)
            try MainLoop.wait { numbers().allSatisfy { kill($0, 0) != 0 && errno == ESRCH } }
        }) { _ in _ = output("/bin/sh", ["-c", "sleep 60 & echo $! >> \"$0\"; echo $$ >> \"$0\"; wait", note]) }
    }

    /// The program of the oldest job ends while two others compute, one of them in its first
    /// slice. A spec's clock is held, so that slice ends only when the spec goes on.
    private static func endsWithoutAThread() throws {
        let table = try GrantTable.decode(HttpOriginTests.response([.cmd], programs: programs))
        CmdService.grants.withLock { $0 = table }
        defer { CmdService.grants.withLock { $0 = .empty } }
        let end = NSTemporaryDirectory() + "roc-cmd-end-\(getpid())"
        defer { unlink(end) }
        cmdJob.withLock { $0 = { _ = output("/bin/sh", ["-c", "until [ -e \"$0\" ]; do sleep 0.01; done", end]) } }
        try WorkerWaitTests.withService(job: { bytes, handles in
            bytes.bytes.suffix(4) == [0, 0, 0, 0] ? runsCmdJob(bytes, handles) : roc_test_computing_job(bytes, handles)
        }) { host, service in
            service.work.schedule.limit = 1
            service.holdClock()
            defer { zl_hold(0) }
            roc_test_computing_begin(false)
            defer { roc_test_computing_end() }
            host.apply([0] + WorkerWaitTests.start(0), layout: false)
            try MainLoop.wait { service.heedWaits(); return ProcessWatch.count == 1 && service.work.schedule.asleep == 1 }
            try check(service.computing() == nil, "A job that waits for a program was at rest.")
            host.apply([0] + WorkerWaitTests.start(1) + WorkerWaitTests.start(2, task: "other"), layout: false)
            try MainLoop.wait { roc_test_computing_begun() == 1 }
            try check(service.moveClock(by: 10), "The clock did not move.")
            try MainLoop.wait { roc_test_computing_begun() == 2 }
            try check(FileManager.default.createFile(atPath: end, contents: nil), "Could not end the program.")
            try MainLoop.wait { service.computing() == 3 }
            try check(ServiceTableTests.received.isEmpty && service.work.tally.preempted == 0, "A job gave way before its slice was over.")
            try check(service.moveClock(by: 10), "The clock did not move.")
            try MainLoop.wait { service.computing() == 2 }
            try check(ServiceTableTests.received.map(\.id) == [1] && service.work.tally.preempted == 1, "The program's job did not get the thread of the one that gave way.")
            roc_test_computing_end()
            try MainLoop.wait { service.isAtRest() && HandleKind.process.open == 0 && ProcessWatch.count == 0 }
        }
    }

    private static let programs = ["/bin/echo", "/bin/sh", "/bin/cat", "/bin/pwd", "/bin/sleep", "/usr/bin/yes", "/usr/bin/env", "/usr/bin/nothing-here", "/etc/hosts", "/usr"]

    /// Run `job` as a job. `during`: do this meanwhile, which can stop it.
    private static func run(during: (@MainActor (Host) throws -> Void)? = nil, job: @escaping @Sendable (Int) throws -> Void) throws {
        let table = try GrantTable.decode(HttpOriginTests.response([.cmd], programs: programs))
        CmdService.grants.withLock { $0 = table }
        defer { CmdService.grants.withLock { $0 = .empty } }
        let result = Mutex<String?>(nil)
        cmdJob.withLock {
            $0 = {
                do {
                    try job(0)
                    result.withLock { $0 = "" }
                } catch { result.withLock { $0 = String(describing: error) } }
            }
        }
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try ServiceTableTests.recording(configure: { $0.workCall = runsCmdJob }) { host in
            var body: [UInt8] = []
            Wire.putStr(&body, "cmd")
            for _ in 0..<4 { Wire.putU32(&body, 0) }  // input, files, timeout, memory limit
            body += [1, 1, 0]  // quit, cancel, no preparation
            host.apply([0] + ServiceTableTests.effect(1, kind: 8, body: body), layout: false)
            if let during {
                try during(host)
            } else {
                try MainLoop.wait { result.withLock { $0 } != nil }
                let problem = result.withLock { $0 } ?? ""
                try check(problem.isEmpty, problem)
            }
            try MainLoop.wait { HandleKind.process.open == 0 && ProcessWatch.count == 0 }
        }
    }
}

private let cmdJob = Mutex<(@Sendable () -> Void)?>(nil)

private func runsCmdJob(_ bytes: RocList, _ handles: RocList) -> RocList {
    bytes.releaseBytes()
    cmdJob.withLock { $0 }?()
    return .ownedBytes([0, 0, 0, 0])
}

private func rocWait(_ list: RocList) -> [UInt8] {
    defer { list.releaseBytes() }
    return list.bytes
}

/// What `Cmd.roc` writes.
private func request(_ program: String, _ arguments: [String] = [], folder: String? = nil, errors: UInt8 = 0, variables: [(String, String)] = []) -> [UInt8] {
    var bytes: [UInt8] = []
    Wire.putStr(&bytes, program)
    bytes.append(folder == nil ? 0 : 1)
    if let folder { Wire.putStr(&bytes, folder) }
    bytes.append(errors)
    Wire.putU32(&bytes, UInt32(arguments.count))
    for argument in arguments {
        bytes.append(0)
        Wire.putStr(&bytes, argument)
    }
    Wire.putU32(&bytes, UInt32(variables.count))
    for (name, value) in variables {
        Wire.putStr(&bytes, name)
        Wire.putStr(&bytes, value)
    }
    return bytes
}

private func output(_ program: String, _ arguments: [String] = [], folder: String? = nil, errors: UInt8 = 0, variables: [(String, String)] = []) -> [UInt8] {
    rocWait(roc_wait_cmd_output(.ownedBytes(request(program, arguments, folder: folder, errors: errors, variables: variables))))
}

/// What the platform's `Cmd.Process` does, on the job's coroutine. The box goes with
/// the last reference, as Roc's does.
private final class JobProgram {
    private let token: UInt64
    private let box: UnsafeMutableRawPointer

    init(_ script: String, errors: UInt8 = 1) throws {
        let answer = rocWait(roc_cmd_spawn(.ownedBytes(request("/bin/sh", ["-c", script], errors: errors))))
        try check(answer.count == 9 && answer[0] == 0, "\(script) did not start: \(answer)")
        var input = Reader(Array(answer.dropFirst()))
        token = input.u64()
        box = roc_cmd_boxed(token)
    }

    deinit { rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment) }

    func line() -> [UInt8] { rocWait(roc_wait_cmd_line(token)) }
    func read(_ stream: UInt8 = 0) -> [UInt8] { rocWait(roc_wait_cmd_read(token, stream)) }
    func write(_ bytes: [UInt8]) -> [UInt8] { rocWait(roc_wait_cmd_write(token, .ownedBytes(bytes))) }
    func end() -> [UInt8] { rocWait(roc_wait_cmd_wait(token)) }
    func closeInput() -> UInt8 { roc_cmd_close_input(token) }
    func kill() -> UInt8 { roc_cmd_kill(token) }
}

private func lines(_ script: String) throws -> [String] {
    let program = try JobProgram(script)
    var lines: [String] = []
    while case let line = program.line(), line != [48] {
        try check(line.first == 0, "A line is \(line)")
        lines.append(String(decoding: line.dropFirst(), as: UTF8.self))
    }
    return lines
}

/// The answer about a program that exited with `status`.
private func ended(_ status: UInt8, _ output: String = "", _ errors: String = "") -> [UInt8] { ended(status, Array(output.utf8), Array(errors.utf8)) }

private func ended(_ status: UInt8, _ output: [UInt8], _ errors: [UInt8] = []) -> [UInt8] {
    var bytes: [UInt8] = [0, 0, status]
    Wire.putU64(&bytes, UInt64(output.count))
    return bytes + output + errors
}
