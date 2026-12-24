import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost

@MainActor
enum HostSplitTests {
    /// Counts how often a table lets a file go. Its holders share it, so each
    /// handle has an object of its own here.
    private final class ReleaseProbe {
        private final class Held: HostResource {
            let probe: ReleaseProbe

            init(_ probe: ReleaseProbe) { self.probe = probe }
            deinit { probe.releases += 1 }
        }

        private(set) var releases = 0
        var held: HostResource { Held(self) }
    }

    private final class SendDuringBatch: ServiceHandler {
        let kinds: [ServiceKind] = [.byItself(3)]
        private weak var host: Host?

        init(_ host: Host) { self.host = host }

        func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
            let event = HostSplitTests.fromBatch
            host?.send(event.node, event.handler, event.payload)
        }
    }

    private final class ResizeWindow: NSWindow {
        var onResize: (() -> Void)?

        override func setContentSize(_ size: NSSize) {
            super.setContentSize(size)
            let callback = onResize
            onResize = nil
            callback?()
        }
    }

    private final class SweepProbe: NSView {
        var moves = 0
        var onHit: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            moves += 1
            onHit?()
            return self
        }
    }

    private static func observeSweep(_ host: Host) throws -> SweepProbe {
        let content = try require(host.primaryWindow.window.contentView, "The window has no content view.")
        let probe = SweepProbe(frame: content.bounds)
        content.addSubview(probe)
        return probe
    }

    private static var events: [QueuedEvent] = []
    private static let fromBatch = QueuedEvent(node: 7, handler: 3, payload: [44])
    private static let fromLayout = QueuedEvent(node: 8, handler: 4, payload: [45])
    private static let nextSend = QueuedEvent(node: 9, handler: 5, payload: [55])
    private static let ack = QueuedEvent(node: UInt32.max, handler: 0, payload: [254])

    /// A synthesized native key needs a window number, which a deferred window lacks.
    static func makeHost(window: NSWindow? = nil, services: ServiceRegistry = ServiceRegistry(),
                         deferredWindow: Bool = true, nativeKeys: Bool = false) -> Host {
        let window = window ?? makeWindow(deferred: deferredWindow, nativeKeys: nativeKeys)
        window.isReleasedWhenClosed = false
        // A page may have a file button or a drop zone.
        return Host(window: window, services: services, grants: services.grants == .empty ? ServiceRegistry.files.grants : services.grants)
    }

    static func makeWindow(deferred: Bool = true, nativeKeys: Bool = false) -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 360, height: 200)
        return nativeKeys
            ? HostWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: deferred)
            : NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: deferred)
    }

    private static func withMountCallback(in window: NSWindow? = nil, _ test: (Host) throws -> Void) throws {
        // An ordinary native service callback during mount, then STARTUP_ACK.
        var stub = mountStub(batch: [0] + ServiceTableTests.effect(1, kind: 3) + [29])
        stub.eventCall = { node, handler, payload in
            MainActor.assumeIsolated {
                HostSplitTests.events.append(QueuedEvent(node: node, handler: handler, payload: payload.bytes))
            }
            payload.releaseBytes()
        }
        defer {
            stub.keys.releaseBytes()
            stub.`init`.cmds.releaseBytes()
            events.removeAll()
        }
        roc_test_engine_set_results(stub)
        var services = ServiceRegistry()
        services.register { _, window in SendDuringBatch(window.owner!.host!) }
        let host = makeHost(window: window, services: services)
        defer { host.stop() }
        try test(host)
    }

    static func mountStub(batch: [UInt8] = [], state: RocBox? = UnsafeMutableRawPointer(bitPattern: 1)) -> EngineStubResults {
        // The six required declaration sections, with no requested facts.
        let keys: [UInt8] = [
            2, 4, 0, 0, 0, 0, 0, 0, 0,
            6, 4, 0, 0, 0, 0, 0, 0, 0,
            10, 2, 0, 0, 0, 0, 0,
            11, 4, 0, 0, 0, 0, 0, 0, 0,
            12, 4, 0, 0, 0, 0, 0, 0, 0,
            14, 1, 0, 0, 0, 0,
        ]
        var stub = EngineStubResults()
        stub.keys = .ownedBytes(keys)
        stub.grantsCall = { .ownedBytes([0, 0, 0, 0, 0]) }
        stub.version = 28
        stub.`init` = InitForHost(cmds: .ownedBytes(batch), state: state, work: .empty)
        stub.event = EventForHost(cmds: .empty, state: state, work: .empty)
        stub.handles = HandlesForHost(cmds: .empty, state: state, work: .empty)
        return stub
    }

    static let cases: [Case] = [
        Case("HostSplitTests.rejectsLegacyProtocol", fatalMessage: "engine speaks protocol 23, this host speaks 28") {
            var stub = mountStub()
            stub.version = 23
            roc_test_engine_set_results(stub)
            makeHost().start()
        },
        Case("HostSplitTests.mountBatchDumpsWindow") {
            // Protocol 28: element 1 under the root, followed by its text.
            var batch: [UInt8] = [0, 8]
            for id: UInt32 in [1, 0, 0] { Wire.putU32(&batch, id) }
            batch.append(0)
            Wire.putStr(&batch, "")
            Wire.putStr(&batch, "ui-text")
            batch += [0, 12]
            Wire.putU32(&batch, 1)
            Wire.putStr(&batch, "Mounted from Roc")
            let stub = mountStub(batch: batch)
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            let host = makeHost()
            defer { host.stop() }
            host.start()
            let owner = host.primaryWindow
            try check(owner.root === host.root && host.window(of: host.node(1)) === owner,
                      "The mounted node did not belong to its window.")
            owner.window.setContentSize(NSSize(width: 480, height: 300))
            owner.window.contentView?.layoutSubtreeIfNeeded()
            let dump = owner.dumpWindow()
            try check(dump == ["(window :width 480 :height 300", "  (vstack :views 1", "    (text \"Mounted from Roc\")))"],
                      "The mounted window had this dump. \(dump)")
        },
        Case("HostSplitTests.reloadReattachesWithFreshHandles") {
            let stub = mountStub(batch: [0, 29])
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let old = makeHost()
            app.host = old
            old.start()
            let owner = old.primaryWindow
            let oldPage = owner.page
            let oldContent = try require(owner.window.contentView as? ContentView, "The window has no content.")
            let resource = ReleaseProbe()
            while old.pageHandles.free(of: .file) > 0 {
                _ = try require(old.pageHandles.mint(resource.held, as: .file), "Could not fill the old handle table.")
            }
            try check(old.pageHandles.free(of: .file) == 0, "The old handle table was not full.")
            let fresh = try require(app.reload(), "The delegate did not reload the engine.")
            defer { fresh.stop() }
            try check(old.engine.dropped && old.turnQueue.retired && old.turnQueue.queued.isEmpty,
                      "Reload left the old host running or queued.")
            try check(oldContent.windowHost == nil && owner.host === fresh && owner.root === fresh.root &&
                      fresh.primaryWindow === owner && owner.page !== oldPage &&
                      owner.window.contentView !== oldContent,
                      "Reload did not attach fresh views to the same window.")
            try check(old.pageHandles !== fresh.pageHandles && fresh.pageHandles.free(of: .file) == pageHandleCapacity &&
                      old.pageHandles.liveCount == 0 && resource.releases == pageHandleCapacity,
                      "Reload failed to release old resources and start with an empty table.")
            let box = try require(fresh.pageHandles.mint(resource.held, as: .file), "The fresh page could not mint a handle.")
            let token = RocBoxU64.value(of: box)
            rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
            try check(fresh.pageHandles.drainReleased() == [token],
                      "Roc's deallocator did not route to the fresh host.")
            old.send(1, 1, [])
            old.engine.collect(request: 1, record: [], handles: [])
            try check(old.engine.settle().isEmpty && old.engine.event(node: 1, handler: 1, payload: []).isEmpty,
                      "A late answer or event got commands from the released engine.")
            old.stop()
            var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 16)
            let count = roc_test_engine_calls(&calls, calls.count)
            try check(Array(calls.prefix(count)) == [ROC_TEST_VERSION, ROC_TEST_KEYS, ROC_TEST_INIT, ROC_TEST_EVENT, ROC_TEST_GRANTS, ROC_TEST_DROP,
                                                    ROC_TEST_VERSION, ROC_TEST_KEYS, ROC_TEST_INIT, ROC_TEST_EVENT],
                      "Reload did not release the old engine once, or ran it again.")
        },
        Case("HostSplitTests.mountCallbackAndAcknowledgementOrder") {
            try withMountCallback { host in
                host.start()
                try check(events == [ack, fromBatch] && host.turnQueue.queued.isEmpty,
                          "Mount did not drain its acknowledgment and the callback in order.")
                host.send(nextSend.node, nextSend.handler, nextSend.payload)
                try check(events == [ack, fromBatch, nextSend], "The turn after the mount did not run once.")
            }
        },
        Case("HostSplitTests.layoutCallbackFollowsMountAcknowledgement") {
            _ = NSApplication.shared
            let window = ResizeWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
                                      styleMask: [.titled], backing: .buffered, defer: true)
            try withMountCallback(in: window) { host in
                window.onResize = { host.send(fromLayout.node, fromLayout.handler, fromLayout.payload) }
                host.start()
                try check(events == [ack, fromBatch, fromLayout] && host.turnQueue.queued.isEmpty,
                          "An event from the mount's layout overtook the acknowledgment or an older callback.")
            }
        },
        Case("HostSplitTests.sweepCompletesOnItsHost") {
            let stub = mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let host = makeHost()
            host.start()
            defer { host.stop() }
            let probe = try observeSweep(host)
            var completions: [Host] = []
            host.sweep([1, 1, 2, 2, 2, 1]) { completions.append($0) }
            try MainLoop.wait { !completions.isEmpty }
            try check(probe.moves == 2 && completions.count == 1 && completions.first === host,
                      "The sweep did not deliver both moves and complete once on its host.")
        },
        Case("HostSplitTests.reloadHandsOffSweepWithoutStaleMoves") {
            let stub = mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let old = makeHost()
            app.host = old
            old.start()
            let oldProbe = try observeSweep(old)
            var completions: [Host] = []
            old.sweep([1, 1, 2, 2, 2, 1]) { completions.append($0) }
            let fresh = try require(app.reload(), "The delegate did not reload the engine.")
            defer { fresh.stop() }
            let freshProbe = try observeSweep(fresh)
            try MainLoop.wait { !completions.isEmpty }
            try check(oldProbe.moves == 1 && freshProbe.moves == 0 &&
                      completions.count == 1 && completions.first === fresh,
                      "Reload did not stop the old moves and hand off completion once to the fresh host.")
        },
        Case("HostSplitTests.sweepCompletesAfterReloadRequestedByLastMove") {
            let stub = mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let old = makeHost()
            app.host = old
            old.start()
            defer { app.host?.stop() }
            let probe = try observeSweep(old)
            probe.onHit = { app.reloadEngine(nil) }
            var completions: [Host] = []
            old.apply {
                old.sweep([1, 1, 2, 2, 1, 1]) { completions.append($0) }
                return []
            }
            try check(app.host === old && completions.isEmpty, "The reload or completion ran inside the last move.")
            try MainLoop.wait { !completions.isEmpty }
            let fresh = try require(app.host, "The window has no host after the last move.")
            try check(fresh !== old && probe.moves == 1 &&
                      completions.count == 1 && completions.first === fresh,
                      "The last move did not hand off completion once after the pending reload.")
        },
        // A rebuild ends the app, which closes the store of the process for good.
        Case("HostSplitTests.developmentBundleReloadStopsBeforeExiting", process: .own) {
            let mode = AppDelegate.reloadMode(development: true, bundlePath: "/dev/Example.app",
                                              infoDictionary: ["RocDevelopmentVariables": true])
            try check(mode?.title == "Rebuild and Reload", "The development bundle did not offer rebuild.")
            try check(AppDelegate.reloadMode(development: true, bundlePath: "/dist/Example.app", infoDictionary: [:]) == nil,
                      "A distribution bundle offered reload.")
            try check(AppDelegate.reloadMode(development: true, bundlePath: "/dev/example", infoDictionary: nil)?.title == "Reload",
                      "A bare program did not offer reload.")
            for path in ["/dev/Example.app", "/dev/example"] {
                try check(AppDelegate.reloadMode(development: false, bundlePath: path,
                                                 infoDictionary: ["RocDevelopmentVariables": true]) == nil,
                          "A build that no development session started offers reload.")
            }
            var stub = mountStub()
            defer { stub.keys.releaseBytes() }
            stub.dropCall = { _, commands, work in
                MainActor.assumeIsolated { events.append(ack) }
                commands.releaseBytes()
                work.releaseBytes()
            }
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil, reloadMode: mode)
            let host = makeHost()
            app.host = host
            host.start()
            defer {
                host.stop()
                events.removeAll()
            }
            var statuses: [Int32] = []
            host.apply {
                app.requestReload(flush: { events.append(fromBatch) }, terminate: { status in
                    statuses.append(status)
                    events.append(nextSend)
                })
                return []
            }
            try check(events.isEmpty && statuses.isEmpty, "A rebuild interrupted a running turn.")
            try MainLoop.wait { !statuses.isEmpty }
            try check(statuses == [82] && events == [fromBatch, ack, nextSend] && host.turnQueue.retired,
                      "Rebuild did not flush and drop before requesting exit 82.")
        },
        // As above, it ends the app.
        Case("HostSplitTests.aRebuildTakesNoTurnWhileACallEnds", process: .own) {
            let stub = mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil, reloadMode: .rebuild)
            let host = makeHost(), calls = InFlight()
            app.host = host
            host.quitWait = QuitWait(for: calls, ask: nil)
            host.start()
            defer { host.stop() }
            let call = calls.beginCall()
            var statuses: [Int32] = []
            for _ in 0..<2 { app.requestReload(flush: {}, terminate: { statuses.append($0) }) }
            try check(statuses.isEmpty && !host.canTurn() && !host.turnQueue.retired, "The page went on, or did not wait for the call.")
            calls.endCall(call)
            try MainLoop.wait { !statuses.isEmpty }
            try check(statuses == [82] && host.turnQueue.retired, "The rebuild was not asked for once.")
        },
        Case("HostSplitTests.developmentBundleSpecRemountsInPlace") {
            let stub = mountStub()
            defer { stub.keys.releaseBytes() }
            roc_test_engine_set_results(stub)
            let spec = SpecSteps("roc-spec 1")
            let app = AppDelegate(spec: spec, reloadMode: .rebuild)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let old = makeHost()
            app.host = old
            old.drive(spec)
            old.start()
            defer { app.host?.stop() }
            var flushed = false
            var statuses: [Int32] = []
            app.requestReload(flush: { flushed = true }, terminate: { statuses.append($0) })
            try check(app.host !== old && app.host?.specSteps === spec && old.turnQueue.retired,
                      "The development bundle did not remount in the spec process.")
            try check(!flushed && statuses.isEmpty, "A spec remount requested a process restart.")
        },
        Case("HostSplitTests.rejectsInactiveHandle", fatalMessage: "a handle from an inactive page was released") {
            let stub = mountStub()
            roc_test_engine_set_results(stub)
            let app = AppDelegate(spec: nil)
            app.grants.seal([0, 0, 0, 0, 0], register: {})
            let old = makeHost()
            app.host = old
            old.start()
            let box = try require(old.pageHandles.mint(ReleaseProbe().held, as: .file), "Could not mint the old handle.")
            _ = try require(app.reload(), "The delegate did not reload the engine.")
            withExtendedLifetime(old) {
                rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
            }
        },
    ]
}
