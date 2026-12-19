import Dispatch

func captureListAcrossQueues(_ list: RocList) {
    DispatchQueue.global().async {
        // expected-error: capture of 'list' with non-Sendable type 'RocList'
        _ = list.bytes
    }
}
