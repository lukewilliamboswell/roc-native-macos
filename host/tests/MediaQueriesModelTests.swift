import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum MediaQueriesModelTests {
    static let model = "media_queries"
    private static let queries = (0..<3).map(String.init)

    @MainActor private struct Replay {
        var media = MediaQueries()
        var first: Set<UInt64> = []
        var sent: [MediaQueries.Update] = []
        var previous: [UInt64: Bool] = [:]
        var firstSent: Set<UInt64> = []
        var sample: [UInt8] = []
        var refused = false

        mutating func perform(_ step: ItfTrace.State) throws {
            func pick(_ name: String) throws -> Int {
                try require(step.picks[name]?.int, "Missing \(name) in \(step.action).")
            }
            sent = []
            previous = [:]
            firstSent = []
            sample = []
            refused = false
            switch step.action {
            case "init": break
            case "boot":
                media.boot(Dictionary(uniqueKeysWithValues: queries.map { ($0, false) }))
            case "subscribe":
                let id = UInt64(try pick("id"))
                refused = !media.subscribe(id, query: String(try pick("query")))
                if !refused { first.insert(id) }
            case "cancelEffect":
                let id = UInt64(try pick("id"))
                media.cancelEffect(id)
                first.remove(id)
            case "settingChanged":
                let query = String(try pick("query"))
                let value = try require(media.settings[query], "Model toggled an undeclared query.")
                media.settingChanged(query, matches: !value)
            case "deliverChange":
                let before = media.subs
                sent = media.deliverChange()
                for update in sent {
                    previous[update.id] = before[update.id]?.lastSent
                    if first.remove(update.id) != nil { firstSent.insert(update.id) }
                }
            case "environment":
                _ = try pick("id")
                sample = media.environment(queries)
            case "reload":
                let settings = media.settings
                media.cancelAll()
                try check(media.deliverChange().isEmpty && media.subs.isEmpty, "Retired media work survived reload.")
                media = MediaQueries()
                media.boot(settings)
                first.removeAll()
            case "cancelAll":
                media.cancelAll()
                first.removeAll()
            default:
                throw ItfProblem("Unknown media action \(step.action)")
            }
        }

        var state: ItfValue {
            func queryMap(_ map: [String: Bool]) -> ItfValue {
                .map(Dictionary(uniqueKeysWithValues: map.map { (.int(Int($0.key)!), .bool($0.value)) }))
            }
            func idSet(_ ids: Set<UInt64>) -> ItfValue {
                .set(Set(ids.map { .int(Int($0)) }))
            }
            return .record(["state": .record([
                "settings": queryMap(media.settings), "booted": queryMap(media.booted),
                "subs": .map(Dictionary(uniqueKeysWithValues: media.subs.map { id, sub in
                    (.int(Int(id)), .record(["query": .int(Int(sub.query)!), "lastSent": .bool(sub.lastSent)]))
                })),
                "inFlight": .bool(media.inFlight), "first": idSet(first),
                "sent": .list(sent.map { .record(["id": .int(Int($0.id)), "matches": .bool($0.matches)]) }),
                "previous": .map(Dictionary(uniqueKeysWithValues: previous.map { (.int(Int($0.key)), .bool($0.value)) })),
                "firstSent": idSet(firstSent), "sample": .list(sample.map { .bool($0 == 1) }),
                "refused": .bool(refused),
            ])])
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var run = Replay()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard (step.action == "init") == (index == 0) else { throw ItfProblem("Expected init only at step 0") }
                expected = step.values.description
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: run.state, stopped: true).description))
                try run.perform(step)
                guard run.state == step.values else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: run.state)
            }
        }
        return trace.states.count - 1
    }

    private static func mounted() -> MediaQueries {
        var media = MediaQueries()
        media.boot(["0": false, "1": false, "2": false])
        return media
    }

    static let cases: [Case] = [
        Case("MediaQueriesModelTests.toggleTwiceBeforeDeliveryTest") {
            var media = mounted()
            media.subscribe(0, query: "0")
            media.settingChanged("0", matches: true)
            media.settingChanged("0", matches: false)
            try check(media.inFlight && media.deliverChange().isEmpty, "A change that returned to its boot value delivered.")
        },
        Case("MediaQueriesModelTests.changeRacesCancelTest") {
            var media = mounted()
            media.subscribe(0, query: "0")
            media.settingChanged("0", matches: true)
            try check(media.cancelEffect(0) && media.deliverChange().isEmpty, "A cancelled subscription answered.")
        },
        Case("MediaQueriesModelTests.changeDuringReloadTest") {
            var old = mounted()
            old.subscribe(0, query: "0")
            old.settingChanged("0", matches: true)
            old.cancelAll()
            var fresh = MediaQueries()
            fresh.boot(old.settings)
            fresh.subscribe(0, query: "0")
            try check(old.deliverChange().isEmpty && fresh.deliverChange().isEmpty, "A stale answer crossed reload.")
            try check(fresh.environment(["0"]) == [1], "Reload missed the setting change.")
        },
        Case("MediaQueriesModelTests.changeBetweenBootAndSubscribeTest") {
            var media = mounted()
            media.settingChanged("0", matches: true)
            try check(media.deliverChange().isEmpty, "An absent subscriber answered.")
            media.subscribe(0, query: "0")
            try check(media.inFlight && media.deliverChange() == [.init(id: 0, matches: true)],
                      "A subscriber missed the change after boot.")
        },
        Case("MediaQueriesModelTests.twoSubsOneQueryTest") {
            var media = mounted()
            media.subscribe(1, query: "0")
            media.subscribe(0, query: "0")
            media.settingChanged("0", matches: true)
            try check(media.deliverChange() == [.init(id: 0, matches: true), .init(id: 1, matches: true)],
                      "A change did not answer both subscribers in request-id order.")
            try check(!media.subscribe(2, query: "missing") && !media.settingChanged("missing", matches: true),
                      "An undeclared query became eligible for delivery.")
        },
        Case("MediaQueriesModelTests.environmentAfterChangeTest") {
            var media = mounted()
            media.settingChanged("1", matches: true)
            try check(media.environment(queries) == [0, 1, 0], "A snapshot missed an undelivered change.")
        },
        Case("MediaQueriesModelTests.seededWalk") {
            var seed: UInt64 = 84
            func next() -> UInt32 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return UInt32(truncatingIfNeeded: seed >> 32)
            }

            let names = (0..<32).map(String.init)
            let boot = names.map { _ in next().isMultiple(of: 2) }
            var values = boot
            var subscriptions: [UInt64: (query: Int, last: Bool)] = [:]
            var media = MediaQueries()
            media.boot(Dictionary(uniqueKeysWithValues: zip(names, boot)))
            for turn in 0..<4096 {
                let index = Int(next() % 32)
                let id = UInt64(next() % 64)
                switch next() % 5 {
                case 0:
                    if subscriptions[id] == nil {
                        subscriptions[id] = (index, boot[index])
                        try check(media.subscribe(id, query: names[index]), "A declared query was refused.")
                    }
                case 1:
                    let present = subscriptions.removeValue(forKey: id) != nil
                    try check(media.cancelEffect(id) == present, "Cancellation disagreed on the active request.")
                case 2, 3:
                    values[index].toggle()
                    try check(media.settingChanged(names[index], matches: values[index]), "A declared setting was refused.")
                default:
                    var expected: [MediaQueries.Update] = []
                    for id in subscriptions.keys.sorted() {
                        let sub = subscriptions[id]!
                        if sub.last != values[sub.query] {
                            expected.append(.init(id: id, matches: values[sub.query]))
                            subscriptions[id] = (sub.query, values[sub.query])
                        }
                    }
                    try check(media.deliverChange() == expected, "Delivery disagreed with the seeded walk at turn \(turn).")
                }
                try check(media.environment(names) == values.map { $0 ? 1 : 0 },
                          "Snapshot did not preserve the declaration order.")
            }
        },
    ]
}
