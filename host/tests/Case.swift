import AppKit
import Synchronization

/// Why a sanitizer's build leaves a test out.
enum SanitizerSkip: String {
    case signalHandlerLongJump = "Thread Sanitizer holds a signal until the next call that it intercepts, and a loop in Roc's code makes none"
    case coroutineStackSwitch = "a sanitizer does not follow a switch of stacks"
    case reusedAddress = "Address Sanitizer holds freed memory back, so no new object gets a freed address"
    case ownSignalReport = "a sanitizer reports a signal itself, so the app's report is not there"

    /// Address Sanitizer delivers signals at once, and only it holds freed
    /// memory back.
    var isSkipped: Bool {
        #if HOST_TEST_ASAN
        self != .signalHandlerLongJump
        #elseif HOST_TEST_SANITIZED
        self != .reusedAddress
        #else
        false
        #endif
    }
}

/// Why a case has a process to itself: it changes what lasts as long as the
/// process, it ends the process, or it waits so long for AppKit that other
/// cases should run in the meantime. The runner starts these processes
/// together, and the case's body runs in the child.
struct OwnProcess {
    var environment: [String: String] = [:]
    /// A variable that the child doesn't inherit.
    var without: String?
    /// Names a variable that gives the child a new directory, which is removed
    /// after the child ends.
    var directory: String?
    /// Judges the child. Without one, the body has to pass in it.
    var judge: (@MainActor (ChildRun) throws -> Void)?
    /// So many jobs past their slice have a thread in it.
    var threads = 8

    static var own: OwnProcess { OwnProcess() }
    static func own(_ judge: @escaping @MainActor (ChildRun) throws -> Void) -> OwnProcess { OwnProcess(judge: judge) }
    static func own(threads: Int) -> OwnProcess { OwnProcess(threads: threads) }
}

@MainActor
struct Case {
    let name: String
    let process: OwnProcess?
    let sanitizerSkip: SanitizerSkip?
    let file: StaticString
    let line: UInt
    let body: @MainActor () throws -> Void

    init(_ name: String, process: OwnProcess? = nil, sanitizerSkip: SanitizerSkip? = nil,
         file: StaticString = #filePath, line: UInt = #line, _ body: @escaping @MainActor () throws -> Void) {
        self.name = name
        self.process = process
        self.sanitizerSkip = sanitizerSkip
        self.file = file
        self.line = line
        self.body = body
    }

    /// The body must stop the host with this message.
    init(_ name: String, fatalMessage: String, sanitizerSkip: SanitizerSkip? = nil,
         file: StaticString = #filePath, line: UInt = #line, _ body: @escaping @MainActor () throws -> Void) {
        self.init(name, process: .own { try $0.checkFatal(fatalMessage, file: file, line: line) },
                  sanitizerSkip: sanitizerSkip, file: file, line: line, body)
    }

