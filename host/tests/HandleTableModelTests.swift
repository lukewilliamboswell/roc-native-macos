import Foundation
import Synchronization
@testable import HostCore
@testable import HostTestSupport

extension HandleLimits {
    /// The limits of `models/handle_table.qnt`, which a few steps reach.
    static func small(_ capacity: Int) -> HandleLimits {
        HandleLimits(capacity: capacity, databases: 2, rows: 0, kept: 0, connections: 0, processes: 0, listings: 0, places: 0, databasesInApp: 3)
    }
}

/// Closes away from the thread that gives a resource up.
enum Closes {
    /// Give resources up as the page does, so they close away from this thread.
    static func start(_ resources: [ExclusiveResource]) throws {
        let count = resources.count
        let page = HandleTable(HandleLimits(capacity: count, databases: count, rows: 0, kept: 0, connections: 0, processes: 0, listings: 0, places: 0, databasesInApp: .max), closesElsewhere: true)
        for resource in resources { _ = try require(page.mint(resource, as: .database), "The table has no room.") }
        page.discard()
    }

    /// Wait until every resource that was given up has closed, except the files
    /// that a page shared. Those have a queue of their own.
    static func wait(file: StaticString = #filePath, line: UInt = #line) throws {
        try check(holdThread { HandleClosing.isIdle }, "What was given up did not close.", file: file, line: line)
    }

    /// Wait until the files that the page has let go of so far have closed.
    static func waitForFiles() {
        let closed = DispatchSemaphore(value: 0)
        HandleClosing.files.add { _ in closed.signal() }
        closed.wait()
    }
}

@MainActor
enum HandleTableModelTests {
    static let model = "handle_table"
    nonisolated private static let simulationCapacity = 3
    /// The model's numbers for a file and for a kind that moves.
    nonisolated private static let modelKinds: [HandleKind: Int] = [.file: 1, .database: 2]

