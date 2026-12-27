import Foundation
import HostCore
import HostObserve

@MainActor
final class StorageService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(2), .byItself(17), .byItself(102), .byItself(103), .byItself(104), .byItself(105)]
    private let context: ServiceContext

    init(_ context: ServiceContext) { self.context = context }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard kind == 2 || kind == 17 else { fatal("effect kind \(Int(kind)) is not supported by this host") }
        guard handles.isEmpty, progressMS == 0 else { fatal("a storage read expects no handles or progress") }
        guard let request = context.requests[id]?.request else { return }
        let key = r.str()
        let value = kind == 2 ? LocalStorage.current.get(key) : SessionStorage.values[key]
        context.observe(id)?.token.requestCapture?.record(.storageAnswerPosted)
        context.postAnswer(for: context.requests[id]?.work) { [context] in
            guard context.requests.contains(request) else { return }
            context.answer(request, tag: value == nil ? 4 : 3, Array((value ?? "").utf8), .last(.ok))
        }
    }

    func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
        guard handles.isEmpty else { fatal("service command \(Int(kind)) expects no handles") }
        switch kind {
        case 102: LocalStorage.current.set(r.str(), r.str())
        case 103: LocalStorage.current.remove(r.str())
        case 104:
            let key = r.str()
            SessionStorage.values[key] = r.str()
        case 105: SessionStorage.values.removeValue(forKey: r.str())
        default: fatal("service command kind \(Int(kind)) is not supported by this host")
        }
        observation?.step(.complete)
    }

    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        guard line.k == 0, line.verb == "local-storage" || line.verb == "session-storage" else { return nil }
        guard line.fields.count == 2 else { fatal("spec input: \(line.verb) needs a key and a value") }
        let key = line.fields[0], value = line.fields[1]
        if line.verb == "local-storage" { LocalStorage.current.set(key, value) }
        else { SessionStorage.values[key] = value }
        return .next
    }
}