    /// Judge the child that ran the body.
    func judge(_ child: Result<ChildRun, any Error>) throws {
        let ended = try child.get()
        if ended.reason == .exit, ended.status == NotOnThisMac.status { throw NotOnThisMac(why: ended.errorText.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let judge = process?.judge { try judge(ended) } else { try ended.checkPassed(file: file, line: line) }
    }
}

/// A case that must not run on this Mac throws it, and counts as not run.
struct NotOnThisMac: Error {
    /// How a child tells the runner.
    static let status: Int32 = 77
    let why: String
}

struct CheckFailure: Error {
    let message: String
    let file: StaticString
    let line: UInt
}

func check(_ condition: Bool, _ message: @autoclosure () throws -> String, file: StaticString = #filePath, line: UInt = #line) throws {
    if !condition { throw try CheckFailure(message: message(), file: file, line: line) }
}

func require<T>(_ value: T?, _ message: String, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    guard let value else { throw CheckFailure(message: message, file: file, line: line) }
    return value
}

func corpusBytes(_ name: String) throws -> [UInt8] {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("corpus")
    return Array(try Data(contentsOf: directory.appendingPathComponent(name)))
}

struct ChildRun: Sendable {
    let reason: Process.TerminationReason
    let status: Int32
    let errorText: String
    let timedOut: Bool
    let elapsed: UInt64

    /// One case for a child to run.
    struct Order: Sendable {
        let arguments: [String]
        let environment: [String: String]
        let without: String?
        let directory: String?
    }

    /// The children that run now. Each has a time limit of its own.
    static let running = Atomic<Int>(0)

    /// Tells a child that the runner started it for this case.
    static let ownOption = "--own"

    @MainActor
    static func order(_ test: Case) -> Order {
        Order(arguments: [ownOption, test.name], environment: test.process?.environment ?? [:],
              without: test.process?.without, directory: test.process?.directory)
    }

    private static func run(_ order: Order, timeout: TimeInterval) throws -> ChildRun {
        var environment = order.environment
        var made: URL?
        defer { if let made { try? FileManager.default.removeItem(at: made) } }
        if let name = order.directory {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            made = directory
            environment[name] = directory.path
        }
        return try run(order.arguments, timeout: timeout, environment: environment, without: order.without)
    }

    /// Run several children at once, as many as there are processors, and
    /// return each result in its place.
    static func runEach(_ runs: [Order], timeout: TimeInterval) -> [Result<ChildRun, any Error>] {
        let results = Mutex([Result<ChildRun, any Error>?](repeating: nil, count: runs.count))
        DispatchQueue.concurrentPerform(iterations: runs.count) { index in
            let result = Result { try run(runs[index], timeout: timeout) }
            results.withLock { $0[index] = result }
        }
        return results.withLock { $0.map { $0! } }
    }

    static func run(_ arguments: [String], timeout: TimeInterval = 10, environment: [String: String] = [:], without: String? = nil,
                    executable: URL = URL(fileURLWithPath: CommandLine.arguments[0])) throws -> ChildRun {
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        if !environment.isEmpty || without != nil {
            child.environment = ProcessInfo.processInfo.environment.filter { $0.key != without }.merging(environment) { $1 }
        }
        child.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        child.standardError = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw posixError() }
        running.add(1, ordering: .relaxed)
        defer { running.subtract(1, ordering: .relaxed) }
        try child.run()
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        let started = DispatchTime.now()
        let deadline = (started + timeout).uptimeNanoseconds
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
                        errorText: String(decoding: bytes, as: UTF8.self), timedOut: timedOut,
                        elapsed: DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds)
    }

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    func checkPassed(file: StaticString = #filePath, line: UInt = #line) throws {
        try check(!timedOut && reason == .exit && status == 0,
                  "The child \(timedOut ? "timed out" : "ended with status \(status)").\n\(errorText)", file: file, line: line)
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

/// Holds this thread until another one has done its part, and says whether it came to that.
func holdThread(until done: () -> Bool) -> Bool {
    let deadline = DispatchTime.now() + 5
    while !done() {
        guard DispatchTime.now() < deadline else { return false }
        usleep(100)
    }
    return true
}

@MainActor
enum MainLoop {
    /// Lets the main thread do what waits for it.
    static func turn() {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
    }

    static func wait(file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) throws {
        let deadline = DispatchTime.now() + 5
        // One look decides, because another thread can change what the next one finds.
        while !done() {
            try check(DispatchTime.now() < deadline, "The main run loop did not deliver what the test waits for.", file: file, line: line)
            // Run what is ready, and wait only when nothing is.
            _ = RunLoop.main.run(mode: .default, before: .distantPast)
            if done() { return }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
    }

    /// As `wait`, and takes AppKit's events as a running app does. The steps of a spec come with them.
    static func takeEvents(file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) throws {
        let deadline = DispatchTime.now() + 5
        while !done() {
            try check(DispatchTime.now() < deadline, "AppKit's events did not bring what the test waits for.", file: file, line: line)
            if let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            } else {
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001))
            }
        }
    }
}

/// What a random walk has done. The walk names what it must reach, so that a
/// short one can't leave an action or a refusal out.
struct Coverage {
    private(set) var reached: Set<String> = []
    mutating func reach(_ step: String) { reached.insert(step) }

    func requireAll(_ steps: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        let missing = Set(steps).subtracting(reached).sorted()
        try check(missing.isEmpty, "The walk never reached \(missing.joined(separator: ", ")).", file: file, line: line)
    }
}

/// One batch for `Host.apply`: its version and then each command.
func commandBatch(_ commands: [UInt8]...) -> [UInt8] {
    commands.reduce(into: [0]) { $0 += $1 }
}
