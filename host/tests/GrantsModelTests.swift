import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum GrantsModelTests {
    static let model = "grants"

    private static let done = tag("Done")
    private static let origin: HttpOriginTests.Origin = (true, "example.com", 443)
    private static let otherOrigin: HttpOriginTests.Origin = (true, "example.org", 443)
    private static let dispatchedKinds = [3, 1, 8, 999]

    private static func response(_ features: Set<Feature>, changed: Bool = false) -> [UInt8] {
        if features.contains(.http) {
            return HttpOriginTests.response(features, origins: [changed ? otherOrigin : origin])
        }
        return HttpOriginTests.response(changed ? features.union([.http]) : features)
    }

    private static func tag(_ name: String) -> ItfValue { .variant(name, .tuple([])) }

    private static func expectProblem(_ message: String, _ run: () throws -> Void) throws {
        do {
            try run()
            try check(false, "Expected grant problem: \(message)")
        } catch let problem as GrantProblem {
            try check(problem.description == message, "Wrong grant problem: \(problem)")
        }
    }

    static let cases: [Case] = [
        Case("GrantsModelTests.sealThenOpenTest") {
            let raw = response([.http, .workers])
            var seal = GrantSeal()
            try check(seal.phase == .unsealed && seal.table == nil, "A table was published before seal.")
            try seal.begin(raw)
            let table = try require(seal.table, "Sealing did not publish a table to registration.")
            try check(try seal.register(.http, fromMainThread: true) == .registered, "Failed to register HTTP.")
            try check(try seal.register(.workers, fromMainThread: true) == .registered, "Failed to register workers.")
            try seal.finish()
            try table.validateWorkerDeclarations(present: true)
            try check(seal.phase == .sealed && seal.table == table, "Completing registration changed the table.")
            try expectProblem("the app's grants can only be sealed once") { try seal.begin(raw) }
        },
        Case("GrantsModelTests.malformedStopsBeforeWindowTest") {
            var seal = GrantSeal()
            try expectProblem("the engine returned a malformed grant table") { try seal.begin([0, 1]) }
            try check(seal.phase == .refused && seal.table == nil && seal.registered.isEmpty, "A malformed response published a table.")
            try expectProblem("the app's grants can only be sealed once") { try seal.begin(response([])) }
        },
        Case("GrantsModelTests.registerAfterSealStopsTest") {
            var seal = GrantSeal()
            try seal.begin(response([.workers]))
            try check(try seal.register(.workers, fromMainThread: false) == .wrongContext, "A worker registered a service.")
            try check(seal.registered.isEmpty, "The worker call mutated registration.")
            try expectProblem("Grants.http tried to register without a grant") {
                _ = try seal.register(.http, fromMainThread: true)
            }
            try expectProblem("Grants.workers did not register during grant sealing") { try seal.finish() }
            _ = try seal.register(.workers, fromMainThread: true)
            try expectProblem("Grants.workers tried to register twice") {
                _ = try seal.register(.workers, fromMainThread: true)
            }
            try seal.finish()
            try expectProblem("Grants.workers can only register during grant sealing") {
                _ = try seal.register(.workers, fromMainThread: true)
            }
            try check(try seal.register(.workers, fromMainThread: false) == .wrongContext, "A worker was allowed to register after seal.")
            try check(seal.phase == .sealed && seal.registered == [.workers], "Registration changed after seal.")
        },
        Case("GrantsModelTests.reloadWithChangedGrantsStopsTest") {
            let raw = response([.http])
            var seal = GrantSeal()
            try seal.begin(raw)
            _ = try seal.register(.http, fromMainThread: true)
            try seal.finish()
            let original = seal.table
            for _ in 0..<3 { try seal.verifyReload(raw) }
            for candidate in [response([.http], changed: true), response([]), [1, 65], raw + [0]] {
                try expectProblem("grants cannot change across a reload; restart the app") {
                    try seal.verifyReload(candidate)
                }
            }
            try check(seal.table == original && seal.registered == [.http], "Reload replaced the table or registrations.")
        },
        Case("GrantsModelTests.deniedBeforeSpecHoldsTest") {
            let refusal = [UInt8(253)] + Array("HTTP needs Grants.http in the app's grants".utf8)
            try check(ServicePolicy.check(kind: 1, grants: .empty) == .deny(refusal), "HTTP without a grant did not answer the typed refusal.")
            try check(ServicePolicy.check(kind: 65, grants: .empty) == .deny([253]), "A save without a grant did not answer NotGranted.")
            try check(ServicePolicy.check(kind: 3, grants: .empty) == .run, "A free timer could neither run nor be held.")
            try check(ServicePolicy.check(kind: 999, grants: .empty) == .unknown, "Dispatch accepted an unknown kind.")
        },
        Case("GrantsModelTests.declaredWorkersWithoutGrantStopsTest") {
            try expectProblem("the app declares worker tasks, which need Grants.workers in its grants") {
                try GrantTable.empty.validateWorkerDeclarations(present: true)
            }
            try GrantTable.empty.validateWorkerDeclarations(present: false)
            try check(ServicePolicy.check(kind: 8, grants: .empty) == .stop, "A forged undeclared worker request reached a handler.")
        },
        Case("GrantsModelTests.authorityReference") {
            let free: Set<UInt16> = [2, 3, 4, 13, 14, 16, 17, 22, 61, 62, 63, 102, 103, 104, 105, 204, 224, 231, 232, 233]
            let audio: Set<UInt16> = [340, 341, 342, 343]
            let workers: Set<UInt16> = [8, 184, 185]
            try check(Set(ServicePolicy.authorities.keys) == free.union(audio).union(workers).union([1, 19, 59, 60, 64, 65, 202, 203, 208, 209, 210, 211, 216, 228, 229, 230, 261]), "The service authority table disagrees with the manual.")
            for kind in free {
                try check(ServicePolicy.authorities[kind] == .free, "Free kind \(kind) unexpectedly needs authority.")
            }
            for kind in workers {
                try check(ServicePolicy.authorities[kind] == .grant(.workers, denied: .stop), "Worker kind \(kind) has the wrong authority.")
            }
            for kind in audio {
                try check(ServicePolicy.authorities[kind] == .grant(.audio, denied: .stop), "Audio kind \(kind) has the wrong authority.")
                try check(ServicePolicy.check(kind: kind, grants: .empty) == .stop, "Ungranted audio kind \(kind) did not stop.")
            }
            for kind: UInt16 in [59, 60, 65, 203, 230] {
                try check(ServicePolicy.authorities[kind] == .grant(.files, denied: .answer([253])), "File kind \(kind) has the wrong authority.")
            }
            for kind: UInt16 in [19, 64, 261] {
                try check(ServicePolicy.authorities[kind] == .grant(.clipboard, denied: .answer([253])), "Copy \(kind) has the wrong authority.")
            }
            for kind: UInt16 in 208...211 {
                try check(ServicePolicy.authorities[kind] == .grant(.notifications, denied: .answer([253])), "Notification kind \(kind) has the wrong authority.")
            }
            try check(ServicePolicy.authorities[216] == .grant(.print, denied: .answer([253])), "Printing has the wrong authority.")
            try check(ServicePolicy.authorities[228] == .grant(.openURLs, denied: .answer([253])), "Opening a URL has the wrong authority.")
            try check(ServicePolicy.authorities[229] == .grant(.openFiles, denied: .answer([253])), "Opening a file has the wrong authority.")
            guard case .grant(.http, denied: .answer) = ServicePolicy.authorities[1] else {
                return try check(false, "HTTP has the wrong authority.")
            }
            let deniedURL = ServicePolicy.httpDenied("https://example.org/")
            try check(deniedURL == [253] + Array("https://example.org/ is not an origin this app grants in Grants.http".utf8), "Wrong HTTP origin denial.")
        },
        Case("GrantsModelTests.seededWalk") {
            var seed: UInt64 = 39
            func draw() -> UInt64 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return seed >> 32
            }
            for _ in 0..<128 {
                let features = Set(Feature.allCases.filter { _ in draw() & 1 == 1 })
                var seal = GrantSeal()
                let raw = response(features)
                try seal.begin(raw)
                let table = try require(seal.table, "No grant value during sealing.")
                for feature in Feature.allCases {
                    try check(try seal.register(feature, fromMainThread: false) == .wrongContext, "A worker registered during the seal.")
                    if features.contains(feature) { _ = try seal.register(feature, fromMainThread: true) }
                }
                try seal.finish()
                for _ in 0..<8 {
                    try seal.verifyReload(raw)
                    let kind = dispatchedKinds[Int(draw() % UInt64(dispatchedKinds.count))]
                    let policy = ServicePolicy.check(kind: UInt16(kind), grants: table)
                    switch kind {
                    case 3: try check(policy == .run, "Free request stopped.")
                    case 1:
                        if features.contains(.http) {
                            try check(policy == .run, "Granted HTTP was refused.")
                        } else if case .deny(let payload) = policy {
                            try check(payload.first == 253, "HTTP grants denial used the wrong wire tag.")
                        } else {
                            try check(false, "Ungranted HTTP bypassed authority.")
                        }
                    case 8: try check(policy == (features.contains(.workers) ? .run : .stop), "Wrong worker authority.")
                    default: try check(policy == .unknown, "Unknown request reached a handler.")
                    }
                    try check(seal.table == table && Set(seal.registered) == features, "Reload mutated the grant state.")
                }
                try expectProblem("grants cannot change across a reload; restart the app") {
                    try seal.verifyReload(response(features, changed: true))
                }
            }
        },
    ]

    /// The launcher owns the windows and entry-point counts. Replay drives
    /// its call sequence while the shared core owns sealing and authority.
    @MainActor
    private struct Replay {
        var seal = GrantSeal()
        var stopped = false
        var windows = 0
        var declarations = 0
        var workers = 0
        var first: Set<Feature> = []
        var firstRegistered: Set<Feature> = []
        var outcomes = Dictionary(uniqueKeysWithValues: dispatchedKinds.map { ($0, done) })
        var reply = done

        var features: Set<Feature> {
            Set(Feature.allCases.filter { seal.table?.contains($0) == true })
        }

        var observed: ItfValue {
            func ids(_ features: Set<Feature>) -> ItfValue {
                .set(Set(Feature.allCases.enumerated().compactMap { index, feature in
                    features.contains(feature) ? .int(index + 1) : nil
                }))
            }
            func table(_ features: Set<Feature>) -> ItfValue {
                .record(["features": ids(features), "variant": .bool(false)])
            }
            let phase: ItfValue
            switch seal.phase {
            case .unsealed: phase = tag("Unsealed")
            case .sealing: phase = tag("Sealing")
            case .sealed: phase = tag("Sealed")
            case .refused: phase = tag("Refused")
            }
            return .record(["state": .record([
                "phase": phase, "table": table(features), "registered": ids(Set(seal.registered)),
                "first": table(first), "firstRegistered": ids(firstRegistered), "sealingActive": .bool(seal.phase == .sealing),
                "stopped": .bool(stopped), "windows": .int(windows), "declarations": .int(declarations),
                "workers": .int(workers), "reply": reply,
                "outcomes": .map(Dictionary(uniqueKeysWithValues: outcomes.map { (.int($0.key), $0.value) })),
            ])])
        }

        mutating func perform(_ step: ItfTrace.State) throws {
            if step.action == "done" {
                guard stopped, step.picks.isEmpty else { throw ItfProblem("Unexpected done action") }
                return
            }
            guard !stopped else { throw ItfProblem("Action after stop") }
            reply = done
            do {
                if try performAction(step) == false {
                    throw ItfProblem("Invalid action or picks for \(step.action)")
                }
            } catch is GrantProblem {
                stopped = true
                reply = tag("Stop")
            }
        }

        private mutating func performAction(_ step: ItfTrace.State) throws -> Bool {
            let picks = step.picks
            func feature(_ value: ItfValue?) throws -> Feature {
                guard let wireID = value?.int.flatMap(UInt8.init(exactly:)), let feature = Feature(wireID: wireID) else {
                    throw ItfProblem("Invalid feature ID in \(step.action)")
                }
                return feature
            }
            switch (step.action, picks.count) {
            case ("init", 0): break
            case ("seal", 1):
                guard case .set(let wanted) = picks["features"] else { return false }
                try seal.begin(response(Set(try wanted.map { try feature($0) })))
            case ("refuse", 0): try seal.begin([0, 1])
            case ("registerService", 1): _ = try seal.register(feature(picks["registerFeature"]), fromMainThread: true)
            case ("finish", 0):
                try seal.finish()
                first = features
                firstRegistered = Set(seal.registered)
            case ("registerAfterSeal", 1): _ = try seal.register(feature(picks["closedFeature"]), fromMainThread: true)
            case ("registerFromWorker", 1):
                if try seal.register(feature(picks["workerFeature"]), fromMainThread: false) == .wrongContext {
                    reply = tag("WrongContext")
                }
            case ("openWindow", 0):
                guard seal.phase == .sealed, windows < declarations else { return false }
                windows += 1
            case ("readDeclarations", 1):
                guard seal.phase == .sealed, case .bool(let hasWorkers) = picks["hasWorkers"], let table = seal.table else { return false }
                try table.validateWorkerDeclarations(present: hasWorkers)
                declarations += 1
            case ("startWorker", 0):
                guard seal.phase == .sealed, declarations > 0, seal.table?.contains(.workers) == true else { return false }
                workers += 1
            case ("reload", 1):
                guard windows > 0, case .bool(let changed) = picks["changed"] else { return false }
                try seal.verifyReload(response(features, changed: changed))
            case ("dispatch", 2):
                guard windows > 0, let kind = picks["kind"]?.int, dispatchedKinds.contains(kind),
                      case .bool(let held) = picks["held"], let table = seal.table else { return false }
                switch ServicePolicy.check(kind: UInt16(kind), grants: table) {
                case .run: reply = held ? tag("Hold") : tag("RunHandler")
                case .deny: reply = tag("Deny")
                case .stop, .unknown:
                    reply = tag("Stop")
                    stopped = true
                }
                outcomes[kind] = reply
            default: return false
            }
            return true
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        var replay = Replay()
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                expected = step.values.description
                guard (step.action == "init") == (index == 0) else { throw ItfProblem("Expected init only at step 0") }
                let stopping = ReplayFailure(model: model, trace: file.path, step: index,
                    problem: "Swift stopped during \(step.action)", expected: expected, observed: replay.observed, stopped: true)
                try report(.step(stopping.description))
                try replay.perform(step)
                guard replay.observed == step.values else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                    problem: String(describing: error), expected: expected, observed: replay.observed)
            }
        }
        return trace.states.count - 1
    }
}
