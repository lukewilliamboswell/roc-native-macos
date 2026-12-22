import Foundation

/// Why a sanitizer's build leaves a test out.
enum SanitizerSkip: String {
    case signalHandlerLongJump = "Thread Sanitizer holds a signal until the next call that it intercepts, and a loop in Roc's code makes none"
    case coroutineStackSwitch = "a sanitizer does not follow a switch of stacks"
    case reusedAddress = "Address Sanitizer holds freed memory back, so no new object gets a freed address"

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

@MainActor
struct Case {
    let name: String
    let fatalMessage: String?
    let sanitizerSkip: SanitizerSkip?
    let instantSheets: Bool
    let file: StaticString
    let line: UInt
    let body: @MainActor () throws -> Void

    init(_ name: String, fatalMessage: String? = nil, sanitizerSkip: SanitizerSkip? = nil,
         instantSheets: Bool = false,
         file: StaticString = #filePath, line: UInt = #line, _ body: @escaping @MainActor () throws -> Void) {
        self.name = name
        self.fatalMessage = fatalMessage
        self.sanitizerSkip = sanitizerSkip
        self.instantSheets = instantSheets
        self.file = file
        self.line = line
        self.body = body
    }

    func run(inProcess: Bool) throws {
        if !inProcess, let fatalMessage {
            try ChildRun.run(["--case", name]).checkFatal(fatalMessage, file: file, line: line)
        } else {
            try instantSheets ? Self.withInstantSheets(body) : body()
        }
    }

    /// Run `body` while AppKit opens and closes sheets without sliding them.
    /// Process arguments override every other default and are never saved.
    private static func withInstantSheets(_ body: @MainActor () throws -> Void) throws {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        func set(_ values: [String: Any]) {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
        }
        set(arguments.merging(["NSWindowResizeTime": 0.001]) { $1 })
        defer { set(arguments) }
        try body()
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

@MainActor
enum MainLoop {
    static func wait(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        try check(done(), "The main run loop did not deliver what the test waits for.")
    }
}

/// One batch for `Host.apply`: its version and then each command.
func commandBatch(_ commands: [UInt8]...) -> [UInt8] {
    commands.reduce(into: [0]) { $0 += $1 }
}
