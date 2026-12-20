import AppKit

@MainActor
enum ServiceRequestsModelTests {
    static let model = "service_requests"
    static let cases = [
        Case("ServiceRequestsModelTests.cancelBeforeDenialDeliveredTest") { try cancelBeforeDenialDeliveredTest() },
        Case("ServiceRequestsModelTests.progressCancelDropTest") { try progressCancelDropTest() },
        Case("ServiceRequestsModelTests.intervalTickCancelTest") { try intervalTickCancelTest() },
        Case("ServiceRequestsModelTests.storageCancelReuseTest") { try storageCancelReuseTest() },
        Case("ServiceRequestsModelTests.jobFilesRaceCancelTest") { try jobFilesRaceCancelTest() },
        Case("ServiceRequestsModelTests.teardownMixedInFlightTest") { try teardownMixedInFlightTest() },
        Case("ServiceRequestsModelTests.seededWalk") { try seededWalk() },
    ]

    private static let commandKind: UInt16 = 103
    private static weak var recording: Fixture?

    private struct Frame {
        let request: ServiceRequest
        let kind: UInt16
        let serial: Int
        let terminal: Bool
        let tag: UInt16
        let handles: Int

        var value: ItfValue {
            .record([
                "id": .int(Int(request.id)), "epoch": .int(Int(request.sequence)),
                "kind": .int(Int(kind)), "serial": .int(serial),
                "terminal": .bool(terminal), "tag": .int(Int(tag)), "nhandles": .int(handles),
            ])
        }
    }

    private struct Arrival {
        let node: UInt32
        let id: UInt32
        let bytes: [UInt8]
        let handles: Int

        func envelope() throws -> (terminal: Bool, tag: UInt16, body: Reader) {
            guard node == Wire.effectNode, bytes.count >= 12 else {
                throw ItfProblem("Expected a service frame at the engine's effect node")
            }
            var r = Reader(bytes)
            let opcode = r.u8(), last = r.u8(), tag = r.u16()
            let nhandles = Int(r.u32()), length = Int(r.u32())
            guard opcode == 32, last <= 1, nhandles == handles, length == r.remaining else {
                throw ItfProblem("Invalid service frame envelope")
            }
            return (last == 1, tag, r)
        }
    }

