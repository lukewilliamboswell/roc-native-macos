import AppKit
import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import HostWorkers
@testable import RocHost

@main
@MainActor
enum Runner {
    private static let selfChecks: [Case] = RunnerTests.selfChecks
    private static let childCases: [Case] = RunnerTests.childCases

    /// These run as an app does that nobody records and no spec drives.
    private static let uncounted = [RocListTests.releaseCase, FileServiceTests.uncountedCase]

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        installFatalHandler()
        #if !HOST_TEST_SANITIZED
        // A case that crashes says where, as an app does. A sanitizer has its own report.
        crash_report_signals()
        #endif
        // Whole lines, because several processes write to one place.
        setvbuf(__stdoutp, nil, _IOLBF, 0)
        Settings.start(observing: !isChild(arguments) || !uncounted.contains(arguments.last!), attended: false)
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
        // All pools of a process share its threads, so the first one mustn't choose how many.
        if arguments.first == Share.option {
            WorkerRuntime.start(limit: 8)
            let passed = run(Share(arguments), of: cases)
            end(passed)
        }
        let selected = select(cases, arguments)
        if isChild(arguments) {
            WorkerRuntime.start(limit: selected[0].process?.threads ?? 8)
            let passed = run(selected[0], limit: CaseLimit(), judged: arguments[0] == ChildRun.ownOption) != nil
            end(passed)
        }
        exit(supervise(selected, arguments) ? 0 : 1)
    }

    /// Remove what the cases have stored. A run that no person uses has it in its
    /// temporary folder.
    private static func end(_ passed: Bool) -> Never {
        Clipboard.current.discard()
        StoredFiles.current.removeTemporary()
        RememberedFiles.current.records.removeTemporary()
        TemporaryPath.removeFolders()
        exit(passed ? 0 : 1)
    }

    /// Run the cases with a process of their own beside a few processes that
    /// share the others.
    private static func supervise(_ cases: [Case], _ arguments: [String]) -> Bool {
        let own = cases.filter(isAlone), shared = cases.filter { !isAlone($0) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("host-tests-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var passed = true
        var times: [(name: String, elapsed: UInt64)] = []
        let started = HostClock.now()
        if CaseCost.retired() == nil { print("NOTE This Mac does not count instructions, so a case may use \(Int(CaseCost.processorLimit)) s of processor time.") }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let filter = arguments.count == 2 ? arguments[1] : ""
            let shares = try Share.all(for: shared, filter: filter, in: directory).map { ($0, try $0.start()) }
            // Longer than one case may run, so that a stuck child ends itself and names its case.
            let ends = ChildRun.runEach(own.map(ChildRun.order), timeout: CaseLimit.seconds + 60)
            print("TIME \(own.count) cases with a process each: \(HostClock.elapsed(from: started, to: HostClock.now()) / 1_000_000) ms")
            for (test, end) in zip(own, ends) {
                do {
                    try test.judge(end)
                    print("PASS \(test.name)")
                } catch let error as NotOnThisMac {
                    print("SKIP \(test.name): not run on this Mac, because \(error.why)")
                } catch {
                    report(error, test)
                    passed = false
                }
                if let child = try? end.get() { times.append((test.name, child.elapsed)) }
            }
            for (share, process) in shares {
                process.waitUntilExit()
                let ended = try share.records()
                print("TIME \(ended.count) cases in one process: \(ended.reduce(0) { $0 + $1.elapsed } / 1_000_000) ms")
                times += ended
                if process.terminationReason != .exit || process.terminationStatus != 0 { passed = false }
                let expected = share.cases(of: shared)
                if ended.count < expected.count {
                    fputs("FAIL \(expected[ended.count].name): its process ended with \(process.terminationReason == .exit ? "status" : "signal") \(process.terminationStatus), and \(expected.count - ended.count - 1) cases after it did not run.\n", __stderrp)
                    passed = false
                }
            }
        } catch {
            die("Could not run the host tests: \(error)")
        }
        if arguments.isEmpty { reportSlowest(times) }
        printSlowest(times)
        return passed
    }

    private static func isAlone(_ test: Case) -> Bool {
        test.process != nil && test.sanitizerSkip?.isSkipped != true
    }

    private static func run(_ share: Share, of cases: [Case]) -> Bool {
        // The app has a class of its own for this too. The first case that made a
        // window would choose AppKit's for all cases of the process.
        _ = KeyWindowApplication.shared
        let limit = CaseLimit()
        limit.start("The text services of AppKit, before the first case,")
        startTextServices()
        limit.stop()
        var passed = true
        for test in share.cases(of: select(cases, share.selection).filter { !isAlone($0) }) {
            let elapsed = run(test, limit: limit, judged: true)
            if elapsed == nil { passed = false }
            share.record(test.name, elapsed ?? 0)
        }
        return passed
    }

    /// AppKit loads what serves its text views when a process first lays one
    /// out and types in it. The case that comes first would be charged for it.
    private static func startTextServices() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        window.contentView?.addSubview(editor)
        editor.insertText("a", replacementRange: NSRange(location: 0, length: 0))
        editor.layoutSubtreeIfNeeded()
        window.close()
    }

    /// What a case can leave behind in the process, set back before the next one.
    static func forgetLastCase() {
        roc_test_engine_reset()
        // A spec holds the clock of all worker jobs for as long as its app runs.
        zl_hold(0)
        // And it gives jobs a clock and a seed, and takes their network, all of which an app keeps.
        JobTimes.giveNothing()
        // An event that the last case posted and nothing took would reach this one.
        NSApp?.discardEvents(matching: .any, before: nil)
    }

    /// The time that the body took, or nil when the case failed.
    private static func run(_ test: Case, limit: CaseLimit, judged: Bool) -> UInt64? {
        if let reason = test.sanitizerSkip, reason.isSkipped {
            print("SKIP \(test.name): \(reason.rawValue)")
            return 0
        }
        forgetLastCase()
        limit.start(test.name)
        defer { limit.stop() }
        let press = PressLimit()
        defer { press.stop() }
        let cost = CaseCost()
        do {
            // No run loop empties a pool here.
            let first = InFlight.current.next
            try autoreleasepool { try test.body() }
            // The main thread hears later how these ended. A quit in the next case would wait for them.
            let left = { InFlight.current.active(in: first..<InFlight.current.next).map(\.item) }
            do { try MainLoop.wait { left().isEmpty } } catch { throw CheckFailure(message: "The case left \(left()) in flight.", file: test.file, line: test.line) }
        } catch let error as NotOnThisMac where test.process != nil {
            fputs("\(error.why)\n", __stderrp)
            exit(NotOnThisMac.status)
        } catch {
            if press.problem == nil {
                report(error, test)
                return nil
            }
        }
        let elapsed = cost.elapsed
        if let problem = press.problem {
            fputs("FAIL \(test.file):\(test.line): \(test.name) \(problem)\n", __stderrp)
            return nil
        }
        #if !HOST_TEST_SANITIZED
        if judged, let problem = cost.problem(waited: HostClock.seconds(limit.waited)) {
            fputs("FAIL \(test.file):\(test.line): \(test.name) \(problem)\n", __stderrp)
            return nil
        }
        #endif
        print("PASS \(test.name)")
        return elapsed
    }

    private static func report(_ error: any Error, _ test: Case) {
        if let error = error as? CheckFailure {
            fputs("FAIL \(error.file):\(error.line): \(test.name): \(error.message)\n", __stderrp)
        } else {
            fputs("FAIL \(test.file):\(test.line): \(test.name): \(error)\n", __stderrp)
        }
    }

    private static func isChild(_ arguments: [String]) -> Bool {
        arguments.first == "--case" || arguments.first == ChildRun.ownOption
    }

    private static func printSlowest(_ times: [(name: String, elapsed: UInt64)]) {
        for time in times.sorted(by: { ($0.elapsed, $1.name) > ($1.elapsed, $0.name) }).prefix(10) {
            print("TIME \(time.name): \(time.elapsed / 1_000_000) ms")
        }
    }

    /// Leave the slowest suites beside the runner for the gate's summary.
    private static func reportSlowest(_ times: [(name: String, elapsed: UInt64)]) {
        let spent = Dictionary(times.map { ($0.name.prefix { $0 != "." }, $0.elapsed) }, uniquingKeysWith: +)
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
                    let matches = (cases + selfChecks).filter { $0.name.contains(name) }.sorted { $0.name < $1.name }
                    if matches.isEmpty { die("No host test cases match '\(name)'.") }
                    return matches
                }
                if isChild(arguments) {
                    let available = arguments[0] == "--case" ? cases + childCases : cases + childCases + selfChecks
                    guard let test = available.first(where: { $0.name == name }) else {
                        die("No host test case named '\(name)'.")
                    }
                    return [test]
                }
            }
            die("Usage: runner [--list | --filter substring | --case Suite.case | --traces directory].")
        }
    }

    fileprivate static func die(_ message: String) -> Never {
        fputs(message + "\n", __stderrp)
        exit(1)
    }
}

