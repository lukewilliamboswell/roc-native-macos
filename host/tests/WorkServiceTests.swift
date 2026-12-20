import Foundation

@MainActor
enum WorkServiceTests {
    static let cases = [
        Case("WorkServiceTests.queuedJobsCancelWithoutAnswerOrPendingClaim") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            var answers = 0
            var callbacks: [@MainActor @Sendable () -> Void] = []
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), post: { callbacks.append($0) },
                                         deliver: { _, _, _, _, _, _ in answers += 1 })
            let service = WorkService(context)
            @MainActor func enqueue(_ id: UInt32) {
                requests.begin(id, kind: 8, handler: service, allowsUpdates: false)
                var body: [UInt8] = []
                Wire.putStr(&body, "test")
                Wire.putU32(&body, 0)  // input byte count
                Wire.putU32(&body, 0)  // file count
                Wire.putU32(&body, 0)  // timeout
                body += [1, 0]        // cancel, no preparation
                var reader = Reader(body)
                service.start(id: id, kind: 8, progressMS: 0, handles: [], &reader)
            }

            enqueue(1)
            let old = try require(requests[1]?.request, "Missing queued work request.")
            try check(service.jobsInFlight == 1 && pending.requests == 1, "The queued job did not claim pending work.")
            requests.cancel(1, cancelHeld: { _ in false }, drop: { _ in })
            enqueue(1)
            service.deliverWork(old, [5], [])
            try check(answers == 0 && service.jobsInFlight == 1 && pending.requests == 1,
                      "A stale worker reply affected the replacement.")
            requests.teardown()
            service.teardown()
            callbacks.forEach { $0() }
            try check(answers == 0 && service.jobsInFlight == 0 && pending.requests == 0,
                      "Teardown left a worker job in flight.")
        },
    ]
}
