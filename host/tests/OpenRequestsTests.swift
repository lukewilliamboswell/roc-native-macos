import AppKit
@testable import HostCore
@testable import HostCoreTests
@testable import HostTestSupport
import RocABI
@testable import RocHost

/// What macOS asks the app to open arrives once, in order and in a turn of its own.
@MainActor
enum OpenRequestsTests {
    private static let file = "host/tests/corpus/todos-declarations.bin"

    static let cases: [Case] = [
        Case("OpenRequestsTests.requestsFromBeforeTheFirstTurnComeFirst") {
            try withLinks { host, queue in
                queue.add(links("a", "b"))
                queue.add(links("c"))
                host.apply([0] + subscribe(1))
                queue.add(links("d"))
                try check(AlertTests.events.isEmpty, "A request came inside the turn that subscribed.")
                try MainLoop.wait { queue.waiting.isEmpty }
                try expect(["1 a", "1 b", "1 c", "1 d"])
                try settle(host)
                try check(AlertTests.events.count == 4, "A request came twice.")
            }
        },
        Case("OpenRequestsTests.aRequestThatEndsItsSubscriptionIsNotGivenAgain") {
            try withLinks { host, queue in
                host.apply([0] + subscribe(1))
                AlertTests.answer = { link($0) == "a" ? [0] + ServiceTableTests.cancel(1) + subscribe(2) : [] }
                queue.add(links("a", "b"))
                try MainLoop.wait { queue.waiting.isEmpty }
                try expect(["1 a", "2 b"])
            }
        },
        Case("OpenRequestsTests.aRequestThatWasNotReadIsGivenAgain") {
            try withLinks { host, queue in
                let service = try service(of: host)
                host.apply([0] + subscribe(1))
                host.requests.begin(9, kind: 3, handler: nil, allowsUpdates: false)
                let earlier = try require(host.request(9), "The request is not in flight.")
                // The answer before it in the same pass ends the subscription.
                AlertTests.answer = { $0.handler == 9 ? [0] + ServiceTableTests.cancel(1) : [] }
                queue.add(links("a"))
                host.answeringTogether {
                    host.answer(earlier, tag: 0, [], .last(.ok))
                    service.sendNext()
                }
                try settle(host)
                try check(AlertTests.events.map(\.handler) == [9] && queue.waiting.count == 1, "A request that no turn read is gone.")
                host.apply([0] + subscribe(10))
                try MainLoop.wait { queue.waiting.isEmpty }
                try check(AlertTests.events.dropFirst().map(shown) == ["10 a"], "The next subscription did not get the request.")
            }
        },
        Case("OpenRequestsTests.theNewestSubscriptionGetsEach") {
            try withLinks { host, queue in
                host.apply([0] + subscribe(1))
                AlertTests.answer = { link($0) == "a" ? [0] + subscribe(2) : [] }
                queue.add(links("a", "b"))
                try MainLoop.wait { queue.waiting.isEmpty }
                try expect(["1 a", "2 b"])
                host.apply([0] + ServiceTableTests.cancel(2))
                queue.add(links("c"))
                try MainLoop.wait { queue.waiting.isEmpty }
                try expect(["1 a", "2 b", "1 c"])
            }
        },
        Case("OpenRequestsTests.aClickedNotificationIsOneOfThem") {
            try withLinks { host, queue in
                queue.add(links("a"))
                queue.add(clicked: "x:b")
                queue.add(clicked: "x:c", button: "d")
                host.apply([0] + subscribe(1))
                try MainLoop.wait { queue.waiting.isEmpty }
                try expect(["1 a", "1 b\0", "1 c\u{1}\u{1}\0\0\0d"])
                var said: [String] = []
                queue.say = { said.append($0) }
                queue.add(clicked: "b")
                queue.sayIfLost()
                try check(said.count == 1 && said[0].hasSuffix("what the notification b is about"), "It said \(said).")
            }
        },
        Case("OpenRequestsTests.requestsOutliveThePage") {
            let queue = OpenRequests()
            let disk = DispatchQueue(label: "OpenRequestsTests.retired", attributes: .concurrent)
            try ServiceTableTests.recording(.files) { host in
                try service(of: host).queue = queue
                let files = try require(host.fileService, "Missing file service.")
                files.opening = FileJobs(on: disk, places: 1)
                // The file is still being opened when the page goes.
                disk.suspend()
                defer { disk.resume() }
                host.apply([0] + subscribe(1))
                queue.add([URL(fileURLWithPath: file)] + links("a"))
                try MainLoop.wait { host.fileService?.openSelections == 1 }
                host.retire()
                try check(queue.waiting.count == 2 && host.pending.posted == 0, "The page took requests with it.")
            }
            try ServiceTableTests.recording(.files) { host in
                try service(of: host).queue = queue
                host.apply([0] + subscribe(3))
                try MainLoop.wait { queue.waiting.isEmpty }
                let got = ServiceTableTests.received
                try check(got.map(\.id) == [3, 3] && got.map(\.handles.count) == [1, 0], "The next page got \(got).")
            }
        },
        Case("OpenRequestsTests.filesComeTogetherWithTheCountOfTheRest") {
            let queue = OpenRequests()
            let urls = [file, "host/tests/corpus", "host/tests/none", file].map { URL(fileURLWithPath: $0) }
            for (services, wanted) in [(ServiceRegistry.files, [2, 2]), (.core, [0, 4])] {
                try ServiceTableTests.recording(services) { host in
                    try service(of: host).queue = queue
                    host.apply([0] + subscribe(1))
                    queue.add(urls)
                    try MainLoop.wait { queue.waiting.isEmpty }
                    let got = ServiceTableTests.received
                    try check(got.count == 1, "The files came in \(got.count) turns.")
                    var count: [UInt8] = [2]
                    wanted.forEach { Wire.putU32(&count, UInt32($0)) }
                    try check(got[0].handles.count == wanted[0] && got[0].bytes.firstRange(of: count) != nil,
                              "The app got \(got[0].handles.count) files, and not \(wanted[0]) and a count of \(wanted[1]).")
                }
            }
        },
        Case("OpenRequestsTests.othersPassAFileOnADeadDisk") {
            let queue = OpenRequests(), timer = FileJobTests.Timer()
            let disk = DispatchQueue(label: "OpenRequestsTests.disk", attributes: .concurrent)
            try ServiceTableTests.recording(.files) { host in
                try service(of: host).queue = queue
                let files = try require(host.fileService, "Missing file service.")
                files.opening = FileJobs(on: disk, places: 1, later: timer.later)
                disk.suspend()
                var resumed = false
                defer { if !resumed { disk.resume() } }
                host.apply([0] + subscribe(1))
                queue.add([URL(fileURLWithPath: file)] + links("a"))
                try MainLoop.wait { timer.isSet }
                try check(ServiceTableTests.received.isEmpty, "A link passed a file that opens.")
                try timer.fire()
                try timer.fire()
                try MainLoop.wait { queue.waiting.count == 1 }
                try check(ServiceTableTests.received.map(\.handles.count) == [0], "The link did not pass the file.")
                disk.resume()
                resumed = true
                try MainLoop.wait { queue.waiting.isEmpty }
                try check(ServiceTableTests.received.map(\.handles.count) == [0, 1], "The file did not arrive in the end.")
            }
        },
        Case("OpenRequestsTests.quitWaitsForWhatTheAppWillHear") {
            for subscribes in [true, false] {
                try withLinks { host, queue in
                    let files = InFlight()
                    try service(of: host).inFlight = files
                    host.quitWait = QuitWait(for: files, ask: nil)
                    var replies: [Bool] = []
                    host.replyToTermination = { replies.append($0) }
                    if subscribes { host.apply([0] + subscribe(1)) }
                    queue.add(links("a", "b"))
                    let reply = host.shouldTerminate(keyWindow: nil)
                    guard subscribes else { return try check(reply == .terminateNow, "Quit waited for a link that nothing reads.") }
                    try check(reply == .terminateLater, "Quit did not wait for a link.")
                    try MainLoop.wait { !replies.isEmpty }
                    try expect(["1 a", "1 b"])
                    try check(replies == [true], "The app did not quit.")
                }
            }
        },
        Case("OpenRequestsTests.theAuthorHearsOfWhatIsLost") {
            let queue = OpenRequests()
            var said: [String] = []
            queue.say = { said.append($0) }
            queue.sayIfUnheard()
            try check(said.isEmpty, "It spoke of no request.")
            queue.add(links("a"))
            queue.sayIfUnheard()
            queue.sayIfUnheard()
            try check(said.count == 1, "It said \(said).")
            queue.sayIfLost()
            queue.add(links("b"))
            queue.sayIfLost()
            try check(said.count == 3 && said[1].hasSuffix("a link of the scheme test-app") && said[2] == said[1], "It said \(said).")
        },
        Case("OpenRequestsTests.aLateStallNoticeIsForItsOwnOpening") {
            let queue = OpenRequests(), timer = FileJobTests.Timer()
            let disk = DispatchQueue(label: "OpenRequestsTests.late", attributes: .concurrent)
            try ServiceTableTests.recording(.files) { host in
                try service(of: host).queue = queue
                let files = try require(host.fileService, "Missing file service.")
                files.opening = FileJobs(on: disk, places: 1, later: timer.later)
                disk.suspend()
                defer { disk.resume() }
                host.apply([0] + subscribe(1))
                queue.add([URL(fileURLWithPath: file)])
                try MainLoop.wait { timer.isSet }
                try timer.fire()
                try timer.fire()
                // The notice is on its way when the files begin to open again.
                host.apply([0] + ServiceTableTests.cancel(1) + subscribe(2))
                try service(of: host).sendNext()
                try check(files.openSelections == 1, "The files did not begin to open again.")
                var later = false
                MainActorHop.post { later = true }
                try MainLoop.wait { later }
                try check(queue.waiting.map(\.stalled) == [false], "The notice of another opening marked this one.")
            }
        },
        Case("OpenRequestsTests.onlyAStartForANotificationStaysBehind") {
            let isDefault = "NSApplicationLaunchIsDefaultLaunchKey"
            // Nothing known, Finder or a terminal, a link or a file, and one of them that is there already.
            let forward: [([AnyHashable: Any]?, OpenRequests.Asked?)] = [
                (nil, nil), ([:], nil), ([isDefault: true], nil), ([isDefault: false], nil),
                ([isDefault: false], .link("a:b")), ([isDefault: false], .files(["a"])), ([:], .notification("a", button: nil)),
            ]
            for (launch, first) in forward { try check(AppDelegate.comesForward(at: launch, with: first), "\(launch ?? [:]) with \(String(describing: first)) stays behind.") }
            let notification: [AnyHashable: Any] = [NSApplication.launchUserNotificationUserInfoKey: NSObject()]
            try check(!AppDelegate.comesForward(at: notification, with: nil) && !AppDelegate.comesForward(at: [:], with: .notification("a", button: "done")),
                      "A start for a notification comes forward.")
        },
        Case("OpenRequestsTests.documentTypesNeedTheGrant") {
            let info: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeName": "Data"]]]
            let granted = ServiceRegistry.files.grants
            try check(AppDelegate.needsFilesGrant(info, .empty) && !AppDelegate.needsFilesGrant(info, granted)
                      && !AppDelegate.needsFilesGrant([:], .empty) && !AppDelegate.needsFilesGrant(nil, .empty),
                      "The wrong apps need Grants.files.")
        },
    ]

