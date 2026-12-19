import AppKit

@MainActor
enum ServiceTableTests {
    private final class Probe: ServiceHandler {
        let kinds: [UInt8]
        init(_ kind: UInt8) { kinds = [kind] }
        func start(id: UInt32, kind: UInt8, _ r: inout Reader) {}
    }

    private final class SpecProbe: ServiceHandler {
        let kinds: [UInt8] = [24]
        var lines: [SpecSteps.Line] = []
        let result: Host.Performed

        init(_ result: Host.Performed = .next) { self.result = result }

        func start(id: UInt32, kind: UInt8, _ r: inout Reader) {}

        func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
            guard line.verb == "test-service" else { return nil }
            lines.append(line)
            return result
        }
    }

    private final class LifecycleProbe: ServiceHandler {
        let kinds: [UInt8]
        let onCancel: (UInt32) -> Bool
        let onTeardown: () -> Void

        init(_ kind: UInt8, cancel: @escaping (UInt32) -> Bool, teardown: @escaping () -> Void) {
            kinds = [kind]
            onCancel = cancel
            onTeardown = teardown
        }

        func start(id: UInt32, kind: UInt8, _ r: inout Reader) {}
        func cancel(_ id: UInt32) -> Bool { onCancel(id) }
        func teardown() { onTeardown() }
    }

    private static func makeHost(_ services: ServiceRegistry = .builtIn) -> Host {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return Host(window: window, services: services)
    }

    static let cases: [Case] = [
        Case("ServiceTableTests.builtInKindsAndHolds") {
            let host = makeHost()
            defer { host.retire() }
            let kinds: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 14, 16, 17, 18, 20, 22]
            try check(host.handlers.count == 7, "Expected all seven built-in services.")
            try check(host.handlers.flatMap { $0.kinds }.sorted() == kinds, "Each kind should have exactly one handler.")
            try check(host.serviceTable.keys.sorted() == kinds, "The dispatch table must contain every kind.")
            let held = kinds.filter { host.serviceTable[$0]?.holds($0) == true }
            try check(held == [1, 3, 4], "Only HTTP, timers and intervals should be held.")
            let serviceKinds = host.handlers.map { $0.kinds[0] }
            try check(serviceKinds == [3, 11, 8, 9, 1, 2, 5], "The services were not registered in cancellation order.")
            let teardownKinds = host.teardownHandlers.map { $0.kinds[0] }
            try check(teardownKinds == [3, 1, 11, 8, 9, 2, 5], "The services were not arranged in teardown order.")
            try check(SurfaceSources.shared.source("audio.waveform") != nil, "Audio did not register its sources.")
            host.retire()
            try check(SurfaceSources.shared.source("audio.waveform") == nil, "Audio sources outlived teardown.")
        },
        Case("ServiceTableTests.unknownKind", fatalMessage: "effect kind 99 is not supported by this host") {
            let host = makeHost(ServiceRegistry())
            host.apply([0, 13, 1, 0, 0, 0, 99], layout: false)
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
            host.apply([0, 13, 31, 0, 0, 0, 3, 25, 0, 0, 0], layout: false)
            let effect = try require(host.held?.issued.first, "Timer was not held by the spec.")
            try check(effect.id == 31 && effect.ms == 25 && effect.state == .pending, "The held request did not match the timer.")
            let live = Timer(timeInterval: 25, repeats: false) { _ in }
            host.timers[31] = live
            host.apply([0, 14, 31, 0, 0, 0], layout: false)
            try check(effect.state == .cancelled, "CANCEL did not mark the held request.")
            try check(host.timers[31] === live && live.isValid, "CANCEL should stop after claiming the held request.")
        },
        Case("ServiceTableTests.unfiredSubscriptionsConsumeOperands") {
            let host = makeHost()
            defer { host.retire() }
            var batch: [UInt8] = [0, 13]
            Wire.putU32(&batch, 31)
            batch.append(16)
            Wire.putStr(&batch, "(prefers-color-scheme: dark)")
            batch.append(13)
            Wire.putU32(&batch, 32)
            batch.append(18)
            Wire.putStr(&batch, "key")
            batch.append(17)
            Wire.putStr(&batch, "Next command")
            host.apply(batch, layout: false)
            try check(host.primaryWindow.window.title == "Next command", "The next command did not start after the subscription operands.")
        },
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
            host.cancelEffect(id: 42)
            host.retire()
            host.retire()
            try check(events == ["cancel first", "cancel second", "teardown second", "teardown first", "teardown third"],
                      "Cancellation must stop at the owner, and teardown must visit every handler once in its own order.")
        },
    ]
}
