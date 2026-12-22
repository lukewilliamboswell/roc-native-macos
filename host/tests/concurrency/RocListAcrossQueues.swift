import Dispatch

func captureListAcrossQueues(_ list: RocList) {
    DispatchQueue.global().async {
        _ = list.bytes
    }
}
