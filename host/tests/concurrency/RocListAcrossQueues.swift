import Dispatch
import HostCore

@MainActor func captureListAcrossQueues() {
    // Naming the type would need an import that adds its own diagnostic.
    let list = Roc.keysForHost()
    DispatchQueue.global().async {
        _ = list.bytes
    }
}
