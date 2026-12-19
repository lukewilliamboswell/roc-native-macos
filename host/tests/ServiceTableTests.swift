import AppKit

@MainActor
enum ServiceTableTests {
    private final class Probe: ServiceHandler {
        let kinds: [UInt16]
        init(_ kind: UInt16) { kinds = [kind] }
        func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}
    }

    private final class SpecProbe: ServiceHandler {
        let kinds: [UInt16] = [24]
        var lines: [SpecSteps.Line] = []
        let result: Host.Performed

        init(_ result: Host.Performed = .next) { self.result = result }

        func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}

        func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
            guard line.verb == "test-service" else { return nil }
            lines.append(line)
            return result
        }
    }

    private final class LifecycleProbe: ServiceHandler {
        let kinds: [UInt16]
        let onCancel: (UInt32) -> Bool
        let onTeardown: () -> Void

        init(_ kind: UInt16, cancel: @escaping (UInt32) -> Bool, teardown: @escaping () -> Void) {
            kinds = [kind]
            onCancel = cancel
            onTeardown = teardown
        }

        func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}
        func cancel(_ id: UInt32) -> Bool { onCancel(id) }
        func teardown() { onTeardown() }
    }

    private final class QueuedHandleProbe: ServiceHandler {
        let kinds: [UInt16] = [600]
        unowned let host: Host
        let resource: ReleaseProbe

        init(_ host: Host, _ resource: ReleaseProbe) {
            self.host = host
            self.resource = resource
        }

        func start(id: UInt32, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
            guard r.u8() == 1 else { return }
            let box = host.pageHandles.mint(resource, as: .file)!
            host.answer(host.request(id)!, tag: 600, [25], handles: [box], last: true)
        }
    }

    private final class ReleaseProbe: HeldResource {
        var releasedCount = 0
        func released() { releasedCount += 1 }
    }

    struct Frame: Equatable {
        let id: UInt32
        let bytes: [UInt8]
        var handles: [UInt64] = []
    }

    private(set) static var received: [Frame] = []
    private static var laterEventResults: EngineStubResults?

    static func recording(_ services: ServiceRegistry = .builtIn,
                          firstEventBatch: [UInt8] = [],
                          configure: (inout EngineStubResults) -> Void = { _ in },
                          _ body: (Host) throws -> Void) throws {
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { node, handler, list in
            MainActor.assumeIsolated {
                if node == Wire.effectNode { ServiceTableTests.received.append(Frame(id: handler, bytes: list.bytes)) }
                // The stub already copied this turn's result before the callback.
                if let later = ServiceTableTests.laterEventResults {
                    roc_test_engine_set_results(later)
                    ServiceTableTests.laterEventResults = nil
                }
            }
            list.releaseBytes()
        }
        stub.handlesCall = { node, handler, record, handles in
            MainActor.assumeIsolated {
                let boxes = handles.elements!.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
                let tokens = (0..<handles.length).map { RocBoxU64.value(of: boxes[$0]) }
                if node == Wire.effectNode { ServiceTableTests.received.append(Frame(id: handler, bytes: record.bytes, handles: tokens)) }
                for index in 0..<handles.length {
                    rocDealloc(RocBoxU64.allocation(of: boxes[index]), RocBoxU64.alignment)
                }
                rocDealloc(handles.elements! - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
            }
            record.releaseBytes()
        }
        configure(&stub)
        let first = RocList.ownedBytes(firstEventBatch)
        if !firstEventBatch.isEmpty {
            laterEventResults = stub
            stub.event.cmds = first
        }
        roc_test_engine_set_results(stub)
        let host = makeHost(services)
        defer {
            host.stop()
            roc_test_engine_reset()
            stub.keys.releaseBytes()
            first.releaseBytes()
            laterEventResults = nil
            received.removeAll()
        }
        host.start()
        try body(host)
    }

    static func wait(until done: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        try check(done(), "The main actor did not deliver the expected service frames.")
    }

    private static func str(_ value: String) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putStr(&bytes, value)
        return bytes
    }

    static func makeHost(_ services: ServiceRegistry = .builtIn) -> Host {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return Host(window: window, services: services)
    }

    static func effect(_ id: UInt32, kind: UInt16, progressMS: UInt32 = 0,
                       handles: [UInt64] = [], body: [UInt8] = []) -> [UInt8] {
        var bytes: [UInt8] = [32]
        Wire.putU32(&bytes, id)
        Wire.putU16(&bytes, kind)
        Wire.putU32(&bytes, progressMS)
        return bytes + operands(handles, body)
    }

    static func command(_ kind: UInt16, handles: [UInt64] = [], body: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [33]
        Wire.putU16(&bytes, kind)
        return bytes + operands(handles, body)
    }

    private static func operands(_ handles: [UInt64], _ body: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putU32(&bytes, UInt32(handles.count))
        for handle in handles { Wire.putU64(&bytes, handle) }
        Wire.putU32(&bytes, UInt32(body.count))
        return bytes + body
    }

    static func cancel(_ id: UInt32) -> [UInt8] {
        var bytes: [UInt8] = [14]
        Wire.putU32(&bytes, id)
        return bytes
    }

    private static let dispatchCases: [Case] = [
        Case("ServiceTableTests.builtInKindsAndHolds") {
            let host = makeHost()
            defer { host.retire() }
            let kinds: [UInt16] = [1, 2, 3, 4, 8, 11, 13, 14, 16, 17, 22, 102, 103, 104, 105, 106, 107, 340, 341, 342, 343]
            try check(host.serviceTable.handlers.count == 7, "Expected all seven built-in services.")
            try check(host.serviceTable.handlers.flatMap { $0.kinds }.sorted() == kinds, "Each kind should have exactly one handler.")
            try check(host.serviceTable.keys.sorted() == kinds, "The dispatch table must contain every kind.")
            let held = kinds.filter { host.serviceTable[$0]?.holds($0) == true }
            try check(held == [1, 3, 4], "Only HTTP, timers and intervals should be held.")
            let serviceKinds = host.serviceTable.handlers.map { $0.kinds[0] }
            try check(serviceKinds == [3, 11, 8, 340, 1, 2, 16], "The services were not registered in dispatch order.")
            let teardownKinds = host.serviceTable.teardownHandlers.map { $0.kinds[0] }
            try check(teardownKinds == [3, 1, 11, 8, 340, 2, 16], "The services were not arranged in teardown order.")
            try check(SurfaceSources.shared.source("audio.waveform") != nil, "Audio did not register its sources.")
            host.retire()
            try check(SurfaceSources.shared.source("audio.waveform") == nil, "Audio sources outlived teardown.")
        },
        Case("ServiceTableTests.unknownKind", fatalMessage: "effect kind 99 is not supported by this host") {
            let host = makeHost(ServiceRegistry())
            host.apply([0] + effect(1, kind: 99), layout: false)
        },
        Case("ServiceTableTests.duplicateKind", fatalMessage: "effect kind 3 has more than one service handler") {
            var services = ServiceRegistry()
            services.register { _ in Probe(3) }
            services.register { _ in Probe(3) }
            _ = makeHost(services)
        },
        Case("ServiceTableTests.specSetupAndStep") {
            let fallback = Probe(23), probe = SpecProbe()
            var services = ServiceRegistry()
            services.register { _ in fallback }
            services.register { _ in probe }
            let host = makeHost(services)
            defer { host.retire() }
            let steps = SpecSteps("roc-spec 1\n0\ttest-service\tsetup\n1\ttest-service\tstep")
            try check(fallback.specStep(steps.lines[0], host: host) == nil, "The default hook must decline the verb.")
            host.drive(steps)
            guard case .next = host.perform(steps.lines[1]) else {
                throw CheckFailure(message: "The service hook did not handle the step.", file: #filePath, line: #line)
            }
            try check(probe.lines.map { $0.fields } == [["setup"], ["step"]], "The registered handler must see both lines in order.")
        },
        Case("ServiceTableTests.setupFailure", fatalMessage: "spec input: invalid configuration") {
            var services = ServiceRegistry()
            services.register { _ in SpecProbe(.failed("invalid configuration", nil)) }
            makeHost(services).drive(SpecSteps("roc-spec 1\n0\ttest-service"))
        },
        Case("ServiceTableTests.setupRejectsStepOutcome", fatalMessage: "spec input: setup test-service returned a step-only result") {
            var services = ServiceRegistry()
            services.register { _ in SpecProbe(.wait(100)) }
            makeHost(services).drive(SpecSteps("roc-spec 1\n0\ttest-service"))
        },
        Case("ServiceTableTests.heldTimerCancelsBeforeLiveHandlers") {
            let host = makeHost()
            defer { host.retire() }
            host.drive(SpecSteps("roc-spec 1"))
            host.apply([0] + effect(31, kind: 3, body: [25, 0, 0, 0]), layout: false)
            let held = try require(host.held?.issued.first, "Timer was not held by the spec.")
            try check(held.id == 31 && held.ms == 25 && held.state == .pending, "The held request did not match the timer.")
            let live = Timer(timeInterval: 25, repeats: false) { _ in }
            host.timers[31] = live
            host.apply([0, 14, 31, 0, 0, 0], layout: false)
            try check(held.state == .cancelled, "CANCEL did not mark the held request.")
            try check(host.timers[31] === live && live.isValid, "CANCEL should stop after claiming the held request.")
        },
    ]

    private static let commandCases: [Case] = [
        Case("ServiceTableTests.commandsUseBoundedBodies") {
            let host = makeHost()
            defer { host.retire() }
            let key = "test session"
            defer { SessionStorage.values.removeValue(forKey: key) }
            var pair: [UInt8] = []
            Wire.putStr(&pair, key)
            Wire.putStr(&pair, "Hello")
            var title: [UInt8] = []
            Wire.putStr(&title, "Next command")
            host.apply([0] + command(104, body: pair) + command(106, body: title), layout: false)
            try check(SessionStorage.values[key] == "Hello", "The session write did not decode key and value in order.")
            try check(host.primaryWindow.window.title == "Next command", "The next command did not start after the scoped body.")
            var remove: [UInt8] = []
            Wire.putStr(&remove, key)
            host.apply([0] + command(105, body: remove), layout: false)
            try check(SessionStorage.values[key] == nil, "The session remove command did not remove the key.")
        },
        Case("ServiceTableTests.truncatedBody", fatalMessage: "command stream truncated") {
            makeHost().apply([0] + Array(command(106, body: str("title")).dropLast()), layout: false)
        },
        Case("ServiceTableTests.trailingBodyBytes", fatalMessage: "service command kind 106 has trailing bytes") {
            makeHost().apply([0] + command(106, body: str("title") + [0]), layout: false)
        },
        Case("ServiceTableTests.unknownHandle", fatalMessage: "a service names unknown handle token 77") {
            makeHost().apply([0] + effect(1, kind: 14, handles: [77], body: []), layout: false)
        },
    ]

    private static let requestCases: [Case] = [
        Case("ServiceTableTests.storageCancelReuse") {
            try recording { host in
                var batch: [UInt8] = [0]
                batch += command(104, body: str("old") + str("stale"))
                batch += command(104, body: str("new") + str("current"))
                batch += effect(21, kind: 17, body: str("old"))
                batch += cancel(21)
                batch += effect(21, kind: 17, body: str("new"))
                host.apply(batch, layout: false)
                defer {
                    SessionStorage.values.removeValue(forKey: "old")
                    SessionStorage.values.removeValue(forKey: "new")
                }
                try check(received.isEmpty, "A storage read answered within its batch.")
                try wait { host.request(21) == nil }
                let expected: [UInt8] = [32, 1, 3, 0, 0, 0, 0, 0, 7, 0, 0, 0] + Array("current".utf8)
                try check(received == [Frame(id: 21, bytes: expected)], "A cancelled read answered the reused id.")
            }
        },
        Case("ServiceTableTests.cancelReleasesQueuedHandlesAndDeliversNewRequest") {
            let resource = ReleaseProbe()
            var services = ServiceRegistry()
            services.register { QueuedHandleProbe($0, resource) }
            try recording(services) { host in
                var batch: [UInt8] = [0]
                batch += effect(7, kind: 600, body: [1])
                batch += cancel(7)
                batch += effect(7, kind: 600, body: [0])
                host.apply(batch, layout: false)
                try check(resource.releasedCount == 1 && host.pageHandles.liveCount == 0 && received.isEmpty,
                          "The cancelled frame kept a handle or reached the engine.")
                let current = try require(host.request(7), "The new request did not start.")
                let box = try require(host.pageHandles.mint(resource, as: .file), "The released slot did not become available.")
                let token = RocBoxU64.value(of: box)
                host.answer(current, tag: 600, [99], handles: [box], last: true)
                host.answer(current, tag: 600, [100], last: true)
                let expected: [UInt8] = [32, 1, 88, 2, 1, 0, 0, 0, 1, 0, 0, 0, 99]
                try check(received == [Frame(id: 7, bytes: expected, handles: [token])],
                          "The current frame did not reach the handles entry exactly once.")
                try check(resource.releasedCount == 2 && host.pageHandles.liveCount == 0,
                          "The ABI did not transfer ownership of the new handle.")
            }
        },
        Case("ServiceTableTests.teardownDropsQueuedHandlesAndLateFrame") {
            let resource = ReleaseProbe()
            var services = ServiceRegistry()
            services.register { QueuedHandleProbe($0, resource) }
            try recording(services) { host in
                host.apply([0] + effect(7, kind: 600, body: [1]), layout: false)
                let old = try require(host.request(7), "The request did not start.")
                let late = try require(host.pageHandles.mint(resource, as: .file), "Could not mint a late handle.")
                host.teardownEffects()
                try check(resource.releasedCount == 1 && host.turnQueue.queued.isEmpty, "Teardown kept a queued frame.")
                host.answer(old, tag: 600, [], handles: [late], last: true)
                host.drain()
                try check(received.isEmpty && resource.releasedCount == 2 && host.pageHandles.liveCount == 0,
                          "A late frame survived teardown or leaked its handle.")
            }
        },
    ]

    private static let answerCases: [Case] = [
        Case("ServiceTableTests.heldHttpProgressAndTerminal") {
            try recording { host in
                host.drive(SpecSteps("roc-spec 1"))
                var req = str("GET") + str("https://example.test/")
                Wire.putU32(&req, 0)
                req += str("")
                Wire.putU32(&req, 0)
                req += [1, 1]
                host.apply([0] + effect(6, kind: 1, progressMS: 16, body: req), layout: false)
                for raw in ["1\thttp-progress\t1\tdownload\t2\t10", "2\thttp-progress\t1\tdownload\t7\tunknown",
                            "3\tfail-http\ttimeout", "4\trun-effect\t1"] {
                    let line = SpecSteps("roc-spec 1\n" + raw).lines[0]
                    guard case .next = host.perform(line) else {
                        throw CheckFailure(message: "A held HTTP step failed: \(line.verb).", file: #filePath, line: #line)
                    }
                }
                let prefix: [UInt8] = [32, 0, 26, 0, 0, 0, 0, 0, 18, 0, 0, 0]
                let first: [UInt8] = [2, 2, 0, 0, 0, 0, 0, 0, 0, 1, 10, 0, 0, 0, 0, 0, 0, 0]
                let second: [UInt8] = [2, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
                let terminal: [UInt8] = [32, 1, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0]
                try check(received == [Frame(id: 6, bytes: prefix + first), Frame(id: 6, bytes: prefix + second),
                                       Frame(id: 6, bytes: terminal)] && host.request(6) == nil,
                          "The progress frames and terminal timeout did not arrive in protocol order.")
            }
        },
        Case("ServiceTableTests.httpTaskCallbacksAfterIDReuse") {
            try recording { host in
                let id: UInt32 = 17
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }

                // The invalid URL goes through the production decoder and
                // registers a flight without starting a transfer. Give each
                // flight a different, suspended task for its delegate callbacks.
                var body = str("GET") + str("invalid URL")
                Wire.putU32(&body, 0)
                body += str("")
                Wire.putU32(&body, 0)
                body += [1, 1]
                let batch = [UInt8(0)] + effect(id, kind: 1, progressMS: 16, body: body)
                let url = URL(string: "https://example.invalid/")!
                @MainActor func issue() throws -> (HttpFlight, URLSessionTask, ServiceRequest) {
                    host.apply(batch, layout: false)
                    let flight = try require(host.flights[id], "The HTTP flight did not start.")
                    try check(flight.task == nil, "The invalid URL started a transfer.")
                    let task = session.dataTask(with: url)
                    flight.task = task
                    let request = try require(host.request(id), "The HTTP request was not registered.")
                    return (flight, task, request)
                }

                let (_, staleTask, old) = try issue()
                host.apply([0] + cancel(id), layout: false)
                let (flight, task, current) = try issue()
                try check(current != old && task !== staleTask, "The test did not create distinct requests and tasks.")

                let staleProgress = httpProgress(direction: 2, done: 100, total: nil)
                let staleFinish = HttpFailure("stale completion").payload
                host.progressHttp(id: id, task: staleTask, staleProgress)
                host.finishHttp(id: id, task: staleTask, staleFinish)
                try check(flight.latest == nil && flight.sample == nil, "Stale progress started a sampler for the new request.")
                try check(host.request(id) == current && received.isEmpty, "A stale completion closed the new request.")

                let progress = httpProgress(direction: 2, done: 3, total: 5)
                host.progressHttp(id: id, task: task, progress)
                let timer = try require(flight.sample, "Current progress did not start a sampler.")
                host.progressHttp(id: id, task: staleTask, staleProgress)
                timer.fire()
                let update = Wire.serviceAnswer(tag: 26, Array(progress.dropFirst()), handleCount: 0, last: false)
                try check(received == [Frame(id: id, bytes: update)] && host.request(id) == current,
                          "The current request did not receive its own non-final progress.")

                let finish = HttpFailure("current completion").payload
                host.finishHttp(id: id, task: task, finish)
                let final = Wire.serviceAnswer(tag: 2, Array(finish.dropFirst()), handleCount: 0, last: true)
                var expected = [Frame(id: id, bytes: update), Frame(id: id, bytes: final)]
                try check(received == expected && host.request(id) == nil, "The current task did not complete its request.")

                let (expiring, expiringTask, _) = try issue()
                host.progressHttp(id: id, task: expiringTask, progress)
                let pending = try require(expiring.sample, "The expiring request did not queue a sample.")
                host.expireHttp(id: id)
                pending.fire()
                host.finishHttp(id: id, task: expiringTask, finish)
                let timeout = Wire.serviceAnswer(tag: 7, [], handleCount: 0, last: true)
                expected.append(Frame(id: id, bytes: timeout))
                try check(received == expected && host.request(id) == nil && host.flights[id] == nil,
                          "Timeout did not close the request or allowed a late callback.")
            }
        },
        Case("ServiceTableTests.workerInternalFault", unsafeUnwind: .workerLongJump) {
            registerWorkers()
            defer { workerRuntimeHooks = nil }
            try recording(configure: { $0.workCall = roc_test_worker_internal_fault }) { host in
                var body = str("test/internal-fault")
                Wire.putU32(&body, 0)
                Wire.putU32(&body, 0)
                Wire.putU32(&body, 0)
                body += [1, 0]
                host.apply([0] + effect(9, kind: 8, body: body), layout: false)
                try wait { host.request(9) == nil }
                let expected: [UInt8] = [32, 1, 11, 0, 0, 0, 0, 0, 1, 0, 0, 0, 8]
                try check(received == [Frame(id: 9, bytes: expected)], "The worker did not answer with fault class 8.")
            }
        },
    ]

    private static let lifecycleCases: [Case] = [
        Case("ServiceTableTests.lifecycleOrder") {
            var events: [String] = []
            var services = ServiceRegistry()
            services.register(teardownOrder: 1) { _ in
                LifecycleProbe(23, cancel: { _ in events.append("cancel first"); return false },
                               teardown: { events.append("teardown first") })
            }
            services.register(teardownOrder: 0) { _ in
                LifecycleProbe(24, cancel: { _ in events.append("cancel second"); return true },
                               teardown: { events.append("teardown second") })
            }
            services.register { _ in
                LifecycleProbe(25, cancel: { _ in events.append("cancel third"); return true },
                               teardown: { events.append("teardown third") })
            }
            let host = makeHost(services)
            host.apply([0] + effect(42, kind: 24) + cancel(42), layout: false)
            host.cancelEffect(id: 42)
            host.retire()
            host.retire()
            try check(events == ["cancel second", "teardown second", "teardown first", "teardown third"],
                      "Cancellation must stop at the owner, and teardown must visit every handler once in its own order.")
        },
    ]

    private static let legacyCases = [UInt8(13), 15, 16, 17, 19, 20, 27].map { opcode in
        Case("ServiceTableTests.rejectsLegacyOpcode\(opcode)", fatalMessage: "command \(opcode) is not supported by this host") {
            makeHost().apply([0, opcode], layout: false)
        }
    }

    static let cases = dispatchCases + commandCases + requestCases + answerCases + lifecycleCases + legacyCases
}
