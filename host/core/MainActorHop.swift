import Foundation

/// Return off-thread work to the main actor. Ordered callbacks use
/// MainActorFIFO, which also schedules its drains here.
package enum MainActorHop {
    package static func post(_ body: @escaping @MainActor @Sendable () -> Void) {
        // AppKit runs a held termination in modalPanel mode. A main-queue
        // task alone cannot drive its close, sheet and file callbacks.
        RunLoop.main.perform(inModes: [.common, RunLoop.Mode("NSModalPanelRunLoopMode")]) {
            MainActor.assumeIsolated { body() }
        }
    }
}