    // Replace service producers with a deterministic schedule. The batch
    // parser, registration, answer path, handle table, and Roc calls are real.
    private final class Producer: ServiceHandler {
        let kinds: [UInt16] = [1, 2, 3, 4, 8, 11, commandKind]
        var onCommand: (() -> Void)?
        func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}
        func allowsUpdates(_ kind: UInt16) -> Bool { kind == 4 }
        func command(kind: UInt16, handles: [UInt64], _ r: inout Reader, observation: EffectObservation?) {
            onCommand?()
            observation?.step(.complete)
        }
    }

    @MainActor
    private final class Fixture {
        let host: Host
        let producer = Producer()
        private var stub = HostSplitTests.mountStub()
        private(set) var arrivals: [Arrival] = []
        private var posted: [Frame] = []
        private var samples: [Frame] = []
        private var issued: [UInt64: (request: ServiceRequest, kind: UInt16)] = [:]
        private var sources: [Frame] = []

        init(builtIn: Bool = false) {
            var services = builtIn ? ServiceRegistry.builtIn : ServiceRegistry()
            if !builtIn {
                services.grants = GrantIntegrationTests.all
                services.register { [producer] _ in producer }
            }
            host = HostSplitTests.makeHost(services: services)
            stub.eventCall = { node, handler, payload in
                MainActor.assumeIsolated {
                    if node == EngineInstance.effectNode {
                        recording?.arrivals.append(Arrival(node: node, id: handler, bytes: payload.bytes, handles: 0))
                    } else {
                        // The ordinary turn returns its commands once. A service
                        // turn that follows it returns an empty batch.
                        recording?.setEventBatch(.empty)
                    }
                    payload.releaseBytes()
                }
            }
            stub.handlesCall = { node, handler, record, list in
                MainActor.assumeIsolated {
                    recording?.arrivals.append(Arrival(node: node, id: handler, bytes: record.bytes, handles: list.length))
                    record.releaseBytes()
                    if let data = list.elements {
                        let boxes = data.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
                        for i in 0..<list.length {
                            roc_dealloc(RocBoxU64.allocation(of: boxes[i]), RocBoxU64.alignment)
                        }
                        roc_dealloc(data - Int(ROC_BOX_U64_LIST_HEADER_BYTES), MemoryLayout<Int>.size)
                    }
                }
            }
            recording = self
            roc_test_engine_set_results(stub)
            host.start()
            if !builtIn { host.held = HeldEffects() }
        }

        func close() {
            host.stop()
            recording = nil
            roc_test_engine_reset()
            stub.keys.releaseBytes()
        }

        private func setEventBatch(_ batch: RocList) {
            stub.event.cmds = batch
            roc_test_engine_set_results(stub)
        }

        private func effect(_ id: UInt32, _ kind: UInt16, body: [UInt8] = []) -> [UInt8] {
            ServiceTableTests.effect(id, kind: kind, progressMS: kind == 1 ? 10 : 0, body: body)
        }

        private func cancel(_ id: UInt32) -> [UInt8] {
            var bytes: [UInt8] = [14]
            Wire.putU32(&bytes, id)
            return bytes
        }

        func start(_ id: UInt32, _ kind: UInt16, body: [UInt8] = []) {
            host.apply([0] + effect(id, kind, body: body), layout: false)
            remember(id, kind)
        }

        private func remember(_ id: UInt32, _ kind: UInt16, denied: Bool = false) {
            guard let request = host.request(id) else { return }
            issued[request.sequence] = (request, kind)
            guard let held = host.held else { return }
            switch kind {
            case 1:
                var body = Reader(HttpGrantTests.requestBody("https://example.test/"))
                let http = HttpRequest(&body, progressMS: 16)
                if denied { held.deny(id: id, request: http) }
                else { _ = held.hold(id: id, .http(http)) }
            case 3: _ = held.hold(id: id, .timer(20))
            case 4: _ = held.hold(id: id, .interval(20))
            default: break
            }
        }

        func deny(_ id: UInt32) throws {
            host.apply([0] + effect(id, 1), layout: false)
            remember(id, 1, denied: true)
            try post(id, tag: 253, terminal: true)
        }

        func kind(of id: UInt32) -> UInt16? {
            host.request(id).flatMap { issued[$0.sequence]?.kind }
        }

        func stop(_ id: UInt32) {
            host.apply([0] + cancel(id), layout: false)
            samples.removeAll { $0.request.id == id }
        }

        func teardown() {
            host.teardownEffects()
            samples.removeAll()
        }

        func turn(reusing id: UInt32 = 0, kind: UInt16 = 0) {
            let bytes = id == 0 ? [] : [0] + cancel(id) + effect(id, kind)
            let batch = RocList.ownedBytes(bytes)
            setEventBatch(batch)
            host.send(0, 0, [])
            batch.releaseBytes()
            if id != 0 { remember(id, kind) }
            samples.removeAll { host.request($0.request.id) != $0.request }
        }

        func source(_ id: UInt32, tag: UInt16, terminal: Bool, handles: Int = 0,
                    epoch: UInt64? = nil) throws -> Frame {
            guard let sequence = epoch ?? host.request(id)?.sequence,
                  let (request, kind) = issued[sequence], request.id == id else {
                throw ItfProblem("Source \(tag) has no matching request use for id \(id)")
            }
            let frame = Frame(request: request, kind: kind, serial: sources.count + 1,
                              terminal: terminal, tag: tag, handles: handles)
            sources.append(frame)
            return frame
        }

        func post(_ id: UInt32, tag: UInt16, terminal: Bool, handles: Int = 0,
                  epoch: UInt64? = nil) throws {
            posted.append(try source(id, tag: tag, terminal: terminal, handles: handles, epoch: epoch))
        }

        func receive(tag: UInt16) throws {
            guard let frame = posted.first, frame.tag == tag else {
                throw ItfProblem("Expected posted frame with tag \(tag)")
            }
            posted.removeFirst()
            if tag == 26 {
                if host.request(frame.request.id) == frame.request {
                    samples.removeAll { $0.request == frame.request }
                    samples.append(frame)
                }
            } else {
                if tag == 1 { samples.removeAll { $0.request == frame.request } }
                submit(frame)
            }
        }

        func progress(_ id: UInt32) throws {
            guard let index = samples.firstIndex(where: { $0.request.id == id }) else {
                throw ItfProblem("Expected a ready HTTP progress sample")
            }
            submit(samples.remove(at: index))
        }

        // Deliver during a batch, so that the next command or turn can
        // cancel an already-minted frame before it enters the engine.
        func submit(_ frame: Frame) {
            if frame.tag == 7 { samples.removeAll { $0.request == frame.request } }
            let answer = { [host] in
                if frame.tag == 5 {
                    host.tick(frame.request.id, at: Int64(frame.serial), last: frame.terminal)
                    return
                }
                var body: [UInt8] = []
                Wire.putU64(&body, UInt64(frame.serial))
                let files = (0..<frame.handles).map { i in
                    FileEntry(path: "/fixture/\(i)", size: 0, name: "\(i)", mime: "application/octet-stream")
                }
                if frame.tag == 10 {
                    host.deliverWork(frame.request, body, files)
                    return
                }
                let boxes = files.map { host.pageHandles.mint($0, as: .file)! }
                host.answer(frame.request, tag: frame.tag, body, handles: boxes, last: frame.terminal)
            }
            // A posted callback runs even after teardown has closed the
            // service table. Replay it without sending a new command.
            guard host.request(frame.request.id) == frame.request else {
                answer()
                return
            }
            producer.onCommand = answer
            defer { producer.onCommand = nil }
            var batch: [UInt8] = [0, 33]
            Wire.putU16(&batch, commandKind)
            Wire.putU32(&batch, 0)
            Wire.putU32(&batch, 0)
            host.apply(batch, layout: false)
        }

        private func decode(_ arrival: Arrival, request: ServiceRequest? = nil) throws -> Frame {
            let (terminal, tag, body) = try arrival.envelope()
            // Every synthetic payload ends with its producer serial; real
            // worker file metadata comes before its opaque output bytes.
            guard body.remaining >= 8 else { throw ItfProblem("Frame has no producer serial") }
            var trailer = Reader(Array(arrival.bytes.suffix(8)))
            guard let serial = Int(exactly: trailer.u64()), (1...sources.count).contains(serial) else {
                throw ItfProblem("Frame has an unknown producer serial")
            }
            let source = sources[serial - 1]
            let observed = request ?? ServiceRequest(id: arrival.id, sequence: source.request.sequence)
            return Frame(request: observed, kind: source.kind, serial: serial,
                         terminal: terminal, tag: tag, handles: arrival.handles)
        }

        func log() throws -> [ItfValue] { try arrivals.map { try decode($0).value } }

        func observed(ids: [UInt32]) throws -> ItfValue {
            let queued = try host.turnQueue.queued.map { event in
                guard let delivery = event.service else { throw ItfProblem("Expected a queued service frame") }
                let arrival = Arrival(node: event.node, id: event.handler, bytes: event.payload, handles: delivery.handles.count)
                return try decode(arrival, request: delivery.request).value
            }
            return .record([
                "active": .list(ids.map { host.request($0).map { .int(Int($0.sequence)) } ?? .int(0) }),
                "posted": .list(posted.map(\.value)),
                "samples": .list(samples.map(\.value)),
                "queued": .list(queued),
                "ledger": .list((host.held?.issued ?? []).map { item in
                    let kind: Int
                    switch item.kind {
                    case .http: kind = 1
                    case .timer: kind = 3
                    case .interval: kind = 4
                    }
                    return .record(["number": .int(item.number), "id": .int(Int(item.id)), "kind": .int(kind),
                                    "denied": .bool(item.state == .denied)])
                }),
                "held": .int(host.pageHandles.liveCount),
                "log": .list(try log()),
            ])
        }
    }

    private static func expected(_ values: ItfValue) throws -> ItfValue {
        guard case .record(let variables) = values,
              case .record(let state) = variables["state"], case .list(let slots) = state["slots"],
              let posted = state["posted"], let samples = state["samples"], let queued = state["queued"],
              let ledger = state["ledger"], let held = state["held"], let log = state["log"] else {
            throw ItfProblem("Expected service request state")
        }
        let active = try slots.map { slot -> ItfValue in
            guard case .record(let fields) = slot, let phase = fields["phase"]?.int, let epoch = fields["epoch"] else {
                throw ItfProblem("Expected a request slot")
            }
            return phase == 1 ? epoch : .int(0)
        }
        return .record(["active": .list(active), "posted": posted, "samples": samples,
                        "queued": queued, "ledger": ledger, "held": held, "log": log])
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let fixture = Fixture()
        defer { fixture.close() }
        var observed: ItfValue?
        for index in trace.states.indices {
            var expectedState = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                let state = try expected(step.values)
                expectedState = state.description
                guard (step.action == "init") == (index == 0) else {
                    throw ItfProblem("Expected init only at step 0")
                }
                try report(.step(ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expectedState, observed: observed, stopped: true).description))
                try perform(step, on: fixture)
                observed = try fixture.observed(ids: [1, 2, 3])
                guard observed == state else { throw ItfProblem("State differs after \(step.action)") }
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expectedState, observed: observed)
            }
        }
        return trace.states.count - 1
    }

    private static func perform(_ step: ItfTrace.State, on fixture: Fixture) throws {
        let picks = step.picks
        func expect(_ keys: String...) throws {
            guard Set(picks.keys) == Set(keys) else { throw ItfProblem("Unexpected MBT picks for \(step.action)") }
        }
        func int<T: FixedWidthInteger>(_ field: String, as: T.Type = T.self) throws -> T {
            guard let pick = picks[field]?.int, let n = T(exactly: pick) else { throw ItfProblem("Invalid pick \(field)") }
            return n
        }
        switch step.action {
        case "init":
            try expect()
        case "effect":
            try expect("id", "kind")
            try fixture.start(int("id"), int("kind"))
        case "deny":
            try expect("id")
            try fixture.deny(int("id"))
        case "denialDelivered":
            try expect()
            try fixture.receive(tag: 253)
        case "cancelEffect":
            try expect("id")
            try fixture.stop(int("id"))
        case "teardownEffects":
            try expect()
            fixture.teardown()
        case "fire":
            try expect("id")
            let id: UInt32 = try int("id")
            // The request remains in flight unless the queued timer is final.
            guard let kind = fixture.kind(of: id) else { throw ItfProblem("No timer for id \(id)") }
            try fixture.submit(fixture.source(id, tag: 5, terminal: kind == 3))
        case "expireHttp":
            try expect("id")
            try fixture.submit(fixture.source(int("id"), tag: 7, terminal: true))
        case "progressHttpPosted":
            try expect("id", "epoch")
            try fixture.post(int("id"), tag: 26, terminal: false, epoch: int("epoch"))
        case "progressHttp":
            try expect("id")
            try fixture.progress(int("id"))
        case "finishHttpPosted":
            try expect("id", "epoch")
            try fixture.post(int("id"), tag: 1, terminal: true, epoch: int("epoch"))
        case "deliverWorkPosted":
            try expect("id", "epoch", "nhandles")
            try fixture.post(int("id"), tag: 10, terminal: true, handles: int("nhandles"), epoch: int("epoch"))
        case "storageAnswerPosted":
            try expect("id")
            try fixture.post(int("id"), tag: 3, terminal: true)
        case "progressHttpDelivered", "finishHttpDelivered", "deliverWorkDelivered", "storageAnswer":
            try expect()
            let tags: [String: UInt16] = ["progressHttpDelivered": 26, "finishHttpDelivered": 1,
                                          "deliverWorkDelivered": 10, "storageAnswer": 3]
            try fixture.receive(tag: tags[step.action]!)
        case "deliverHandles":
            try expect("id", "terminal", "nhandles")
            guard case .bool(let terminal) = picks["terminal"] else { throw ItfProblem("Invalid pick terminal") }
            try fixture.submit(fixture.source(int("id"), tag: 16, terminal: terminal, handles: int("nhandles")))
        case "turn":
            try expect("id", "kind")
            try fixture.turn(reusing: int("id"), kind: int("kind"))
        default:
            throw ItfProblem("Unknown action \(step.action)")
        }
    }

    private static func cancelBeforeDenialDeliveredTest() throws {
        try ServiceTableTests.recording(.core) { host in
            host.drive(SpecSteps("roc-spec 1"))
            let bytes = HttpGrantTests.requestBody("https://example.test/")
            let denied = ServiceTableTests.effect(7, kind: 1, body: bytes)
            let replacement = ServiceTableTests.effect(7, kind: 3, body: [50, 0, 0, 0])
            host.apply([0] + denied + ServiceTableTests.cancel(7) + replacement, layout: false)
            var finished = false
            host.post { finished = true }
            try ServiceTableTests.wait { finished }
            let ledger = try require(host.held, "No spec ledger.")
            try check(ledger.issued.map(\.number) == [1, 2] && ledger.issued.map(\.stateName) == ["denied", "pending"],
                      "A refusal lost its number or answered the replacement.")
            try check(ledger.runEffect(index: 1) { _ in fatal("a denied effect ran") }?.contains("is denied") == true,
                      "The ledger allowed a denied effect to run.")
            try check(ServiceTableTests.received.isEmpty && host.request(7)?.sequence == 2,
                      "A stale refusal reached the engine or closed the later use of the id.")
        }
    }

    private static func progressCancelDropTest() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.start(1, 1)
        try fixture.post(1, tag: 26, terminal: false)
        try fixture.receive(tag: 26)
        try fixture.post(1, tag: 26, terminal: false)
        try fixture.receive(tag: 26)
        try fixture.progress(1)
        fixture.turn()
        let old = try require(fixture.host.request(1), "Progress closed its request.")
        fixture.stop(1)
        fixture.start(1, 1)
        try fixture.post(1, tag: 1, terminal: true, epoch: old.sequence)
        try fixture.receive(tag: 1)
        fixture.turn()
        try check(fixture.arrivals.count == 1, "A completion crossed cancellation or progress did not arrive.")
        var progress = try fixture.arrivals[0].envelope()
        try check(progress.tag == 26 && !progress.terminal && progress.body.u64() == 2,
                  "Expected only the most recent non-final progress frame.")
    }

    private static func intervalTickCancelTest() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.start(1, 4)
        for _ in 0..<2 { try fixture.submit(fixture.source(1, tag: 5, terminal: false)) }
        fixture.turn()
        try fixture.submit(fixture.source(1, tag: 5, terminal: false))
        fixture.turn(reusing: 1, kind: 3)
        try check(fixture.arrivals.count == 2 && fixture.host.request(1)?.sequence == 2,
                  "The third tick survived cancellation in the engine's batch.")
        for (index, arrival) in fixture.arrivals.enumerated() {
            var frame = try arrival.envelope()
            try check(frame.tag == 5 && !frame.terminal && frame.body.u64() == UInt64(index + 1),
                      "The interval delivered the wrong tick or reordered updates.")
        }
    }

    private static func storageCancelReuseTest() throws {
        let fixture = Fixture(builtIn: true)
        defer { fixture.close() }
        let key = "ServiceRequestsModelTests.storageCancelReuseTest"
        defer { SessionStorage.values.removeValue(forKey: key) }
        var body: [UInt8] = []
        Wire.putStr(&body, key)
        SessionStorage.values[key] = "old"
        fixture.start(1, 17, body: body)
        fixture.stop(1)
        SessionStorage.values[key] = "new"
        fixture.start(1, 17, body: body)

        // A marker in the same FIFO confirms both storage callbacks ran.
        var drained = false
        MainActorFIFO.shared.post { drained = true }
        try ServiceTableTests.wait { drained }
        try check(fixture.arrivals.count == 1, "Expected exactly one completed storage response.")
        var frame = try fixture.arrivals[0].envelope()
        try check(frame.tag == 3 && frame.terminal && frame.body.raw(frame.body.remaining) == Array("new".utf8),
                  "The cancelled read answered the reused id.")
        try check(fixture.host.request(1) == nil, "The final response left a request in flight.")
    }

    private static func jobFilesRaceCancelTest() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.start(1, 8)
        try fixture.post(1, tag: 10, terminal: true, handles: 2)
        try fixture.receive(tag: 10)
        try check(fixture.host.pageHandles.liveCount == 2, "The job did not mint two file handles.")
        let old = try require(fixture.host.request(1), "The job closed before delivering its frame.")
        fixture.stop(1)
        try check(fixture.host.pageHandles.liveCount == 0, "Cancellation leaked the two unsent handles.")
        try fixture.post(1, tag: 10, terminal: true, handles: 2, epoch: old.sequence)
        try fixture.receive(tag: 10)
        fixture.turn()
        try check(fixture.arrivals.isEmpty && fixture.host.pageHandles.liveCount == 0,
                  "A cancelled job reached the engine or kept its file handles.")
    }

    private static func teardownMixedInFlightTest() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.start(1, 3)
        fixture.start(2, 4)
        fixture.start(3, 1)
        try fixture.submit(fixture.source(1, tag: 5, terminal: true))
        try fixture.submit(fixture.source(2, tag: 16, terminal: false, handles: 2))
        try fixture.post(3, tag: 26, terminal: false)
        fixture.teardown()
        try fixture.receive(tag: 26)
        fixture.turn()
        fixture.start(1, 3)
        try check(fixture.arrivals.isEmpty && fixture.host.pageHandles.liveCount == 0 &&
                  (1...3).allSatisfy { fixture.host.request($0) == nil },
                  "Teardown left a frame, handle, or request live.")
    }

    private static func seededWalk() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        var seed: UInt64 = 26
        func choose(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % bound
        }
        var expected: [ItfValue] = []
        let ids = (1...UInt32(handleCapacity / 2)).map { $0 }
        for _ in 0..<8 {
            var frames: [Frame] = []
            for id in ids {
                fixture.start(id, 8)
                let frame = try fixture.source(id, tag: 10, terminal: true, handles: 2)
                frames.append(frame)
                fixture.submit(frame)
            }
            try check(fixture.host.pageHandles.liveCount == handleCapacity, "The full job queue did not own every handle slot.")
            let reused = ids[choose(ids.count)]
            var dropped: Set<UInt32> = [reused]
            for id in ids where id != reused && choose(3) == 0 {
                dropped.insert(id)
                fixture.stop(id)
            }
            try check(fixture.host.pageHandles.liveCount == 2 * (ids.count - dropped.count + 1),
                      "A cancelled job kept an unsent handle.")
            fixture.turn(reusing: reused, kind: 8)
            expected += frames.filter { !dropped.contains($0.request.id) }.map(\.value)
            try check(try fixture.log() == expected, "The engine's final frames differed from the surviving job order.")
            try check(fixture.host.pageHandles.liveCount == 0, "The completed batch kept a stale handle.")
            fixture.stop(reused)
        }
    }
}
