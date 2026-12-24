import AppKit
import EngineStub
@testable import HostCore
@testable import HostCoreTests
@testable import HostDrawing
@testable import HostHttp
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost

@MainActor
enum ServiceTableTests {
    private final class Probe: ServiceHandler {
        let kinds: [ServiceKind]
        init(_ kind: UInt16) { kinds = [.byItself(kind)] }
        func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}
    }

    private final class SpecProbe: ServiceHandler {
        let kinds: [ServiceKind] = [.byItself(24)]
        var lines: [SpecSteps.Line] = []
        let result: Host.Performed

        init(_ result: Host.Performed = .next) { self.result = result }

        func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}

        func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
            guard line.verb == "test-service" else { return nil }
            lines.append(line)
            return result
        }
    }

    private final class LifecycleProbe: ServiceHandler {
        let kinds: [ServiceKind]
        let onCancel: (UInt64) -> Bool
        let onTeardown: () -> Void

        init(_ kind: UInt16, cancel: @escaping (UInt64) -> Bool, teardown: @escaping () -> Void) {
            kinds = [.byItself(kind)]
            onCancel = cancel
            onTeardown = teardown
        }

        func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {}
        func cancel(_ id: UInt64) -> Bool { onCancel(id) }
        func teardown() { onTeardown() }
    }

    private final class QueuedHandleProbe: ServiceHandler {
        let kinds: [ServiceKind] = [.byItself(13)]
        let context: ServiceContext
        let resource: ReleaseProbe

        init(_ context: ServiceContext, _ resource: ReleaseProbe) {
            self.context = context
            self.resource = resource
        }

        func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
            guard r.u8() == 1 else { return }
            let box = context.pageHandles.mint(resource.held, as: .file)!
            context.answer(context.requests[id]!.request, tag: 600, [25], handles: [box], last: true)
        }
    }

    /// Counts how often a table lets a file go. Its holders share it, so each
    /// handle has an object of its own here.
    private final class ReleaseProbe {
        private final class Held: HostResource {
            let probe: ReleaseProbe

            init(_ probe: ReleaseProbe) { self.probe = probe }
            deinit { probe.releasedCount += 1 }
        }

        private(set) var releasedCount = 0
        var held: HostResource { Held(self) }
    }

    struct Frame: Equatable {
        let id: UInt64
        let bytes: [UInt8]
        var handles: [UInt64] = []
    }

    private(set) static var received: [Frame] = []
    /// Whether `received` leaves out what a node was sent, such as a drop.
    static var answersOnly = true
    private static var laterEventResults: EngineStubResults?

    /// Free the handles of an event, as Roc does once nothing holds them.
    static func letGo(of handles: RocList) {
        guard let elements = handles.elements else { return }
        let boxes = elements.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
        for index in 0..<handles.length { rocDealloc(RocBoxU64.allocation(of: boxes[index]), RocBoxU64.alignment) }
        rocDealloc(elements - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
    }

    static func recording(_ services: ServiceRegistry = .builtIn,
                          grants: GrantTable? = nil,
                          firstEventBatch: [UInt8] = [],
                          spec: SpecSteps? = nil,
                          configure: (inout EngineStubResults) -> Void = { _ in },
                          _ body: (Host) throws -> Void) throws {
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { node, handler, list in
            MainActor.assumeIsolated {
                if node == Wire.effectNode || !ServiceTableTests.answersOnly { ServiceTableTests.received.append(Frame(id: UInt64(handler), bytes: list.bytes)) }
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
                let boxes = handles.elements?.assumingMemoryBound(to: UnsafeMutableRawPointer.self)
                let tokens = (0..<handles.length).map { RocBoxU64.value(of: boxes![$0]) }
                if node == Wire.effectNode || !ServiceTableTests.answersOnly { ServiceTableTests.received.append(Frame(id: UInt64(handler), bytes: record.bytes, handles: tokens)) }
                ServiceTableTests.letGo(of: handles)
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
        let host = makeHost(services, grants: grants)
        defer {
            host.stop()
            roc_test_engine_reset()
            stub.keys.releaseBytes()
            first.releaseBytes()
            laterEventResults = nil
            received.removeAll()
            answersOnly = true
        }
        if let spec { host.drive(spec) }
        host.start()
        try body(host)
    }

    private static func str(_ value: String) -> [UInt8] {
        var bytes: [UInt8] = []
        Wire.putStr(&bytes, value)
        return bytes
    }

    static func makeHost(_ services: ServiceRegistry = .builtIn, grants: GrantTable? = nil) -> Host {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        if let grants { return Host(window: window, services: services, grants: grants) }
        return Host(window: window, services: services)
    }

    static func effect(_ id: UInt64, kind: UInt16, progressMS: UInt32 = 0,
                       handles: [UInt64] = [], body: [UInt8] = []) -> [UInt8] {
        var bytes: [UInt8] = [32]
        Wire.putU64(&bytes, id)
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

    static func cancel(_ id: UInt64) -> [UInt8] {
        var bytes: [UInt8] = [14]
        Wire.putU64(&bytes, id)
        return bytes
    }

    private static let dispatchCases: [Case] = [
        Case("ServiceTableTests.builtInKindsAndHolds") {
            let host = makeHost()
            defer { host.retire() }
            let kinds: [UInt16] = [1, 2, 3, 4, 8, 12, 13, 14, 16, 17, 19, 22, 59, 60, 61, 62, 63, 64, 65, 102, 103, 104, 105, 184, 185, 202, 203, 204, 216, 224, 228, 229, 230, 231, 232, 233, 261, 340, 341, 342, 343]
            try check(host.serviceTable.handlers.count == 13, "Expected all core and granted service handlers.")
            try check(host.serviceTable.handlers.flatMap { $0.kinds.map(\.number) }.sorted() == kinds, "Each kind should have exactly one handler.")
            try check(host.serviceTable.personKinds == [59, 60, 65, 203, 216], "Only the panels for files, prints and Quick Look wait for a person here.")
            try check(host.serviceTable.keys.sorted() == kinds, "The dispatch table must contain every kind.")
            let held = kinds.filter { host.serviceTable[$0]?.holds($0) == true }
            try check(held == [1, 3, 4, 12], "Only HTTP, timers and intervals should be held.")
            let serviceKinds = host.serviceTable.handlers.map { $0.kinds[0].number }
            try check(serviceKinds == [3, 13, 19, 228, 216, 203, 2, 16, 231, 224, 8, 340, 1], "The services were not registered in dispatch order.")
            let teardownKinds = host.serviceTable.teardownHandlers.map { $0.kinds[0].number }
            try check(teardownKinds == [3, 1, 13, 8, 340, 19, 228, 216, 203, 2, 16, 231, 224], "The services were not arranged in teardown order.")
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
        Case("ServiceTableTests.poolLargerThanTheRuntime", fatalMessage: "spec input: pool takes a count from 1 to 31") {
            makeHost().drive(SpecSteps("roc-spec 1\n0\tpool\t32"))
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
            try check(host.liveTimerCount == 0, "A held timer created a live task.")
            host.apply([0] + cancel(31), layout: false)
            try check(held.state == .cancelled, "CANCEL did not mark the held request.")
            try check(host.request(31) == nil, "CANCEL left the held request in flight.")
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
            var remove: [UInt8] = []
            Wire.putStr(&remove, key)
            host.apply([0] + command(105, body: remove) + command(104, body: pair), layout: false)
            try check(SessionStorage.values[key] == "Hello", "The write did not decode key and value after the scoped remove command.")
        },
        Case("ServiceTableTests.truncatedBody", fatalMessage: "command stream truncated") {
            makeHost().apply([0] + Array(command(105, body: str("session key")).dropLast()), layout: false)
        },
        Case("ServiceTableTests.trailingBodyBytes", fatalMessage: "service command kind 105 has trailing bytes") {
            makeHost().apply([0] + command(105, body: str("session key") + [0]), layout: false)
        },
        Case("ServiceTableTests.retiredTitleCommand", fatalMessage: "service command kind 106 is not supported by this host") {
            makeHost().apply([0] + command(106, body: str("title")), layout: false)
        },
        Case("ServiceTableTests.unknownHandle", fatalMessage: "a service names unknown handle token 77") {
            makeHost().apply([0] + effect(1, kind: 14, handles: [77], body: []), layout: false)
        },
    ]

    private static let requestCases: [Case] = [
        // The largest id that the engine gives, and one whose low half is small.
        Case("ServiceTableTests.idsOfMoreThan32Bits") {
            let ids: [UInt64] = [1 << 32 | 1, 1 << 53 - 1]
            try recording(configure: {
                $0.answerCall = { id, record, _ in
                    MainActor.assumeIsolated { ServiceTableTests.received.append(Frame(id: id, bytes: [])) }
                    record.releaseBytes()
                }
            }) { host in
                host.apply([0] + effect(ids[0], kind: 17, body: str("a")) + effect(ids[0] + 1, kind: 17, body: str("b"))
                               + effect(ids[1], kind: 17, body: str("c")) + cancel(ids[0] + 1), layout: false)
                try check(host.request(1) == nil && host.request(ids[0] + 1) == nil, "An id lost its high half.")
                try MainLoop.wait { host.request(ids[1]) == nil }
                try check(received.map(\.id) == ids, "The answers went to \(received.map(\.id)).")
            }
        },
        Case("ServiceTableTests.storageCancelReplace") {
            try recording { host in
                var batch: [UInt8] = [0]
                batch += command(104, body: str("old") + str("stale"))
                batch += command(104, body: str("new") + str("current"))
                batch += effect(21, kind: 17, body: str("old"))
                batch += cancel(21)
                batch += effect(22, kind: 17, body: str("new"))
                host.apply(batch, layout: false)
                defer {
                    SessionStorage.values.removeValue(forKey: "old")
                    SessionStorage.values.removeValue(forKey: "new")
                }
                try check(received.isEmpty, "A storage read answered within its batch.")
                try MainLoop.wait { host.request(22) == nil }
                let expected: [UInt8] = [32, 1, 3, 0, 0, 0, 0, 0, 7, 0, 0, 0] + Array("current".utf8)
                try check(received == [Frame(id: 22, bytes: expected)], "A cancelled read answered the next request.")
            }
        },
        Case("ServiceTableTests.cancelReleasesQueuedHandlesAndDeliversNewRequest") {
            let resource = ReleaseProbe()
            var services = ServiceRegistry()
            services.register { QueuedHandleProbe($0, resource) }
            try recording(services) { host in
                var batch: [UInt8] = [0]
                batch += effect(7, kind: 13, body: [1])
                batch += cancel(7)
                batch += effect(8, kind: 13, body: [0])
                host.apply(batch, layout: false)
                Closes.waitForFiles()
                try check(resource.releasedCount == 1 && host.pageHandles.liveCount == 0 && received.isEmpty,
                          "The cancelled frame kept a handle or reached the engine.")
                let current = try require(host.request(8), "The new request did not start.")
                let box = try require(host.pageHandles.mint(resource.held, as: .file), "The released slot did not become available.")
                let token = RocBoxU64.value(of: box)
                host.answer(current, tag: 600, [99], handles: [box], last: true)
                host.answer(current, tag: 600, [100], last: true)
                let expected: [UInt8] = [32, 1, 88, 2, 1, 0, 0, 0, 1, 0, 0, 0, 99]
                try check(received == [Frame(id: 8, bytes: expected, handles: [token])],
                          "The current frame did not reach the handles entry exactly once.")
                Closes.waitForFiles()
                try check(resource.releasedCount == 2 && host.pageHandles.liveCount == 0,
                          "The ABI did not transfer ownership of the new handle.")
            }
        },
        Case("ServiceTableTests.teardownDropsQueuedHandlesAndLateFrame") {
            let resource = ReleaseProbe()
            var services = ServiceRegistry()
            services.register { QueuedHandleProbe($0, resource) }
            try recording(services) { host in
                host.apply([0] + effect(7, kind: 13, body: [1]), layout: false)
                let old = try require(host.request(7), "The request did not start.")
                let late = try require(host.pageHandles.mint(resource.held, as: .file), "Could not mint a late handle.")
                host.teardownEffects()
                try check(resource.releasedCount == 1 && host.turnQueue.queued.isEmpty, "Teardown kept a queued frame.")
                host.answer(old, tag: 600, [], handles: [late], last: true)
                host.drain()
                Closes.waitForFiles()
                try check(received.isEmpty && resource.releasedCount == 2 && host.pageHandles.liveCount == 0,
                          "A late frame survived teardown or leaked its handle.")
            }
        },
    ]

    private static let answerCases: [Case] = [
        Case("ServiceTableTests.heldHttpProgressAndTerminal") {
            try recording(HttpGrantTests.services(), grants: HttpGrantTests.table()) { host in
                host.drive(SpecSteps("roc-spec 1"))
                let req = HttpGrantTests.requestBody("https://example.test/")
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
        Case("ServiceTableTests.httpTaskCallbacksAfterACancel") {
            try recording(HttpGrantTests.services(), grants: HttpGrantTests.table()) { host in
                var id: UInt64 = 16
                let handler = try require(host.serviceTable[1] as? HttpService, "The host has no HTTP handler.")
                handler.transport.configuration = SilentServer.configuration
                let work = RequestCounts()
                host.requests.specWork = work
                let body = HttpGrantTests.requestBody("https://example.test/")
                @MainActor func issue() throws -> (HttpFlight, URLSessionTask, ServiceRequest) {
                    id += 1
                    host.apply([0] + effect(id, kind: 1, progressMS: 16, body: body), layout: false)
                    let flight = try require(handler.flights[id], "The HTTP flight did not start.")
                    let request = try require(host.request(id), "The HTTP request was not registered.")
                    return (flight, try require(flight.task, "The request has no task."), request)
                }

                let (stale, staleTask, old) = try issue()
                host.apply([0] + cancel(id), layout: false)
                let (flight, task, current) = try issue()
                try check(current != old && task !== staleTask, "The test did not create distinct requests and tasks.")

                @MainActor func report(_ flight: HttpFlight, _ report: ProgressReport) {
                    if flight.progress?.slot.put(report) == .first { handler.hasProgress(id: flight.request.id, task: flight.task) }
                }
                let staleFinish = HttpResult.failed(.connectionLost)
                report(stale, ProgressReport(done: 100, total: nil))
                handler.hasProgress(id: old.id, task: staleTask)
                handler.finishHttp(id: old.id, task: staleTask, staleFinish)
                try check(handler.reports.timer == nil, "Stale progress started a timer for the new request.")
                try check(host.request(id) == current && received.isEmpty, "A stale completion closed the new request.")

                let progress = ProgressReport(done: 3, total: 5)
                report(flight, ProgressReport(done: 2, total: 5))
                report(flight, progress)
                try check(handler.reports.timer != nil, "Current progress did not start a timer.")
                try MainLoop.wait { !received.isEmpty }
                let update = Wire.serviceAnswer(tag: 26, progress.body, handleCount: 0, last: false)
                try check(received == [Frame(id: id, bytes: update)] && host.request(id) == current,
                          "The current request did not receive its own non-final progress.")

                let finish = HttpResult.failed(.unreachable)
                report(flight, ProgressReport(done: 5, total: 5))
                handler.finishHttp(id: id, task: task, finish)
                let whole = Wire.serviceAnswer(tag: 26, ProgressReport(done: 5, total: 5).body, handleCount: 0, last: false)
                let final = Wire.serviceAnswer(tag: 2, [5], handleCount: 0, last: true)
                var expected = [Frame(id: id, bytes: update), Frame(id: id, bytes: whole), Frame(id: id, bytes: final)]
                try check(received == expected && host.request(id) == nil, "The current task did not complete its request.")

                let (expiring, expiringTask, _) = try issue()
                report(expiring, progress)
                let pending = try require(handler.reports.timer, "The report of the expiring request is not due.")
                let wakes = work.read().mainWake
                handler.expireHttp(id: id)
                try check(work.read().mainWake == wakes + 1, "The timeout is not one wake: \(work.read().mainWake - wakes).")
                try check(!pending.isValid && handler.reports.timer == nil, "The timer runs on for a request that has ended.")
                handler.finishHttp(id: id, task: expiringTask, finish)
                let timeout = Wire.serviceAnswer(tag: 7, [], handleCount: 0, last: true)
                expected += [Frame(id: id, bytes: update), Frame(id: id, bytes: timeout)]
                try check(received == expected && host.request(id) == nil && handler.flights[id] == nil,
                          "Timeout did not close the request or allowed a late callback.")
            }
        },
        Case("ServiceTableTests.workerInternalFault") {
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            try recording(configure: { $0.workCall = roc_test_worker_internal_fault }) { host in
                var body = str("test/internal-fault")
                Wire.putU32(&body, 0)
                Wire.putU32(&body, 0)
                Wire.putU32(&body, 0)
                Wire.putU32(&body, 0)
                body += [1, 1, 0]
                host.apply([0] + effect(9, kind: 8, body: body), layout: false)
                try MainLoop.wait { host.request(9) == nil }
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
                LifecycleProbe(2, cancel: { _ in events.append("cancel second"); return true },
                               teardown: { events.append("teardown second") })
            }
            services.register { _ in
                LifecycleProbe(25, cancel: { _ in events.append("cancel third"); return true },
                               teardown: { events.append("teardown third") })
            }
            let host = makeHost(services)
            host.apply([0] + effect(42, kind: 2) + cancel(42), layout: false)
            host.cancelEffect(id: 42)
            host.retire()
            host.retire()
            try check(events == ["cancel second", "teardown second", "teardown first", "teardown third"],
                      "Cancellation must stop at the owner, and teardown must visit every handler once in its own order.")
        },
    ]

    private static let legacyCases: [Case] = [UInt8(13), 15, 16, 17, 19, 20, 27].map { opcode in
        Case("ServiceTableTests.rejectsLegacyOpcode\(opcode)", fatalMessage: "command \(opcode) is not supported by this host") {
            makeHost().apply([0, opcode], layout: false)
        }
    }

    static let cases: [Case] = dispatchCases + commandCases + requestCases + answerCases + lifecycleCases + legacyCases
}
