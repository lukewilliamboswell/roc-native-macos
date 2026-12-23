import Foundation

/// Return off-thread work to the main actor. Ordered callbacks use
/// MainActorFIFO, which also schedules its drains here.
package enum MainActorHop {
    // AppKit runs a held termination in modalPanel mode. A main-queue
    // task alone cannot drive its close, sheet and file callbacks.
    private static let modalPanel = "NSModalPanelRunLoopMode"

    package static func post(_ body: @escaping @MainActor @Sendable () -> Void) {
        RunLoop.main.perform(inModes: [.common, RunLoop.Mode(modalPanel)]) {
            MainActor.assumeIsolated { body() }
        }
    }

    private static let clock = DispatchQueue(label: "roc-native-macos.later")

    /// As `post`, once this many seconds have passed.
    package static func post(after seconds: Double, _ body: @escaping @MainActor @Sendable () -> Void) {
        clock.asyncAfter(deadline: .now() + seconds) { post(body) }
    }

    /// Run `body` when the main run loop reaches a message sent now. The loop
    /// serves one message in each turn and gives every port its share, so of
    /// all that `nextPass` runs, at most one call goes before waiting input.
    @MainActor package static func nextPass(_ body: @escaping @MainActor () -> Void) {
        waiting.append(body)
        if waiting.count == 1 { passes.send() }
    }

    @MainActor private static var waiting: [@MainActor () -> Void] = []
    @MainActor private static let passes = PassPort()

    @MainActor private final class PassPort: NSObject, NSMachPortDelegate {
        private let port = NSMachPort()

        override init() {
            super.init()
            port.setDelegate(self)
            for mode in [RunLoop.Mode.common, RunLoop.Mode(modalPanel)] { RunLoop.main.add(port, forMode: mode) }
        }

        func send() {
            guard port.send(before: Date(timeIntervalSince1970: 0), components: nil, from: nil, reserved: 0) else {
                fatal("the main run loop did not take the message that delivers waiting answers")
            }
        }

        nonisolated func handle(_ message: PortMessage) {
            MainActor.assumeIsolated {
                let bodies = waiting
                waiting = []
                for body in bodies { body() }
            }
        }
    }
}