/// Foundation has a class of this name too.
typealias Host = RocHost.Host

/// One of the processes that divide the cases that need none of their own.
/// Each takes every `count`th case, so that the work comes out even.
@MainActor
private struct Share {
    static let option = "--share"
    private static let most = 4

    private let index: Int
    private let count: Int
    private let filter: String
    private let file: URL

    static func all(for cases: [Case], filter: String, in directory: URL) -> [Share] {
        let count = min(most, cases.count)
        return (0..<count).map { Share(index: $0, count: count, filter: filter, file: directory.appendingPathComponent("\($0)")) }
    }

    private init(index: Int, count: Int, filter: String, file: URL) {
        (self.index, self.count, self.filter, self.file) = (index, count, filter, file)
    }

    init(_ arguments: [String]) {
        guard arguments.count == 5, let index = Int(arguments[1]), let count = Int(arguments[2]) else {
            Runner.die("A share needs its number, the number of shares, a filter and a file.")
        }
        self.init(index: index, count: count, filter: arguments[3], file: URL(fileURLWithPath: arguments[4]))
    }

    var selection: [String] { filter.isEmpty ? [] : ["--filter", filter] }

    func cases(of shared: [Case]) -> [Case] {
        stride(from: index, to: shared.count, by: count).map { shared[$0] }
    }

    func start() throws -> Process {
        try Data().write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [Self.option, String(index), String(count), filter, file.path]
        try process.run()
        return process
    }

    /// Tell the runner that a case ended, which it can't see when a later one crashes.
    func record(_ name: String, _ elapsed: UInt64) {
        do {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("\(elapsed)\t\(name)\n".utf8))
            try handle.close()
        } catch {
            Runner.die("Could not record \(name): \(error)")
        }
    }

    func records() throws -> [(name: String, elapsed: UInt64)] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 1)
            return UInt64(fields[0]).map { (String(fields[1]), $0) }
        }
    }
}
