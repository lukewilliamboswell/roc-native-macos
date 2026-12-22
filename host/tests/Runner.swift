import Foundation

/// These tests can discard frames behind the sanitizer runtime's back.
enum UnsafeUnwind: String {
    case signalHandlerLongJump = "signal-handler _longjmp"
    case workerLongJump = "worker fault _longjmp"
    case coroutineStackSwitch = "coroutine stack switch"
}

@MainActor
struct Case {
    let name: String
    let fatalMessage: String?
    let unsafeUnwind: UnsafeUnwind?
    let file: StaticString
    let line: UInt
    let body: @MainActor () throws -> Void

    init(_ name: String, fatalMessage: String? = nil, unsafeUnwind: UnsafeUnwind? = nil,
         file: StaticString = #filePath, line: UInt = #line, _ body: @escaping @MainActor () throws -> Void) {
        self.name = name
        self.fatalMessage = fatalMessage
        self.unsafeUnwind = unsafeUnwind
        self.file = file
        self.line = line
        self.body = body
    }

    func run(inProcess: Bool) throws {
        if !inProcess, let fatalMessage {
            try ChildRun.run(["--case", name]).checkFatal(fatalMessage, file: file, line: line)
        } else {
            try body()
        }
    }
}

struct CheckFailure: Error {
    let message: String
    let file: StaticString
    let line: UInt
}

func check(_ condition: Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
    if !condition { throw CheckFailure(message: message, file: file, line: line) }
}

func require<T>(_ value: T?, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let value else { throw CheckFailure(message: message, file: file, line: line) }
    return value
}

func corpusBytes(_ name: String) throws -> [UInt8] {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("corpus")
    return Array(try Data(contentsOf: directory.appendingPathComponent(name)))
}

@main
@MainActor
enum Runner {
    #if CORE_TEST
    private static let selfChecks: [Case] = []
    private static let childCases: [Case] = []
    #else
    private static let selfChecks = RunnerTests.selfChecks
    private static let childCases = RunnerTests.childCases + [ActorIsolationTests.childCase]
        + WorkerRecordingTests.childCases + EffectSpanTests.childCases + MenusTests.childCases + PopoverModelTests.childCases
    #endif

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        #if CORE_TEST
        Settings.start(allowsAlerts: false)
        #else
        Settings.start(observing: arguments != RocListTests.releaseArguments, allowsAlerts: false)
        #endif
        let cases = GeneratedCases.all.sorted { $0.name < $1.name }
        var names = Set<String>()
        for test in cases + selfChecks + childCases where !names.insert(test.name).inserted {
            die("Duplicate host test case \(test.name).")
        }

