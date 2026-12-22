import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@main
@MainActor
enum Runner {
    private static let selfChecks: [Case] = RunnerTests.selfChecks
    private static let childCases: [Case] = RunnerTests.childCases + [ActorIsolationTests.childCase]
        + WorkerRecordingTests.childCases + EffectSpanTests.childCases + MenusTests.childCases + PopoverModelTests.childCases
        + ColorWellTests.childCases

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        installFatalHandler()
        Settings.start(observing: arguments != RocListTests.releaseArguments, allowsAlerts: false)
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
        let limit = CaseLimit()
        for test in select(cases, arguments) {
            let started = DispatchTime.now().uptimeNanoseconds
            defer { spent[test.name.prefix { $0 != "." }, default: 0] += DispatchTime.now().uptimeNanoseconds - started }
            if let reason = test.unsafeUnwind, reason.isSkipped {
                print("SKIP \(test.name): \(reason.rawValue)")
                continue
            }
            roc_test_engine_reset()
            limit.start(test.name)
            defer { limit.stop() }
            do {
                // No run loop empties a pool here, and AppKit's work grows
                // with the windows that an earlier case left alive.
                try autoreleasepool { try test.run(inProcess: arguments.first == "--case") }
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

/// Foundation has a class of this name too.
typealias Host = RocHost.Host
