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

/// The answer about a program that exited with `status`.
private func ended(_ status: UInt8, _ output: String = "", _ errors: String = "") -> [UInt8] { ended(status, Array(output.utf8), Array(errors.utf8)) }

private func ended(_ status: UInt8, _ output: [UInt8], _ errors: [UInt8] = []) -> [UInt8] {
    var bytes: [UInt8] = [0, 0, status]
    Wire.putU64(&bytes, UInt64(output.count))
    return bytes + output + errors
}
