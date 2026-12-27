@testable import RocHost

extension Host {
    /// Apply what `call` gives as the page engine's answer, in a turn of its own.
    func apply(_ call: () -> [UInt8], layout: Bool = true) {
        withinTurn {
            let batch = callEngine(call)
            LayoutCounts.charging(eventWindow ?? activeWindow) { _ = applyBatch(batch, layout: layout) }
        }
    }

    func apply(_ batch: [UInt8], layout: Bool = true) {
        apply({ batch }, layout: layout)
        if !turnQueue.isEmpty { post {} }
    }
}
