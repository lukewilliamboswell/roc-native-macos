@testable import HostAudio
@testable import HostCore
import Foundation
@testable import HostTestSupport
@testable import RocHost

/// A clean exit ends the process, so each case runs in a child, which writes
/// its output to a file that the parent reads.
@MainActor
enum SpecExitTests {
    private static func output(of name: String, from process: pid_t) -> String {
        NSTemporaryDirectory() + "spec-exit-\(name)-\(process)"
    }

    /// Drive a spec to its exit, and judge what it wrote to standard output.
    private static func exits(_ name: String, _ steps: String, status: Int32 = 0,
                              by exit: @escaping @MainActor (Host) throws -> Void = { $0.cleanSpecExit() },
                              _ judge: @escaping @MainActor ([String]) throws -> Void) -> Case {
        Case("SpecExitTests.\(name)", process: .own { child in
            let path = output(of: name, from: getpid())
            defer { try? FileManager.default.removeItem(atPath: path) }
            try check(!child.timedOut && child.reason == .exit && child.status == status, "The child ended with status \(child.status).\n\(child.errorText)")
            try judge(String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init))
        }) {
            guard freopen(output(of: name, from: getppid()), "w", stdout) != nil else { fatal("could not redirect standard output") }
            let host = HostSplitTests.makeHost()
            host.drive(SpecSteps(steps))
            try exit(host)
        }
    }

    /// The audio queue still has a call to end when the spec does. The call ends
    /// only once the exit waits for it.
    private static func ending(_ name: String, _ step: String, status: Int32) -> Case {
        exits(name + "WaitsForACall", "roc-spec 1\n" + step, status: status, by: { host in
            GraphStart.run {
                while InFlight.current.callWaits == 0 { Thread.sleep(forTimeInterval: 0.001) }
                print("stopped")
            }
            try host.run(spec: require(host.specSteps, "Missing steps."))
            try MainLoop.takeEvents { false }
        }) { lines in
            try check(lines.count > 1 && lines.last == "stopped", "The process ended before the call: \(lines).")
        }
    }

    static let cases: [Case] = [
        // What a signal in the second step would leave.
        Case("SpecExitTests.aStepIsWrittenBeforeTheNextEnds", process: .own) {
            let path = output(of: "steps", from: getpid())
            defer { try? FileManager.default.removeItem(atPath: path) }
            guard freopen(path, "w", stdout) != nil else { fatal("could not redirect standard output") }
            let host = HostSplitTests.makeHost()
            let steps = SpecSteps("roc-spec 1\n1\ttree\n2\twait\t100000\n")
            host.drive(steps)
            host.run(spec: steps)
            try MainLoop.takeEvents { (try? String(contentsOfFile: path, encoding: .utf8))?.contains("@1 obs") == true }
        },
        exits("reportsTotalsAfterTheExit", "roc-spec 1\n1\texpect-exit\n2\tmetrics\n") { lines in
            try check(Array(lines.prefix(3)) == ["@1 obs", "|clean-exit", "@2 obs"] && lines.last == "@done",
                      "The exit or the totals after it were lost: \(lines).")
            try check(lines.contains { $0.hasPrefix("|heap allocations ") } && lines.contains { $0.hasPrefix("|work ") },
                      "The totals had no counts: \(lines).")
        },
        // Its wait at the first request to quit came before this store began.
        exits("theLastStoreEndsBeforeTheProcess", "roc-spec 1\n1\texpect-exit\n", by: { host in
            let files = InFlight()
            host.quitWait = QuitWait(for: files, ask: nil)
            let store = files.begin(.storedByJob(saves: false))
            host.cleanSpecExit()
            host.emit("stored")
            files.end(store)
            try MainLoop.wait { false }
        }) { lines in
            try check(Array(lines.prefix(3)) == ["stored", "@1 obs", "|clean-exit"], "The process ended before its last store: \(lines).")
        },
        exits("aStoreThatNeverEndsIsNamed", "roc-spec 1\n1\texpect-exit\n", status: 1, by: { host in
            let files = InFlight()
            host.quitWait = QuitWait(for: files, ask: nil)
            _ = files.begin(.saved("a.csv"))
            host.cleanSpecExit(limit: .milliseconds(10))
            try MainLoop.wait { false }
        }) { lines in
            try check(lines.last?.hasPrefix("@1 fail the app did not end in time: ") == true && lines.last?.contains("“a.csv” is still being saved.") == true,
                      "A quit that never ends did not say why: \(lines).")
        },
        ending("aSpecThatPasses", "1\ttree\n", status: 0),
        ending("aSpecThatFails", "1\trender\t10\n", status: 1),
        exits("reportsNoExitBeforeOtherSteps", "roc-spec 1\n1\texpect-exit\n2\ttree\n") { lines in
            try check(lines.isEmpty, "An exit with steps left passed: \(lines).")
        },
    ]
}
