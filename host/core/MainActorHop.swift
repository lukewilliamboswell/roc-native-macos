import Foundation
import Synchronization

/// Return off-thread work to the main actor. Ordered callbacks use
/// MainActorFIFO, which also schedules its drains here.
package enum MainActorHop {
    // AppKit runs a held termination in modalPanel mode. A main-queue
    // task alone cannot drive its close, sheet and file callbacks.
    private static let modalPanel = "NSModalPanelRunLoopMode"

    private typealias Body = @MainActor @Sendable () -> Void
    private struct Posted: Sendable {
        var arrived: [(number: UInt64, body: Body)] = []
        /// The ones that go first, in reverse.
        var first: [(number: UInt64, body: Body)] = []
        var last: UInt64 = 0
        #if HOST_TEST
        var blocks = 0
        #endif

        mutating func add(_ body: @escaping Body) -> UInt64 {
            last += 1
            arrived.append((last, body))
            return last
        }

        /// The first body, if it was there when the block for `number` was asked for,
        /// and the number of the one behind it.
        mutating func take(for number: UInt64) -> (body: Body, next: UInt64?)? {
            if first.isEmpty { (first, arrived) = (arrived.reversed(), []) }
            guard let one = first.last, one.number <= number else { return nil }
            first.removeLast()
            return (one.body, first.last?.number ?? arrived.first?.number)
        }
    }
    private static let posted = Mutex(Posted())

    /// The run loop takes all its blocks before it runs the first. When that one
    /// runs a loop of its own, such as an alert's, the blocks behind it wait until
    /// it returns. So a block does not own its body: it runs the first that waits,
    /// and asks for a block for the next, which a nested loop finds. It runs none that
    /// was posted after it was asked for. A callback that posts itself again would
    /// otherwise run more than once in a pass, and ask for more blocks in each.
    package static func post(_ body: @escaping @MainActor @Sendable () -> Void) {
        askForBlock(for: posted.withLock { $0.add(body) })
    }

    private static func askForBlock(for number: UInt64) {
        #if HOST_TEST
        posted.withLock { $0.blocks += 1 }
        #endif
        RunLoop.main.perform(inModes: [.common, RunLoop.Mode(modalPanel)]) {
            MainActor.assumeIsolated {
                guard let (body, next) = posted.withLock({ $0.take(for: number) }) else { return }
                if let next { askForBlock(for: next) }
                body()
            }
        }
    }

    #if HOST_TEST
    /// How many blocks the run loop was asked to run.
    package static var blocks: Int { posted.withLock { $0.blocks } }
    #endif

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
