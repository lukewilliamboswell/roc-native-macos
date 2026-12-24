import AppKit
import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost

@MainActor
enum RunnerTests {
    static let cases: [Case] = [
        Case("RunnerTests.engineStubIsBounded") {
            var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 4097)
            try check(roc_test_engine_calls(&calls, calls.count) == 0, "The call log was not empty.")
            var results = EngineStubResults()
            results.version = 28
            roc_test_engine_set_results(results)
            try check(Roc.versionForHost() == 28, "The stub did not return the configured result.")
            for _ in 1..<calls.count { _ = Roc.keysForHost() }
            let count = calls.count
            try check(roc_test_engine_calls(&calls, count) == 4096, "The call log did not stop at 4,096 entries.")
            try check(calls.first == ROC_TEST_VERSION && calls[4095] == ROC_TEST_KEYS && calls[4096] == ROC_TEST_ASK,
                      "The call log did not retain the first 4,096 calls in order.")
        },
        Case("RunnerTests.engineStubResetsBetweenCases") {
            var call = ROC_TEST_ASK
            try check(roc_test_engine_calls(&call, 1) == 0, "The preceding case's calls leaked into this case.")
            try check(Roc.versionForHost() == 0, "The preceding case's return configuration still applies.")
        },
        // The Mac that runs the tests is somebody's.
        Case("RunnerTests.whatTheCasesStoreIsTemporary") {
            let storage = Settings.current.storage, key = "RunnerTests.\(UUID())"
            let places = [try RunFolder.current.path(), StoredFiles.directory(for: storage).path, RememberedFiles.directory(for: storage).path, AppDatabases.directory(for: storage)]
            try check(places.allSatisfy { $0.hasPrefix(FileManager.default.temporaryDirectory.path) }, "The cases store files in \(places).")
            LocalStorage.current.set(key, "a")
            defer { LocalStorage.current.remove(key) }
            try check(LocalStorage.current.get(key) == "a" && UserDefaults.standard.string(forKey: key) == nil, "The cases store settings as an app does.")
        },
        Case("RunnerTests.clockRunsAgainInTheNextCase") {
            zl_hold(1)
            let held = zl_clock()
            usleep(2_000)
            try check(zl_clock() == held, "The clock was not held.")
            Runner.forgetLastCase()
            let before = zl_clock()
            usleep(2_000)
            try check(zl_clock() > before, "The clock is still held in the next case.")
        },
        Case("RunnerTests.onlyIdleTimeIsWaiting", process: .own) {
            let limit = CaseLimit()
            limit.start("The wait")
            defer { limit.stop() }
            for _ in 0..<200 where limit.waited == 0 { usleep(20_000) }
            try check(limit.waited > 0, "Nobody saw the case wait.")
            limit.start("The work")
            let started = HostClock.now()
            while HostClock.elapsed(from: started, to: HostClock.now()) < 200_000_000 {}
            try check(limit.waited == 0, "Work counted as waiting for \(limit.waited) ns.")
        },
        Case("RunnerTests.slowCasesFail") {
            try check(CaseCost.problem(instructions: 10_000_000_000, processor: 9, waited: 4) == nil, "A case at its limits failed.")
            let busy = CaseCost.problem(instructions: 11_200_000_000, processor: 1, waited: 9)
            try check(busy?.hasPrefix("retired 11.2 billion instructions, and the limit is 10 billion.") == true, "\(busy ?? "Passed.")")
            // A child that computed for 1.5 s is over the limit by itself.
            try check(CaseCost.problem(instructions: CaseCost.total(own: 0, children: 1_500_000_000), processor: 1.5, waited: 0) != nil, "The work of a child does not count.")
            // Where nobody counts instructions, processor time has a limit of its own.
            let uncounted = CaseCost.problem(instructions: nil, processor: 3.2, waited: 0)
            try check(uncounted?.hasPrefix("used 3.2 s of processor time, and the limit is 3 s.") == true, "\(uncounted ?? "Passed.")")
            let waiting = CaseCost.problem(instructions: nil, processor: 3, waited: 5.5)
            try check(waiting?.hasPrefix("waited 5.5 s with nothing to run, and the limit is 4 s.") == true, "\(waiting ?? "Passed.")")
        },
    ]

    // The full suite checks its own subprocess handling before returning its status.
    static let selfChecks: [Case] = [
        Case("RunnerTests.failingCheckReportsLocation", process: .own) {
            let result = try ChildRun.run(["--case", "RunnerTests.failingCheckFixture"])
            try check(result.reason == .exit && result.status == 1, "A failing check did not exit with status 1.")
            let location = "RunnerTests.swift:\(failureLine): RunnerTests.failingCheckFixture:"
            try check(result.errorText.contains(location) && result.errorText.contains("Intentional failed check."),
                      "A failing check omitted its file, line or message.\n\(result.errorText)")
        },
        Case("RunnerTests.unmatchedFilterFails", process: .own) {
            let result = try ChildRun.run(["--filter", "no-such-host-test"])
            try check(result.reason == .exit && result.status == 1 && !result.timedOut, "An unmatched filter did not exit with status 1.")
            try check(result.errorText == "No host test cases match 'no-such-host-test'.\n", "An unmatched filter omitted its diagnostic.")
        },
        Case("RunnerTests.filtersChooseSelfChecks", process: .own) {
            let name = "RunnerTests.unmatchedFilterFails"
            let direct = try ChildRun.run(["--case", name])
            try check(direct.reason == .exit && direct.status == 1 &&
                      direct.errorText.contains("No host test case named"), "A direct case selected a subprocess self-check.")
            let filtered = try ChildRun.run(["--filter", name])
            try check(filtered.reason == .exit && filtered.status == 0, "A filter left out a self-check.\n\(filtered.errorText)")
        },
        Case("RunnerTests.rejectsExitZeroAsFatal", process: .own) {
            try rejectsFatal(exitZeroFixture, diagnostic: "Child exited 0")
        },
        Case("RunnerTests.rejectsSignalAsFatal", process: .own) {
            try rejectsFatal(signalFixture, diagnostic: "Child terminated by signal")
        },
        Case("RunnerTests.requiresHostFatalSentence", process: .own) {
            try rejectsFatal(noPrefixFixture, diagnostic: "Missing host fatal message")
            try rejectsFatal(wrongMessageFixture, diagnostic: "Missing host fatal message")
        },
        Case("RunnerTests.rejectsSanitizerReportAsFatal", process: .own) {
            for fixture in sanitizerFixtures {
                try rejectsFatal(fixture, diagnostic: "Child reported a sanitizer error")
            }
        },
        Case("RunnerTests.casesSkipTheirSanitizers", process: .own) {
            for fixture in skipFixtures {
                let result = try ChildRun.run(["--case", fixture.name])
                try check(result.reason == .exit && result.status == 0 && !result.timedOut,
                          "Unexpected disposition for \(fixture.name).\n\(result.errorText)")
                let skipped = fixture.sanitizerSkip?.isSkipped == true
                try check(result.errorText == (skipped ? "" : "Ran skip fixture.\n"),
                          skipped ? "Ran \(fixture.name) in this runner." : "Skipped \(fixture.name) in this runner.")
            }
        },
        Case("RunnerTests.killsTimedOutChild", process: .own) {
            let result = try ChildRun.run(["--case", "RunnerTests.timeoutFixture"], timeout: 0.1)
            try check(result.timedOut && result.reason == .uncaughtSignal && result.status == SIGKILL,
                      "A timed-out child was not killed.")
        },
        Case("RunnerTests.endsStuckCase", process: .own) {
            let result = try ChildRun.run(["--case", "RunnerTests.stuckFixture"], timeout: 60)
            try check(!result.timedOut && result.reason == .exit && result.status == 1,
                      "A stuck case did not end the runner with status 1.\n\(result.errorText)")
            try check(result.errorText.contains("FAIL RunnerTests.stuckFixture inner: did not end within 0.2 seconds"),
                      "The runner did not name the stuck case.\n\(result.errorText)")
            try check(result.errorText.contains("Call graph:") && result.errorText.contains(sampledFrame),
                      "The runner did not show where the case was stuck.\n\(result.errorText)")
        },
        Case("RunnerTests.endsPressWithoutRelease", process: .own) {
            let result = try ChildRun.run(["--case", "RunnerTests.pressFixture"])
            try check(!result.timedOut && result.reason == .exit && result.status == 1,
                      "A press without a release did not fail its case.\n\(result.errorText)")
            try check(result.errorText.contains("RunnerTests.pressFixture sent a press without its release"),
                      "The runner did not say what the case left out.\n\(result.errorText)")
        },
        Case("RunnerTests.pressesDoNotAddUp") {
            let limit = PressLimit(seconds: 0.15)
            defer { limit.stop() }
            let following = CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString)
            for _ in 0..<4 { CFRunLoopRunInMode(following, 0.08, false) }
            try check(limit.problem == nil, "Four short presses in a row counted as one without a release.")
        },
        Case("RunnerTests.boundsInheritedStderrDrain", process: .own) {
            let started = DispatchTime.now().uptimeNanoseconds
            let result = try ChildRun.run(
                ["-c", "/bin/sleep 4 & printf 'stderr inherited\n' >&2; exit 0"],
                timeout: 0.3, executable: URL(fileURLWithPath: "/bin/sh")
            )
            let elapsed = DispatchTime.now().uptimeNanoseconds - started
            try check(elapsed < 2_000_000_000, "A descendant kept the stderr reader open past the deadline.")
            try check(result.timedOut && result.reason == .exit && result.status == 0,
                      "Expected stderr to remain open after the child exited.")
            try check(result.errorText == "stderr inherited\n", "Lost stderr captured before the deadline.")
        },
    ]

    // These fixtures are only selected by --case.
    static let childCases: [Case] = [
        Case("RunnerTests.failingCheckFixture", failCheck),
        exitZeroFixture, signalFixture, noPrefixFixture, wrongMessageFixture,
        Case("RunnerTests.timeoutFixture") { sleep(60) },
        Case("RunnerTests.pressFixture") {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let button = NSButton(title: "Press", target: nil, action: nil)
            button.frame = NSRect(x: 0, y: 0, width: 100, height: 40)
            window.contentView?.addSubview(button)
            button.mouseDown(with: try require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 50, y: 20), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1), "Could not make a press."))
        },
        Case("RunnerTests.stuckFixture") {
            let limit = CaseLimit(seconds: 0.2, sampling: try sampledProcess())
            limit.start("RunnerTests.endedFixture")
            limit.stop()
            limit.start("RunnerTests.stuckFixture inner")
            waitForever()
        },
    ] + sanitizerFixtures + skipFixtures

    private static let expectedFatalMessage = "intentional fatal fixture"
    private static let sanitizerFixtures: [Case] = ["Thread", "Address"].map { name in
        Case("RunnerTests.\(name)SanitizerFixture", fatalMessage: expectedFatalMessage) {
            fputs("WARNING: \(name)Sanitizer: intentional runner self-check\n", stderr)
            fatal(expectedFatalMessage)
        }
    }

    private static let skipFixtures: [Case] = [
        Case("RunnerTests.signalUnwindFixture", sanitizerSkip: .signalHandlerLongJump) {
            fputs("Ran skip fixture.\n", stderr)
        },
        Case("RunnerTests.coroutineUnwindFixture", sanitizerSkip: .coroutineStackSwitch) {
            fputs("Ran skip fixture.\n", stderr)
        },
        Case("RunnerTests.addressFixture", sanitizerSkip: .reusedAddress) {
            fputs("Ran skip fixture.\n", stderr)
        },
    ]

    private static let exitZeroFixture = Case("RunnerTests.exitZeroFixture", fatalMessage: expectedFatalMessage) {
        fputs("roc-native-macos: \(expectedFatalMessage)\n", stderr)
        exit(0)
    }
    private static let signalFixture = Case("RunnerTests.signalFixture", fatalMessage: expectedFatalMessage) {
        fputs("roc-native-macos: \(expectedFatalMessage)\n", stderr)
        kill(getpid(), SIGKILL)
    }
    private static let noPrefixFixture = Case("RunnerTests.noPrefixFixture", fatalMessage: expectedFatalMessage) {
        fputs(expectedFatalMessage + "\n", stderr)
        exit(1)
    }
    private static let wrongMessageFixture = Case("RunnerTests.wrongMessageFixture", fatalMessage: expectedFatalMessage) {
        fatal("a different error")
    }

    @inline(never)
    private static func waitForever() {
        while getpid() != 0 { pause() }
    }

    // Reading the symbols of a new runner takes seconds. Only the sanitizers'
    // builds, which `--bench` runs, do so. The plain build samples a small program.
    #if HOST_TEST_SANITIZED
    private static let sampledFrame = "waitForever"
    private static func sampledProcess() throws -> pid_t { getpid() }
    #else
    private static let sampledFrame = "(in sleep)"
    private static func sampledProcess() throws -> pid_t {
        let sleeping = Process()
        sleeping.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeping.arguments = ["5"]
        sleeping.standardOutput = FileHandle.nullDevice
        sleeping.standardError = FileHandle.nullDevice
        try sleeping.run()
        return sleeping.processIdentifier
    }
    #endif

    private static let failureLine = #line + 2
    private static func failCheck() throws {
        try check(false, "Intentional failed check.")
    }

    private static func rejectsFatal(_ test: Case, diagnostic: String) throws {
        do {
            try test.judge(ChildRun.runEach([ChildRun.order(test)], timeout: 10)[0])
        } catch let error as CheckFailure {
            try check(error.message.contains(diagnostic), "Rejected the child for the wrong reason.\n\(error.message)")
            return
        }
        try check(false, "Accepted \(test.name) as a host fatal error.")
    }
}