        if arguments.count == 2, !arguments[1].isEmpty, !arguments[1].hasPrefix("--") {
            switch arguments[0] {
            case "--traces":
                do {
                    try ReplayModels.supervise(arguments[1])
                } catch {
                    die("FAIL \(error)")
                }
                return
            case ReplayModels.workerOption:
                ReplayModels.worker(in: URL(fileURLWithPath: arguments[1], isDirectory: true))
                return
            default:
                break
            }
        }
        var failed = false
        var spent: [Substring: UInt64] = [:]
        for test in select(cases, arguments) {
            let started = DispatchTime.now().uptimeNanoseconds
            defer { spent[test.name.prefix { $0 != "." }, default: 0] += DispatchTime.now().uptimeNanoseconds - started }
            #if HOST_TEST_SANITIZED
            if let reason = test.unsafeUnwind {
                print("SKIP \(test.name): \(reason.rawValue) under sanitizers")
                continue
            }
            #endif
            #if !CORE_TEST
            roc_test_engine_reset()
            #endif
            do {
                try test.run(inProcess: arguments.first == "--case")
                print("PASS \(test.name)")
            } catch let error as CheckFailure {
                fputs("FAIL \(error.file):\(error.line): \(test.name): \(error.message)\n", __stderrp)
                failed = true
            } catch {
                fputs("FAIL \(test.file):\(test.line): \(test.name): \(error)\n", __stderrp)
                failed = true
            }
        }
        if arguments.isEmpty { reportSlowest(spent) }
        if failed { exit(1) }
    }

    /// Leave the slowest suites beside the runner for the gate's summary.
    private static func reportSlowest(_ spent: [Substring: UInt64]) {
        let slowest = spent.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(5)
        let text = slowest.map { "\($0.value / 1_000_000)\t\($0.key)\n" }.joined()
        do {
            try text.write(toFile: CommandLine.arguments[0] + "-slowest.txt", atomically: true, encoding: .utf8)
        } catch {
            die("Could not record the slowest suites: \(error)")
        }
    }

    private static func select(_ cases: [Case], _ arguments: [String]) -> [Case] {
        switch arguments {
        case []:
            return (cases + selfChecks).sorted { $0.name < $1.name }
        case ["--list"]:
            for test in cases { print(test.name) }
            return []
        default:
            if arguments.count == 2 {
                let name = arguments[1]
                if arguments[0] == "--filter" {
                    let matches = cases.filter { $0.name.contains(name) }
                    if matches.isEmpty { die("No host test cases match '\(name)'.") }
                    return matches
                }
                if arguments[0] == "--case" {
                    let available = cases + childCases
                    guard let test = available.first(where: { $0.name == name }) else {
                        die("No host test case named '\(name)'.")
                    }
                    return [test]
                }
            }
            die("Usage: runner [--list | --filter substring | --case Suite.case | --traces directory].")
        }
    }

    private static func die(_ message: String) -> Never {
        fputs(message + "\n", __stderrp)
        exit(1)
    }
}

struct ChildRun {
    let reason: Process.TerminationReason
    let status: Int32
    let errorText: String
    let timedOut: Bool

    static func run(_ arguments: [String], timeout: TimeInterval = 10,
                    executable: URL = URL(fileURLWithPath: CommandLine.arguments[0])) throws -> ChildRun {
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        child.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        child.standardError = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw posixError() }
        try child.run()
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        let deadline = (DispatchTime.now() + timeout).uptimeNanoseconds
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        var stderrOpen = true
        var timedOut = false
        // Drain as the child runs. A descendant can keep stderr open after it exits.
        while child.isRunning || stderrOpen {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline {
                timedOut = true
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                break
            }
            let interval = Int32(min(50, (deadline - now) / 1_000_000 + 1))
            var descriptor = pollfd(fd: stderrOpen ? fd : -1, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, interval)
            if ready < 0 && errno != EINTR { throw posixError() }
            if ready <= 0 { continue }
            let length = read(fd, &buffer, buffer.count)
            if length > 0 {
                bytes.append(contentsOf: buffer.prefix(length))
            } else if length == 0 {
                stderrOpen = false
            } else if errno != EINTR && errno != EAGAIN {
                throw posixError()
            }
        }
        child.waitUntilExit()
        return ChildRun(reason: child.terminationReason, status: child.terminationStatus,
                        errorText: String(decoding: bytes, as: UTF8.self), timedOut: timedOut)
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    func checkFatal(_ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try check(!errorText.contains("ThreadSanitizer:") && !errorText.contains("AddressSanitizer:"),
                  "Child reported a sanitizer error.\n\(errorText)", file: file, line: line)
        try check(!timedOut, "Child timed out.", file: file, line: line)
        try check(reason == .exit, "Child terminated by signal \(status).\n\(errorText)", file: file, line: line)
        try check(status == 1, "Child exited \(status), expected 1.\n\(errorText)", file: file, line: line)
        let prefix = "roc-native-macos: "
        let found = errorText.split(separator: "\n").contains {
            $0.hasPrefix(prefix) && $0.dropFirst(prefix.count).contains(message)
        }
        try check(found, "Missing host fatal message '\(message)' on stderr.\n\(errorText)", file: file, line: line)
    }
}
