import AppKit
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost

/// Posts that wait for a slot, from the engine's commands to their services.
@MainActor
enum WaitingRequestsTests {
    static func wait(_ ticket: UInt64, kind: UInt16, handles: [UInt64] = [], body: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [34]
        Wire.putU64(&bytes, ticket)
        // The rest is what SERVICE_FX carries after its opcode and id.
        return bytes + ServiceTableTests.effect(0, kind: kind, handles: handles, body: body).dropFirst(9)
    }

    static func send(_ ticket: UInt64, as id: UInt64) -> [UInt8] {
        var bytes: [UInt8] = [35]
        Wire.putU64(&bytes, ticket)
        Wire.putU64(&bytes, id)
        return bytes
    }

    private static func drop(_ ticket: UInt64) -> [UInt8] {
        var bytes: [UInt8] = [36]
        Wire.putU64(&bytes, ticket)
        return bytes
    }

    private static func waiting(_ kind: UInt16) -> WaitingRequests.Waiting {
        .init(kind: kind, progressMS: 0, handles: [], body: [], key: 0, since: HostClock.now(), observation: nil, claim: nil, copy: nil)
    }

    static let cases: [Case] = [
        Case("WaitingRequestsTests.aPostStartsWhenItIsSent") {
            try ServiceTableTests.recording(.core) { host in
                host.drive(SpecSteps("roc-spec 1"))
                host.apply([0] + wait(1, kind: 3, body: [50, 0, 0, 0]) + wait(2, kind: 3, body: [60, 0, 0, 0]) + wait(4, kind: 3, body: [70, 0, 0, 0]), layout: false)
                let ledger = try require(host.held, "No spec ledger.")
                try check(ledger.issued.isEmpty && host.waiting.tickets == [1, 2, 4], "A post without a slot started.")
                host.apply([0] + drop(2) + send(1, as: 9), layout: false)
                try check(ledger.issued.map(\.id) == [9] && ledger.issued.first?.ms == 50 && host.request(9) != nil,
                          "The post that was sent is not the one that waited longest.")
                try check(host.waiting.tickets == [4], "A sent or dropped post still waits.")
            }
        },
        Case("WaitingRequestsTests.aWaitingSaveHoldsAQuit") {
            try ServiceTableTests.recording { host in
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, 0)
                Wire.putStr(&body, "a.csv")
                let first = InFlight.current.next
                func items() -> [InFlight.Item] { InFlight.current.active(in: first..<InFlight.current.next).map(\.item) }
                host.apply([0] + wait(1, kind: 3, body: [50, 0, 0, 0]) + wait(2, kind: 65, body: body), layout: false)
                let held = items()
                var named = false
                if case .waits("a.csv") = held.first { named = true }
                try check(named && held.count == 1, "A save that waits does not hold a quit: \(held)")
                try check(host.waiting.hasSaves(since: first), "The save is not counted.")
                host.apply([0] + drop(2), layout: false)
                try MainLoop.wait { items().isEmpty }
                try check(!host.waiting.hasSaves(since: first) && host.waiting.count == 1, "The save that was dropped still counts.")
            }
        },
        Case("WaitingRequestsTests.aGestureWaitsOnlyForItsOwnList") {
            // The answer of the list's load frees a slot, which an older post gets.
            for loadsAgain in [false, true] {
                try ServiceTableTests.recording(.core) { host in
                    host.drive(SpecSteps("roc-spec 1"))
                    let timer: [UInt8] = [50, 0, 0, 0]
                    host.apply([0] + AlertTests.elem("ui-text", 1, in: 0) + ServiceTableTests.effect(5, kind: 3, body: timer)
                        + wait(1, kind: 3, body: timer))
                    let load = try require(host.request(5), "The load did not begin.")
                    host.loads[1] = [load]
                    _ = try require(host.keepPlace(of: try require(host.node(1).view, "Missing view.")) {}, "The gesture did not wait.")
                    let before = (sent: host.requests.latest, waiting: host.waiting.latest)
                    host.requests.finish(load)
                    host.apply([0] + send(1, as: 6) + (loadsAgain ? wait(2, kind: 3, body: timer) : []))
                    host.followLoads(after: before, askedBy: nil, answered: nil)
                    try MainLoop.wait { host.pending.posted == 0 }
                    host.endLostWaits()
                    try check(host.request(6) != nil && host.turnQueue.waiting().isEmpty == !loadsAgain,
                              loadsAgain ? "The gesture did not wait for the post that loads its row." : "An older post held the gesture.")
                }
            }
        },
        Case("WaitingRequestsTests.aClaimPassesOnWithItsNumber") {
            let files = InFlight()
            let claim = InFlightClaim(.waits("a.csv"), in: files)
            let id = claim.pass(on: .asked("a.csv"))
            claim.end()
            let active = files.active(in: 0..<files.next)
            var asked = false
            if case .asked = active.first?.item { asked = true }
            try check(asked && active.map(\.id) == [id], "A save that got its slot let the quit go: \(active)")
        },
        Case("WaitingRequestsTests.theLogNamesAPostThatWaitsLong") {
            var said: [String] = []
            let timer = FileJobTests.Timer()
            let requests = Requests(pending: Pending())
            requests.begin(1, kind: 8, handler: nil, allowsUpdates: false)
            requests.begin(2, kind: 1, handler: nil, allowsUpdates: false)
            requests.begin(3, kind: 8, handler: nil, allowsUpdates: false)
            let posts = WaitingRequests(requests, say: { said.append($0) }, later: timer.later)
            var old = waiting(65)
            old = .init(kind: old.kind, progressMS: 0, handles: [], body: [], key: 0, since: 0, observation: nil, claim: nil, copy: nil)
            posts.add(1, old)
            posts.add(2, waiting(65))
            for _ in 0..<2 {
                try timer.fire()
                var ran = false
                MainActorHop.post { ran = true }
                try MainLoop.wait { ran }
            }
            try check(said == ["A request that the app posted (file save) has waited 10 seconds, because as many are in flight as the app may have: worker job (2), HTTP request (1). 1 more waits behind it."],
                      "The log says \(said)")
        },
    ]
}
