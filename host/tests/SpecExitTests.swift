@testable import HostCore
import Foundation
@testable import HostTestSupport
@testable import RocHost

/// A clean exit ends the process, so each case runs in a child, which writes
/// its output to a file that the parent reads.
@MainActor
enum SpecExitTests {
    private static func output(of steps: String, case name: String) throws -> [String] {
        let arguments = ["--case", "SpecExitTests.\(name)"]
        let inChild = CommandLine.arguments.dropFirst().elementsEqual(arguments)
        let path = NSTemporaryDirectory() + "spec-exit-\(name)-\(inChild ? getppid() : getpid())"
        if inChild {
            guard freopen(path, "w", stdout) != nil else { fatal("could not redirect standard output") }
            let host = HostSplitTests.makeHost()
            host.drive(SpecSteps(steps))
            host.cleanSpecExit()
        }
        defer { try? FileManager.default.removeItem(atPath: path) }
        let child = try ChildRun.run(arguments, timeout: 25)
        try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
        return try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    static let cases: [Case] = [
        Case("SpecExitTests.reportsTotalsAfterTheExit") {
            let lines = try output(of: "roc-spec 1\n1\texpect-exit\n2\tmetrics\n", case: "reportsTotalsAfterTheExit")
            try check(Array(lines.prefix(3)) == ["@1 obs", "|clean-exit", "@2 obs"] && lines.last == "@done",
                      "The exit or the totals after it were lost: \(lines).")
            try check(lines.contains { $0.hasPrefix("|heap allocations ") } && lines.contains { $0.hasPrefix("|work ") },
                      "The totals had no counts: \(lines).")
        },
        Case("SpecExitTests.reportsNoExitBeforeOtherSteps") {
            let lines = try output(of: "roc-spec 1\n1\texpect-exit\n2\ttree\n", case: "reportsNoExitBeforeOtherSteps")
            try check(lines.isEmpty, "An exit with steps left passed: \(lines).")
        },
    ]
}
