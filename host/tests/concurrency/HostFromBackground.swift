@testable import RocHost
import Dispatch

func callHostFromBackground(_ host: Host) {
    DispatchQueue.global().async {
        host.send(1, 1, [])
    }
}
