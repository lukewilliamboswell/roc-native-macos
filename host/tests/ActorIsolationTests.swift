import Foundation
@testable import HostTestSupport

@MainActor
enum ActorIsolationTests {
    private static let ready = "Calling the Objective-C thunk off main"

    static let cases: [Case] = [
        Case("ActorIsolationTests.objectiveCEntryTrapsOffMain") {
            let child = try ChildRun.run(["--case", childCase.name])
            try check(!child.timedOut, "The isolation probe timed out.")
            try check(child.errorText.contains(ready), "The probe did not reach the background call.\n\(child.errorText)")
            try check(child.reason == .uncaughtSignal && (child.status == SIGTRAP || child.status == SIGILL),
                      "Expected a main-actor executor trap, got \(child.reason) \(child.status).\n\(child.errorText)")
        },
    ]

    static let childCase = Case("ActorIsolationTests.offMainProbe") {
        let probe = Probe()
        let selector = #selector(Probe.enter)
        // Exercise the same Objective-C thunk on main before taking the
        // background path. Objective-C dispatch carries no actor annotation.
        _ = probe.perform(selector)
        let returned = DispatchSemaphore(value: 0)
        let message = ready
        Thread.detachNewThread {
            if !Thread.isMainThread { fputs(message + "\n", __stderrp) }
            _ = probe.perform(selector)
            returned.signal()
        }
        try check(returned.wait(timeout: .now() + 5) == .success, "The wrong-executor call did not return or trap.")
        throw CheckFailure(message: "The wrong-executor call returned.", file: #filePath, line: #line)
    }

    @MainActor
    private final class Probe: NSObject {
        @objc func enter() {}
    }
}