    private static func withLinks(_ body: (Host, OpenRequests) throws -> Void) throws {
        try AlertTests.withHost(services: .core) { host in
            let queue = OpenRequests()
            queue.say = { _ in }
            try service(of: host).queue = queue
            try body(host, queue)
        }
    }

    private static func service(of host: Host) throws -> OpenRequestService {
        try require(host.serviceTable[OpenRequestService.kind] as? OpenRequestService, "Missing the service.")
    }

    private static func subscribe(_ id: UInt64) -> [UInt8] { ServiceTableTests.effect(id, kind: OpenRequestService.kind) }

    private static func links(_ names: String...) -> [URL] { names.map { URL(string: "test-app:\($0)")! } }

    private static func link(_ event: QueuedEvent) -> String {
        guard let colon = event.payload.lastIndex(of: UInt8(ascii: ":")) else { return "" }
        return String(decoding: event.payload[(colon + 1)...], as: UTF8.self)
    }

    private static func shown(_ event: QueuedEvent) -> String { "\(event.handler) \(link(event))" }

    private static func expect(_ wanted: [String]) throws {
        let got = AlertTests.events.map(shown)
        try check(got == wanted, "The app got \(got), not \(wanted).")
    }

    private static func settle(_ host: Host) throws {
        host.post {}
        try MainLoop.wait { host.pending.posted == 0 }
    }
}
