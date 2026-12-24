import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum StorageServiceTests {
    static let cases: [Case] = [
        Case("StorageServiceTests.dropsPostedReadAfterCancelAndTeardown") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            var callbacks: [@MainActor @Sendable () -> Void] = []
            var delivered: [[UInt8]] = []
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), postAnswer: { callbacks.append($0) },
                                         deliver: { request, _, bytes, _, end, _ in
                delivered.append(bytes)
                if end.isLast { requests.finish(request) }
            })
            let storage = StorageService(context)
            let key = "StorageServiceTests.request"
            defer { SessionStorage.values.removeValue(forKey: key) }
            var body: [UInt8] = []
            Wire.putStr(&body, key)
            var id: UInt64 = 0
            @MainActor func start(_ value: String) {
                id += 1
                SessionStorage.values[key] = value
                requests.begin(id, kind: 17, handler: storage, allowsUpdates: false)
                var reader = Reader(body)
                storage.start(id: id, kind: 17, progressMS: 0, handles: [], &reader)
            }

            start("old")
            requests.cancel(id, cancelHeld: { _ in false }, drop: { _ in })
            start("current")
            let queued = callbacks
            callbacks.removeAll()
            queued.forEach { $0() }
            start("retired")
            requests.teardown()
            callbacks.forEach { $0() }
            try check(delivered == [Array("current".utf8)] && requests[id] == nil && pending.requests == 0,
                      "A cancelled or retired storage read reached its answer.")
        },
    ]
}
