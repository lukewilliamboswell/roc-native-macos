import AppKit

@MainActor
final class WindowService: ServiceHandler {
    let kinds: [UInt16] = [106]
    private let window: ServiceWindow

    init(_ window: ServiceWindow) { self.window = window }

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        guard handles.isEmpty else { fatal("service command \(Int(kind)) expects no handles") }
        guard kind == 106 else { fatal("service command kind \(Int(kind)) is not supported by this host") }
        let title = r.str()
        window.owner?.window.title = title
        observation?.step(.complete)
    }
}
