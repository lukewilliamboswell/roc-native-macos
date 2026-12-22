import Foundation
@testable import HostCore
@testable import HostHttp
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum HttpServiceTests {
    static let cases: [Case] = [
        Case("HttpServiceTests.ignoresCompletionAfterTeardown") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            var answers = 0
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), grants: try HttpGrantTests.table(),
                                         deliver: { _, _, _, _, _, _ in answers += 1 })
            let http = HttpService(context)
            http.transport.startsSuspended = true
            requests.begin(2, kind: 1, handler: http, allowsUpdates: true)
            var body = Reader(HttpGrantTests.requestBody("https://example.test/"))
            http.start(id: 2, kind: 1, progressMS: 16, handles: [], &body)
            let flight = try require(http.flights[2], "The admitted request did not create a transfer.")
            try check(pending.requests == 0 && flight.task.state == .suspended,
                      "A suspended HTTP transfer counted as await-work or reached the network.")
            requests.teardown()
            http.teardown()
            http.progressHttp(id: 2, task: flight.task, httpProgress(direction: 2, done: 4, total: nil))
            http.finishHttp(id: 2, task: flight.task, [2])
            try check(answers == 0 && http.flights.isEmpty && requests[2] == nil,
                      "A retired transfer remained live or reached its answer.")
        },
    ]
}