    static let cases: [Case] = [
        // A kind that the check of recordings lacks would fail the first recording that has one.
        Case("HandleTableModelTests.recordingsKnowEachKind") {
            let driver = try String(contentsOf: URL(fileURLWithPath: "models/captures/handle_table.qnt"), encoding: .utf8)
            let kinds = HandleKind.allCases.sorted { $0.rawValue < $1.rawValue }
            func limits(_ of: HandleLimits) -> String {
                let each = kinds.map { kind in
                    let most = of.inTable(kind)
                    return "\(kind.rawValue) -> \(most == of.capacity && (kind == .file || kind == .kept) ? "recorded_CAPACITY" : String(most))"
                }
                return "Map(\(each.joined(separator: ", ")))"
            }
            func set(_ found: [HandleKind]) -> String { "Set(\(found.map { String($0.rawValue) }.joined(separator: ", ")))" }
            let exclusive = kinds.filter(\.isExclusive)
            // A kind that moves and has no limit in the app has NO_LIMIT of the model.
            let inApp = kinds.filter { $0.isExclusive || $0.perApp < .max }.map { "\($0.rawValue) -> \(min($0.perApp, 1_000_000))" }.joined(separator: ", ")
            let expected = ["if (recorded_CAPACITY > \(HandleLimits.job.capacity)) \(limits(.page))", "else \(limits(.job))", "APP_LIMITS = Map(\(inApp))",
                            "MOVES = \(set(exclusive))", "STAYS = \(set(kinds.filter { $0.sending == .stays }))"]
            for part in expected {
                try check(driver.contains(part), "models/captures/handle_table.qnt differs from HandleKind and HandleLimits. It has no \"\(part)\".")
            }
        },
        Case("HandleTableModelTests.batchLookupIncludesOnlyFilesBeforeDrain") {
            let table = HandleTable(.small(2))
            let file = Resource(1), other = Resource(2)
            let fileBox = try require(table.mint(file.asHeld(by: .file), as: .file), "Failed to mint the file.")
            let otherBox = try require(table.mint(other, as: .database), "Failed to mint the other resource.")
            let fileToken = RocBoxU64.value(of: fileBox), otherToken = RocBoxU64.value(of: otherBox)
            try check(table.route(RocBoxU64.allocation(of: fileBox)), "Failed to retire the file.")
            try check(table.route(RocBoxU64.allocation(of: otherBox)), "Failed to retire the other resource.")
            try check(table.held(fileToken, as: .file) == nil, "Ordinary lookup accepted a retired file.")
            try check(Resource.of(table.batchFileResource(fileToken)) === file, "The batch could not resolve the retired file.")
            try check(table.batchFileResource(otherToken) == nil, "The batch resolved a retired non-file resource.")
            try check(table.drainReleased() == [fileToken, otherToken], "The resources did not drain in order.")
            try check(table.batchFileResource(fileToken) == nil && file.calls == 1 && other.calls == 1,
                      "The drain did not release both resources and invalidate the file token.")
        },
        Case("HandleTableModelTests.fullTableTest", fullTableTest),
        Case("HandleTableModelTests.staleAfterReuseTest", staleAfterReuseTest),
        Case("HandleTableModelTests.wrongKindTest", wrongKindTest),
        Case("HandleTableModelTests.kindLimitTest", kindLimitTest),
        Case("HandleTableModelTests.discardTest", discardTest),
        Case("HandleTableModelTests.sentHandleDeadOnPageAnswerIsNewTest", sentHandleDeadOnPageAnswerIsNewTest),
        Case("HandleTableModelTests.duplicateOrRefusedMovesNothingTest", duplicateOrRefusedMovesNothingTest),
        Case("HandleTableModelTests.cancelledWhileQueuedDestroysTest", cancelledWhileQueuedDestroysTest),
        Case("HandleTableModelTests.stopAfterTakeClosesOnceTest", stopAfterTakeClosesOnceTest),
        Case("HandleTableModelTests.pageDropWhileRequestInFlightTest", pageDropWhileRequestInFlightTest),
        Case("HandleTableModelTests.noRoomTakesNothingTest", noRoomTakesNothingTest),
        Case("HandleTableModelTests.dropMidJobClosesAtNextCallTest", dropMidJobClosesAtNextCallTest),
        Case("HandleTableModelTests.stopBetweenDropAndNextCallClosesOnceTest", stopBetweenDropAndNextCallClosesOnceTest),
        Case("HandleTableModelTests.appLimitSharedTest", appLimitSharedTest),
        Case("HandleTableModelTests.dropLetsOtherInstanceOpenTest", dropLetsOtherInstanceOpenTest),
        Case("HandleTableModelTests.dropBeforeTheCallThatUsesItTest", dropBeforeTheCallThatUsesItTest),
        Case("HandleTableModelTests.dropWhileOperationInFlightTest", dropWhileOperationInFlightTest),
        Case("HandleTableModelTests.instancesShareTheAppLimit", instancesShareTheAppLimit),
        Case("HandleTableModelTests.workerCapacityWalk", workerCapacityWalk),
        Case("HandleTableModelTests.corruptedTraceFailsAtStep3", process: .own, corruptedTraceFailsAtStep3),
    ]

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            throw ItfProblem("\(model) \(file.path): Could not read ITF trace. \(error.localizedDescription)")
        }
        let traceName = file.path
        let trace: ItfTrace
        do {
            trace = try ItfTrace(data: data)
        } catch {
            throw ItfProblem("\(model) \(traceName): \(error)")
        }
        var driver: Driver?
        var observed: ItfValue?
        for index in trace.states.indices {
            var expected = String(describing: trace.states[index])
            do {
                let state = try trace.state(at: index)
                expected = state.values.description
                let action = try Action(state)
                guard (action == .initialize) == (index == 0) else {
                    throw ItfProblem("Expected init only at step 0")
                }
                let stopping = ReplayFailure(model: model, trace: traceName, step: index,
                                             problem: "Swift stopped during \(state.action)",
                                             expected: expected, observed: observed, stopped: true)
                try report(.step(stopping.description))
                if index == 0 { driver = try Driver(capacity: simulationCapacity) }
                observed = try require(driver, "Replay has no handle table.").perform(action)
                guard observed == state.values else { throw ItfProblem("State differs after \(state.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: traceName, step: index, problem: String(describing: error),
                                    expected: expected, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private struct Token: Equatable {
        let index: Int
        let generation: Int
        let kind: HandleKind

        init(_ index: Int, _ generation: Int, _ kind: HandleKind) {
            self.index = index
            self.generation = generation
            self.kind = kind
        }

        var raw: UInt64 {
            (UInt64(generation) << 24) | (UInt64(kind.rawValue) << 16) | UInt64(index + 1)
        }

        var itf: ItfValue { .tuple([.int(index), .int(generation), .int(modelKinds[kind]!)]) }
    }

    private enum Action: Equatable {
        case initialize
        case mint(HandleKind, Int)
        case route(Int)
        case held(Token, HandleKind)
        case update(Token, HandleKind, Int)
        case drainReleased
        case closeDropped
        case discard
        case mintRefused(HandleKind)
        /// The app's second instance opens or closes one handle.
        case otherMints(HandleKind)
        case otherCloses
        /// A message leaves a table, arrives in one, or is dropped.
        case send([Token])
        case receive(Int)
        case otherSends(Int)
        case otherReceives(Int)
        case dropMessage(Int)
        case pin(Token, HandleKind)
        case unpin(Int)

        init(_ state: ItfTrace.State) throws {
            var picks = state.picks
            func pickInt(_ key: String) throws -> Int {
                try require(picks.removeValue(forKey: key)?.int, "Missing or invalid \(key) pick for \(state.action).")
            }
            func kind(_ number: Int?) throws -> HandleKind {
                guard let number, let kind = modelKinds.first(where: { $0.value == number })?.key else {
                    throw ItfProblem("Unknown handle kind \(String(describing: number))")
                }
                return kind
            }
            func token(_ value: ItfValue?) throws -> Token {
                guard case .tuple(let values) = value, values.count == 3,
                      let index = values[0].int, let generation = values[1].int else {
                    throw ItfProblem("Missing or invalid token pick for \(state.action)")
                }
                return Token(index, generation, try kind(values[2].int))
            }
            func pickToken() throws -> Token { try token(picks.removeValue(forKey: "token")) }
            func pickTokens() throws -> [Token] {
                guard case .list(let values) = picks.removeValue(forKey: "chosen") else {
                    throw ItfProblem("Missing or invalid chosen pick for \(state.action)")
                }
                return try values.map(token)
            }
            switch state.action {
            case "init": self = .initialize
            case "mint": self = .mint(try kind(pickInt("kind")), try pickInt("value"))
            case "route": self = .route(try pickInt("index"))
            case "held": self = .held(try pickToken(), try kind(pickInt("kind")))
            case "update": self = .update(try pickToken(), try kind(pickInt("kind")), try pickInt("value"))
            case "drainReleased": self = .drainReleased
            case "closeDropped": self = .closeDropped
            case "discard": self = .discard
            case "mintRefused": self = .mintRefused(try kind(pickInt("kind")))
            case "otherMints": self = .otherMints(try kind(pickInt("kind")))
            case "otherCloses": self = .otherCloses
            case "send": self = .send(try pickTokens())
            case "receive": self = .receive(try pickInt("at"))
            case "otherSends": self = .otherSends(try pickInt("number"))
            case "otherReceives": self = .otherReceives(try pickInt("at"))
            case "dropMessage": self = .dropMessage(try pickInt("at"))
            case "pin": self = .pin(try pickToken(), try kind(pickInt("kind")))
            case "unpin": self = .unpin(try pickInt("index"))
            default: throw ItfProblem("Unknown action \(state.action)")
            }
            guard picks.isEmpty else { throw ItfProblem("Unexpected MBT picks for \(state.action): \(picks.keys.sorted())") }
        }
    }

    private final class Resource: ExclusiveResource {
        let value: Int
        fileprivate(set) var calls = 0

        init(_ value: Int) { self.value = value }
        func close() { calls += 1 }

        /// What a table holds of this. A file is shared, so its last holder ends it.
        func asHeld(by kind: HandleKind) -> HostResource { kind.sending == .moves ? self : Shared(self) }

        static func of(_ held: HostResource?) -> Resource? { held as? Resource ?? (held as? Shared)?.resource }
    }

    private final class Shared: HostResource {
        let resource: Resource

        init(_ resource: Resource) { self.resource = resource }
        deinit { resource.calls += 1 }
    }

    private final class Driver {
        struct Slot {
            var generation = 0
            var kind: HandleKind?
            var resource: Int?
            var inFlight = 0
        }

        let table: HandleTable
        let capacity: Int
        let limits: HandleLimits
        private(set) var slots: [Slot] = []
        private(set) var fresh = 0
        private(set) var freeSlots: [Int] = []
        private(set) var retired: [Token] = []
        private var resources: [Resource] = []
        /// The app's second instance, and the handles that Roc holds there.
        private let other: HandleTable
        private var elsewhere: [(box: UnsafeMutableRawPointer, kind: HandleKind, resource: Int)] = []
        private var sent: [(message: SentHandles, items: [(kind: HandleKind, resource: Int)])] = []
        private var given: [Token] = []
        var messages: Int { sent.count }
        var heldElsewhere: Int { elsewhere.count }
        private let openedBefore: Int
        private(set) var reply: ItfValue = .variant("Initialized", .tuple([]))

        init(capacity: Int = simulationCapacity) throws {
            limits = .small(capacity)
            table = HandleTable(limits)
            other = HandleTable(limits)
            self.capacity = capacity
            // What an earlier test dropped counts until it has closed.
            try Closes.wait()
            openedBefore = HandleKind.database.open
        }

        private var state: ItfValue {
            .record([
                "slots": .list(slots.map { slot in
                    .record([
                        "generation": .int(slot.generation),
                        "kind": .int(slot.kind.map { modelKinds[$0]! } ?? 0),
                        "resource": .int(slot.resource.map { $0 + 1 } ?? 0),
                        "value": .int(slot.resource.map { resources[$0].value } ?? 0),
                        "inFlight": .int(slot.inFlight),
                    ])
                }),
                "fresh": .int(fresh),
                "freeSlots": .list(freeSlots.map(ItfValue.int)),
                "retired": .list(retired.map(\.itf)),
                "liveCount": .int(table.liveCount),
                "elsewhere": .list(elsewhere.map { item($0.kind, $0.resource) }),
                "sent": .list(sent.map { .list($0.items.map { item($0.kind, $0.resource) }) }),
                "given": .set(Set(given.map(\.itf))),
                "opened": .map([.int(modelKinds[.database]!): .int(HandleKind.database.open - openedBefore)]),
                "releases": .map(Dictionary(uniqueKeysWithValues: resources.enumerated().map {
                    (.int($0.offset + 1), .int($0.element.calls))
                })),
                "reply": reply,
            ])
        }

        private func item(_ kind: HandleKind, _ resource: Int) -> ItfValue {
            .record(["kind": .int(modelKinds[kind]!), "value": .int(resources[resource].value), "resource": .int(resource + 1)])
        }

        /// Note a box that the table made, for a resource of this test.
        private func note(_ box: UnsafeMutableRawPointer, _ resource: Int, as kind: HandleKind) throws -> Token {
            let token = try decode(RocBoxU64.value(of: box))
            let index = token.index
            try check(RocBoxU64.allocation(of: box) - table.slots == index * RocBoxU64.stride && token.kind == kind &&
                      token.generation == (index < slots.count ? slots[index].generation : 0) + 1,
                      "The new token has the wrong slot, kind, or generation.")
            if index == slots.count { slots.append(Slot()) }
            if freeSlots.last != index { fresh += 1 }
            slots[index] = Slot(generation: token.generation, kind: kind, resource: resource)
            freeSlots.removeAll { $0 == index }
            return token
        }

        private func drop(_ box: UnsafeMutableRawPointer) throws {
            try check(other.route(RocBoxU64.allocation(of: box)) && other.drainReleased().count == 1, "The second instance kept a dropped handle.")
        }

        func token(at index: Int) -> Token? {
            guard slots.indices.contains(index) else { return nil }
            let slot = slots[index]
            return slot.kind.map { Token(index, slot.generation, $0) }
        }

        @discardableResult
        func perform(_ action: Action) throws -> ItfValue {
            let expected: ItfValue
            switch action {
            case .initialize:
                expected = .variant("Initialized", .tuple([]))
            case .mint(let kind, let value):
                let occupied = slots.count { $0.kind == kind && $0.resource != nil }
                let available = occupied < limits.inTable(kind) ? freeSlots.last ?? (fresh < capacity ? fresh : nil) : nil
                expected = .variant("Minted", .int(available ?? -1))
                let resource = Resource(value)
                let box = table.mint(resource.asHeld(by: kind), as: kind)
                let index: Int
                if let box {
                    index = try note(box, resources.count, as: kind).index
                    resources.append(resource)
                } else {
                    index = -1
                }
                reply = .variant("Minted", .int(index))
            case .route(-1):
                var outside: UInt8 = 0
                let accepted = withUnsafeMutablePointer(to: &outside) { table.route(UnsafeMutableRawPointer($0)) }
                expected = .variant("Routed", .bool(false))
                reply = .variant("Routed", .bool(accepted))
            case .route(let index):
                try check((0..<capacity).contains(index), "Invalid route slot \(index).")
                let accepted = table.route(table.slots + index * RocBoxU64.stride)
                if accepted {
                    retired.append(try require(token(at: index), "Routed slot has no token."))
                }
                expected = .variant("Routed", .bool(true))
                reply = .variant("Routed", .bool(accepted))
            case .held(let token, let kind):
                try validate(token)
                let resource = expectedResource(token, as: kind)
                expected = .variant("Resolved", .int(resource.map { resources[$0].value } ?? 0))
                let held = Resource.of(table.held(token.raw, as: kind))
                reply = .variant("Resolved", .int(held?.value ?? 0))
            case .update(let token, let kind, let value):
                try validate(token)
                expected = .variant("Updated", .bool(expectedResource(token, as: kind) != nil))
                let resource = Resource(value)
                let updated = table.update(token.raw, with: resource.asHeld(by: kind), as: kind)
                if updated {
                    slots[token.index].resource = resources.count
                    resources.append(resource)
                }
                reply = .variant("Updated", .bool(updated))
            case .drainReleased:
                expected = .variant("Drained", .list(retired.map(\.itf)))
                let drained = try table.drainReleased().map(decode)
                take(drained)
                reply = .variant("Drained", .list(drained.map(\.itf)))
            case .closeDropped:
                let ready = retired.filter { slots[$0.index].inFlight == 0 && $0.kind == .database }
                expected = .variant("Drained", .list(ready.map(\.itf)))
                table.closeDropped()
                // It reports to the capture alone, so read what it closed.
                let closed = retired.filter { slots[$0.index].resource.map { resources[$0].calls == 1 } ?? !table.hasMoved($0.raw) }
                take(closed)
                reply = .variant("Drained", .list(closed.map(\.itf)))
            case .mintRefused(let kind):
                expected = .variant("Refused", .tuple([]))
                let resource = Resource(1)
                try check(table.mint(resource, as: kind) == nil && resource.calls == 0, "Mint exceeded the app's limit.")
                reply = expected
            case .otherMints(let kind):
                let fits = elsewhere.count(where: { $0.kind == kind }) < limits.inTable(kind) && kind.open < limits.inApp(kind)
                expected = .variant("OtherMinted", .bool(fits))
                let resource = Resource(1)
                let box = other.mint(resource.asHeld(by: kind), as: kind)
                if let box {
                    elsewhere.append((box, kind, resources.count))
                    resources.append(resource)
                }
                reply = .variant("OtherMinted", .bool(box != nil))
            case .otherCloses:
                expected = .variant("OtherClosed", .tuple([]))
                try drop(try require(elsewhere.popLast(), "The second instance holds nothing.").box)
                reply = expected
            case .send(let tokens):
                try tokens.forEach(validate)
                let going = tokens.map { openResource($0, as: $0.kind) }
                let fits = Set(tokens.map(\.raw)).count == tokens.count && !going.contains(nil) &&
                    tokens.allSatisfy { slots[$0.index].inFlight == 0 }
                expected = .variant("Sent", .bool(fits))
                let message = table.send(tokens.map(\.raw))
                if let message {
                    sent.append((message, zip(tokens, going).map { ($0.kind, $1!) }))
                    for token in tokens { slots[token.index].resource = nil }
                    given.append(contentsOf: tokens)
                }
                reply = .variant("Sent", .bool(message != nil))
            case .receive(let at):
                let items = sent[at].items
                let fits = slots.count(where: { $0.kind != nil }) + items.count <= capacity && HandleKind.allCases.allSatisfy { kind in
                    slots.count { $0.kind == kind && $0.resource != nil } + items.count { $0.kind == kind } <= limits.inTable(kind)
                }
                let boxes = table.receive(sent[at].message)
                try check(fits == (boxes != nil), "The table took a message without room, or refused one that fits.")
                let tokens = try zip(boxes ?? [], items).map { try note($0, $1.resource, as: $1.kind) }
                if boxes != nil { sent.remove(at: at) }
                reply = .variant("Received", .list(tokens.map(\.itf)))
                expected = reply
            case .otherSends(let number):
                expected = .variant("OtherSent", .tuple([]))
                let going = elsewhere.suffix(number)
                let message = try require(other.send(going.map { RocBoxU64.value(of: $0.box) }), "The second instance could not send.")
                elsewhere.removeLast(number)
                sent.append((message, going.map { ($0.kind, $0.resource) }))
                for item in going { try drop(item.box) }
                reply = expected
            case .otherReceives(let at):
                let items = sent[at].items
                let fits = elsewhere.count + items.count <= limits.inTable(.database)
                expected = .variant("OtherReceived", .bool(fits))
                let boxes = other.receive(sent[at].message)
                if let boxes {
                    elsewhere += zip(boxes, items).map { ($0, $1.kind, $1.resource) }
                    sent.remove(at: at)
                }
                reply = .variant("OtherReceived", .bool(boxes != nil))
            case .dropMessage(let at):
                expected = .variant("MessageDropped", .tuple([]))
                sent.remove(at: at)
                try Closes.wait()
                reply = expected
            case .pin(let token, let kind):
                try validate(token)
                let resource = openResource(token, as: kind)
                expected = .variant("Pinned", .int(resource.map { resources[$0].value } ?? 0))
                let pinned = Resource.of(table.pin(token.raw, as: kind))
                if pinned != nil { slots[token.index].inFlight += 1 }
                reply = .variant("Pinned", .int(pinned?.value ?? 0))
            case .unpin(let index):
                let token = try require(token(at: index), "No operation at slot \(index).")
                let resource = resources[try require(slots[index].resource, "No resource at slot \(index).")]
                slots[index].inFlight -= 1
                expected = .variant("Unpinned", .bool(slots[index].inFlight == 0 && token.kind == .database && retired.contains(token)))
                table.unpin(token.raw, as: token.kind)
                if resource.calls == 1 { take([token]) }
                reply = .variant("Unpinned", .bool(resource.calls == 1))
            case .discard:
                table.discard()
                for index in slots.indices { clear(index) }
                freeSlots.removeAll()
                fresh = 0
                retired.removeAll()
                expected = .variant("Discarded", .tuple([]))
                reply = expected
            }
            try check(expected == reply, "\(action) returned \(reply), expected \(expected).")
            try verifyOwnership()
            return state
        }

        private func expectedResource(_ token: Token, as kind: HandleKind) -> Int? {
            retired.contains(token) ? nil : openResource(token, as: kind)
        }

        /// What an operation finds: a dropped handle too, until it closes.
        private func openResource(_ token: Token, as kind: HandleKind) -> Int? {
            guard token == self.token(at: token.index), token.kind == kind else { return nil }
            return slots[token.index].resource
        }

        private func validate(_ token: Token) throws {
            // A slot the table has yet to use has had no generation.
            let latest = slots.indices.contains(token.index) ? slots[token.index].generation : 0
            try check((0..<capacity).contains(token.index) && (0...latest).contains(token.generation),
                      "Invalid slot or generation in token \(token).")
        }

        private func decode(_ raw: UInt64) throws -> Token {
            let index = Int(raw & 0xffff) - 1
            let generation = Int(raw >> 24)
            let kind = try require(HandleKind.of(raw), "Invalid kind in token \(raw).")
            let token = Token(index, generation, kind)
            try check((0..<capacity).contains(index) && generation > 0 && token.raw == raw, "Invalid handle token \(raw).")
            return token
        }

        private func take(_ closed: [Token]) {
            for token in closed { clear(token.index) }
            retired.removeAll(where: closed.contains)
        }

        private func clear(_ index: Int) {
            slots[index] = Slot(generation: slots[index].generation)
            freeSlots.append(index)
        }

        private func verifyOwnership() throws {
            let here = slots.compactMap(\.resource), boxes = slots.count { $0.kind != nil }
            let owned = here + elsewhere.map(\.resource) + sent.flatMap { $0.items.map(\.resource) }
            let occupied = Set(owned)
            try check(occupied.count == owned.count, "Two holders have one resource.")
            try check(table.liveCount == boxes && boxes + freeSlots.count == fresh,
                      "Slot occupancy differs from the handle count.")
            for kind in [HandleKind.file, .database] {
                let count = slots.count { $0.kind == kind && $0.resource != nil }
                try check(table.liveCount(of: kind) == count &&
                          table.free(of: kind) == min(capacity - boxes, limits.inTable(kind) - count, limits.inApp(kind) - kind.open),
                          "Wrong live or free count for kind \(kind).")
            }
            for item in elsewhere {
                try check(Resource.of(other.held(RocBoxU64.value(of: item.box), as: item.kind)) === resources[item.resource],
                          "The second instance has the wrong resource.")
            }
            for token in given {
                try check(table.batchResource(token.raw) == nil && table.held(token.raw, as: token.kind) == nil,
                          "A token still finds the resource that it gave away.")
            }
            for (id, resource) in resources.enumerated() {
                try check(resource.calls == (occupied.contains(id) ? 0 : 1),
                          "Resource \(id + 1) received \(resource.calls) release callbacks.")
            }
            for index in slots.indices {
                for kind in [HandleKind.file, .database] {
                    let token = Token(index, slots[index].generation, kind)
                    let expected = expectedResource(token, as: kind).map { resources[$0] }
                    let held = Resource.of(table.held(token.raw, as: kind))
                    try check(held === expected, "Lookup returned the wrong resource at slot \(index).")
                }
            }
        }
    }

    private static func fullTableTest() throws {
        let driver = try Driver()
        for value in 1...3 { try driver.perform(.mint(.file, value)) }
        try driver.perform(.mint(.file, 1))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint succeeded at capacity.")
        try driver.perform(.route(0))
        try driver.perform(.mint(.file, 1))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint succeeded before draining.")
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.file, 1))
        try check(driver.reply == .variant("Minted", .int(0)), "Mint did not reclaim the slot after draining.")
    }

    private static func staleAfterReuseTest() throws {
        let driver = try Driver()
        let first = Token(0, 1, .file)
        try driver.perform(.mint(.file, 1))
        try driver.perform(.route(0))
        try driver.perform(.held(first, .file))
        try driver.perform(.update(first, .file, 3))
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.file, 2))
        try driver.perform(.held(first, .file))
        try driver.perform(.update(first, .file, 3))
        try driver.perform(.held(Token(0, 2, .file), .file))
    }

    private static func wrongKindTest() throws {
        let driver = try Driver()
        let token = Token(0, 1, .file)
        try driver.perform(.mint(.file, 1))
        try driver.perform(.held(token, .database))
        try driver.perform(.update(token, .database, 3))
        try driver.perform(.held(Token(0, 1, .database), .database))
        try driver.perform(.held(token, .file))
    }

    private static func kindLimitTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.mint(.database, 2))
        try driver.perform(.mint(.database, 3))
        try check(driver.reply == .variant("Minted", .int(-1)), "Mint exceeded the kind's limit.")
        try driver.perform(.mint(.file, 3))
        try check(driver.reply == .variant("Minted", .int(2)), "A kind at its limit blocked a different kind.")
    }

    private static func discardTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.file, 1))
        try driver.perform(.mint(.database, 2))
        try driver.perform(.route(0))
        try driver.perform(.discard)
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.file, 3))
        try driver.perform(.held(Token(0, 1, .file), .file))
    }

    private static func dropMidJobClosesAtNextCallTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.file, 1))
        try driver.perform(.mint(.database, 2))
        try driver.perform(.route(0))
        try driver.perform(.route(1))
        try driver.perform(.closeDropped)
        try check(driver.table.liveCount == 1, "The next call left a dropped resource open, or closed the file.")
        try driver.perform(.held(Token(1, 1, .database), .database))
        try driver.perform(.drainReleased)
    }

    private static func stopBetweenDropAndNextCallClosesOnceTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.pin(Token(0, 1, .database), .database))
        try driver.perform(.route(0))
        try driver.perform(.discard)
        try driver.perform(.closeDropped)
    }

    private static func appLimitSharedTest() throws {
        let driver = try Driver()
        try driver.perform(.otherMints(.database))
        try driver.perform(.otherMints(.database))
        try driver.perform(.mint(.database, 1))
        try driver.perform(.mintRefused(.database))
        try driver.perform(.mint(.file, 1))
        try driver.perform(.otherCloses)
        try driver.perform(.mint(.database, 2))
        try check(driver.reply == .variant("Minted", .int(2)), "A place that another instance gave back stayed taken.")
        try driver.perform(.otherMints(.database))
        try check(driver.reply == .variant("OtherMinted", .bool(false)), "The other instance exceeded the app's limit.")
    }

    private static func dropLetsOtherInstanceOpenTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.mint(.database, 2))
        try driver.perform(.otherMints(.database))
        try driver.perform(.route(0))
        try driver.perform(.otherMints(.database))
        try driver.perform(.closeDropped)
        try driver.perform(.otherMints(.database))
        try check(driver.reply == .variant("OtherMinted", .bool(true)), "The dropped handle kept its place in the app.")
    }

    private static func dropBeforeTheCallThatUsesItTest() throws {
        let driver = try Driver()
        let token = Token(0, 1, .database)
        try driver.perform(.mint(.database, 1))
        try driver.perform(.mint(.database, 2))
        try driver.perform(.route(0))
        try driver.perform(.route(1))
        try driver.perform(.pin(token, .database))
        try check(driver.reply == .variant("Pinned", .int(1)), "The call did not find the handle that Roc dropped for it.")
        try driver.perform(.closeDropped)
        try driver.perform(.unpin(0))
        try driver.perform(.pin(token, .database))
        try check(driver.reply == .variant("Pinned", .int(0)), "A closed handle was found.")
    }

    private static func dropWhileOperationInFlightTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.pin(Token(0, 1, .database), .database))
        try driver.perform(.route(0))
        try driver.perform(.closeDropped)
        try driver.perform(.unpin(0))
        try check(driver.reply == .variant("Unpinned", .bool(true)), "The last operation left the dropped resource open.")
    }

    private static func sentHandleDeadOnPageAnswerIsNewTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 3))
        try driver.perform(.send([Token(0, 1, .database)]))
        try driver.perform(.pin(Token(0, 1, .database), .database))
        try driver.perform(.otherReceives(0))
        try driver.perform(.otherSends(1))
        try driver.perform(.receive(0))
        try driver.perform(.route(0))
        try driver.perform(.drainReleased)
        try driver.perform(.held(Token(1, 1, .database), .database))
        try check(driver.reply == .variant("Resolved", .int(3)), "The answer did not bring the resource back.")
    }

    private static func duplicateOrRefusedMovesNothingTest() throws {
        let driver = try Driver()
        let first = Token(0, 1, .database), second = Token(1, 1, .database)
        try driver.perform(.mint(.database, 1))
        try driver.perform(.mint(.database, 2))
        try driver.perform(.send([first, first]))
        try driver.perform(.pin(second, .database))
        try driver.perform(.send([first, second]))
        try driver.perform(.unpin(1))
        try driver.perform(.send([second]))
        try driver.perform(.send([first, second]))
        try driver.perform(.held(first, .database))
        try check(driver.reply == .variant("Resolved", .int(1)), "A refused message moved a handle.")
    }

    private static func cancelledWhileQueuedDestroysTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.send([Token(0, 1, .database)]))
        try driver.perform(.dropMessage(0))
        try driver.perform(.route(0))
        try driver.perform(.drainReleased)
    }

    private static func stopAfterTakeClosesOnceTest() throws {
        let driver = try Driver()
        try driver.perform(.otherMints(.database))
        try driver.perform(.otherSends(1))
        try driver.perform(.receive(0))
        try driver.perform(.discard)
        try driver.perform(.drainReleased)
    }

    private static func pageDropWhileRequestInFlightTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.route(0))
        try driver.perform(.send([Token(0, 1, .database)]))
        try driver.perform(.drainReleased)
        try driver.perform(.mint(.database, 2))
        try driver.perform(.receive(0))
        try check(driver.reply == .variant("Received", .list([Token(1, 1, .database).itf])), "The drop closed the request's handle.")
    }

    private static func noRoomTakesNothingTest() throws {
        let driver = try Driver()
        try driver.perform(.mint(.database, 1))
        try driver.perform(.otherMints(.database))
        try driver.perform(.otherMints(.database))
        try driver.perform(.otherSends(2))
        try driver.perform(.receive(0))
        try check(driver.reply == .variant("Received", .list([])), "A table took more than its limit.")
        try driver.perform(.dropMessage(0))
    }

    /// Instances on eight threads open and drop handles of one kind, while
    /// another instance holds all but one of the app's.
    private static func instancesShareTheAppLimit() throws {
        // What another case dropped counts until it has closed.
        try Closes.wait()
        let before = HandleKind.database.open
        let most = Atomic<Int>(0), refused = Atomic<Int>(0)
        let rounds = 500, threads = 8
        let holder = HandleTable(.small(2))
        for _ in 0..<2 { _ = try require(holder.mint(Resource(1), as: .database), "The app had no room.") }
        DispatchQueue.concurrentPerform(iterations: threads) { _ in
            let table = HandleTable(.small(2))
            for round in 0..<rounds {
                // One place is left, so at least the second mint is refused.
                for _ in 0..<2 where table.mint(Resource(round), as: .database) == nil { refused.add(1, ordering: .relaxed) }
                most.max(HandleKind.database.open, ordering: .relaxed)
                // The last table goes with its handles.
                if round != rounds - 1 { table.discard() }
            }
        }
        try check(most.load(ordering: .relaxed) == HandleLimits.small(2).databasesInApp, "The instances did not fill the app's limit, or held more.")
        try check(refused.load(ordering: .relaxed) >= threads * rounds, "Only \(refused.load(ordering: .relaxed)) mints were refused.")
        holder.discard()
        try check(HandleKind.database.open == before, "\(HandleKind.database.open - before) handles stayed counted.")
    }

    private static func workerCapacityWalk() throws {
        try check(workerHandleCapacity == 256, "The walk must exercise the actual capacity.")
        let driver = try Driver(capacity: workerHandleCapacity)
        var seed: UInt64 = 1
        func draw(_ bound: Int) -> Int {
            seed = 6364136223846793005 &* seed &+ 1
            return Int((seed >> 32) % UInt64(bound))
        }

        for _ in 0...workerHandleCapacity { try driver.perform(.mint(.file, 1 + draw(3))) }
        try check(driver.table.liveCount == workerHandleCapacity, "The walk did not reach full capacity.")
        try driver.perform(.discard)

        var walk = Coverage()
        func perform(_ action: Action) throws {
            walk.reach(String(String(describing: action).prefix { $0 != "(" }))
            switch action {
            case .held(let token, let kind), .update(let token, let kind, _), .pin(let token, let kind):
                walk.reach(token != driver.token(at: token.index) ? "a stale token" : token.kind != kind ? "the wrong kind" : "a live token")
            default: break
            }
            try driver.perform(action)
        }
        for _ in 0..<240 {
            let index = draw(workerHandleCapacity)
            let generation = index < driver.slots.count ? draw(driver.slots[index].generation + 1) : 0
            let random = Token(index, generation, draw(2) == 0 ? .file : .database)
            let kind: HandleKind = draw(2) == 0 ? .file : .database
            let live = driver.slots.indices.filter { index in
                driver.slots[index].resource != nil && !driver.retired.contains(where: { $0.index == index })
            }
            // Few of the slots are live at a time, so a random token seldom is.
            let token = live.isEmpty || draw(2) == 0 ? random
                : try require(driver.token(at: live[draw(live.count)]), "Missing live token.")
            switch draw(18) {
            // A message and the second instance can hold the app's last one.
            case 0...3: try perform(kind.open < driver.limits.inApp(kind) ? .mint(kind, 1 + draw(3)) : .mintRefused(kind))
            case 4: try perform(.route(live.isEmpty ? -1 : live[draw(live.count)]))
            case 5: try perform(.held(token, kind))
            // An operation keeps its resource, so no update comes during one.
            case 6 where driver.slots[token.index].inFlight == 0: try perform(.update(token, kind, 1 + draw(3)))
            case 7 where !live.isEmpty:
                let current = try require(driver.token(at: live[draw(live.count)]), "Missing live token.")
                if driver.slots[current.index].inFlight == 0 { try perform(.update(current, current.kind, 1 + draw(3))) }
            // No operation outlives its call.
            case 8 where driver.slots.allSatisfy { $0.inFlight == 0 }: try perform(.drainReleased)
            case 9: try perform(.closeDropped)
            case 10: try perform(.pin(token, kind))
            case 11 where !live.isEmpty:
                let current = try require(driver.token(at: live[draw(live.count)]), "Missing live token.")
                try perform(.pin(current, current.kind))
            case 12:
                let busy = driver.slots.indices.filter { driver.slots[$0].inFlight > 0 }
                if !busy.isEmpty { try perform(.unpin(busy[draw(busy.count)])) }
            case 14:
                let movable = driver.slots.indices.compactMap(driver.token).filter { $0.kind == .database }
                if !movable.isEmpty { try perform(.send((0...draw(2)).map { _ in movable[draw(movable.count)] })) }
            case 15 where driver.messages > 0: try perform(draw(2) == 0 ? .receive(draw(driver.messages)) : .otherReceives(draw(driver.messages)))
            case 16 where driver.messages > 0: try perform(.dropMessage(draw(driver.messages)))
            case 17: try perform(driver.heldElsewhere > 0 ? .otherSends(1 + draw(driver.heldElsewhere)) : .otherMints(.database))
            case 13: try perform(.discard)
            default: break
            }
        }
        try walk.requireAll(["mint", "route", "held", "update", "drainReleased", "discard", "closeDropped", "pin", "unpin",
                             "mintRefused", "send", "receive", "dropMessage", "otherSends", "otherReceives",
                             "a stale token", "the wrong kind", "a live token"])
    }

    private static func corruptedTraceFailsAtStep3() throws {
        let occupied = [["generation": 1, "value": 1, "kind": 1, "resource": 1, "inFlight": 0]]
        func state(_ index: Int, _ action: String, _ picks: [String: Any], _ slots: [[String: Int]],
                   _ count: Int, _ tag: String, _ reply: Any) -> [String: Any] {
            return [
                "#meta": ["index": index], "handle_table::slots": slots, "liveCount": count,
                "retired": [], "freeSlots": [Int](), "fresh": count,
                "elsewhere": [Int](), "sent": [Int](), "given": ["#set": [Int]()], "opened": ["#map": [[2, 0]]],
                "releases": ["#map": count == 0 ? [] : [[1, 0]]],
                "reply": ["tag": tag, "value": reply], "mbt::actionTaken": action,
                "mbt::nondetPicks": picks.mapValues { ["tag": "Some", "value": $0] },
            ]
        }
        let states = [
            state(0, "init", [:], [], 0, "Initialized", ["#tup": []]),
            state(1, "mint", ["value": 1, "kind": 1], occupied, 1, "Minted", 0),
            state(2, "held", ["token": ["#tup": [0, 1, 1]], "kind": 1], occupied, 1, "Resolved", 1),
            state(3, "route", ["index": 1], occupied, 1, "Routed", true),
        ]
        let trace = try JSONSerialization.data(withJSONObject: [
            "vars": states[0].keys.filter { $0 != "#meta" },
            "states": states,
        ])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("model-replay-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent(model, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("corrupted.itf.json")
        try trace.write(to: file)
        let result = try ChildRun.run(["--traces", root.path])
        try check(!result.timedOut && result.reason == .exit && result.status == 1,
                  "Corrupted replay should exit with status 1.\n\(result.errorText)")
        let stoppedStep = "\(root.lastPathComponent)/\(model)/\(file.lastPathComponent) step 3: Swift stopped during route"
        try check(result.errorText.contains("roc_dealloc of a handle that is not live") &&
                  result.errorText.contains("FAIL \(model) /") && result.errorText.contains(stoppedStep),
                  "Corrupted replay did not report the host's fatal and the stopped step.\n\(result.errorText)")
        try check(result.errorText.contains("model: {") && result.errorText.contains("reply: Routed(true)") &&
                  result.errorText.contains("last Swift: {") && result.errorText.contains("reply: Resolved(1)"),
                  "Corrupted replay did not show the model and last observed Swift state.\n\(result.errorText)")
    }
}
