import AppKit
import EngineStub
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import RocHost
import Synchronization

@MainActor
enum MainActorOrderTests {
    @MainActor private final class Record {
        var arrivals: [Int] = []
        var onMain = true

        func receive(_ value: Int) {
            onMain = onMain && Thread.isMainThread
            arrivals.append(value)
        }
    }

    /// Two callbacks that post themselves again. A block of the run loop's own ends
    /// each pass, so it stands between two of the lists of blocks that the loop takes.
    @MainActor private final class Reposting {
        private(set) var passes: [(ran: [Int], blocks: Int)] = []
        private var ran: [Int] = [], left: [Int], blocks = 0
        var isOver: Bool { left == [0, 0] && ran.isEmpty }

        init(rounds: Int) { left = [rounds, rounds] }

        func start() {
            for which in 0..<2 { MainActorHop.post { self.again(which) } }
            blocks = MainActorHop.blocks
            endPassLater()
        }

        private func again(_ which: Int) {
            ran.append(which)
            left[which] -= 1
            if left[which] > 0 { MainActorHop.post { self.again(which) } }
        }

        private func endPassLater() {
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { self.endPass() } }
        }

        private func endPass() {
            passes.append((ran, MainActorHop.blocks - blocks))
            (ran, blocks) = ([], MainActorHop.blocks)
            if left != [0, 0] { endPassLater() }
        }
    }

    private final class TestClock: Sendable {
        let now = Atomic<UInt64>(0)
    }

    /// Input to the main run loop. It counts the jobs that ran while each
    /// message waited, and does what the input does.
    @MainActor final class InputPort: NSObject, NSMachPortDelegate {
        private let port = NSMachPort()
        private let ran: () -> Int
        private let act: () -> Void
        private var sent = 0
        private(set) var waited: [Int] = []

        init(ran: @escaping () -> Int, act: @escaping () -> Void = {}) {
            self.ran = ran
            self.act = act
            super.init()
            port.setDelegate(self)
            RunLoop.main.add(port, forMode: .common)
        }

        func send() {
            sent = ran()
            _ = port.send(before: .distantPast, components: nil, from: nil, reserved: 0)
        }

        nonisolated func handle(_ message: PortMessage) {
            MainActor.assumeIsolated {
                waited.append(ran() - sent)
                act()
            }
        }

        func close() {
            RunLoop.main.remove(port, forMode: .common)
            port.invalidate()
        }
    }

    private static func wait(until done: () -> Bool) throws {
        let end = Date().addingTimeInterval(10)
        while !done(), Date() < end {
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        try check(done(), "The main actor did not deliver all the callbacks.")
    }

    private static var events: [[UInt8]] = []

    private static func selectPlaceholder(remove: Bool) throws {
        var stub = HostSplitTests.mountStub()
        stub.eventCall = { id, handler, payload in
            var event: [UInt8] = []
            Wire.putU32(&event, id)
            Wire.putU32(&event, handler)
            MainActor.assumeIsolated { MainActorOrderTests.events.append(event) }
            payload.releaseBytes()
        }
        defer {
            stub.keys.releaseBytes()
            events.removeAll()
        }
        roc_test_engine_set_results(stub)
        let host = HostSplitTests.makeHost()
        defer { host.stop() }
        host.start()
        let owner = Node(.element("ui-list"))
        let box = ListBox(host: host)
        owner.view = box
        host.byView[ObjectIdentifier(box)] = owner
        let held = Node(.element("ui-row"))
        owner.append(held)
        box.rowModel.windowStart(2, owner: owner)
        box.rowModel.viewRows(3)
        box.rowModel.finish(owner)
        box.select(row: 0)
        held.detach()
        box.rowModel.windowStart(0, owner: owner)
        let selected = Node(.element("ui-row"))
        selected.id = 7
        host.nodes[7] = selected
        selected.attrs["selected"] = "false"
        selected.listeners["select"] = (11, 5, 0)
        let wrapper = Node(.element("ui-hover"))
        wrapper.append(selected)
        owner.append(wrapper)
        box.rowModel.finish(owner)
        try check(events.isEmpty, "A deferred selection ran inside the list update.")
        let other = Node(.element("ui-row"))
        other.id = 8
        host.nodes[8] = other
        other.attrs["selected"] = "false"
        other.listeners["select"] = (12, 5, 0)
        owner.insert(other, before: wrapper)
        if remove { wrapper.detach() }
        box.rowModel.finish(owner)
        try check(box.selectedRow == -1, "A pending selection must wait for the app to set the highlight.")
        defer {
            other.detach()
            wrapper.detach()
            selected.detach()
        }
        let barrier = Record()
        MainActorFIFO.shared.post { barrier.receive(1) }
        try wait { !barrier.arrivals.isEmpty }
        if remove {
            try check(events.isEmpty, "A detached row or its replacement received the selection.")
        } else {
            try check(events == [[7, 0, 0, 0, 11, 0, 0, 0]], "The selection did not follow the moved row.")
            try check(box.selectedRow == -1, "Dispatch alone must not move the app's highlight.")
            selected.attrs["selected"] = "true"
            box.rowModel.finish(owner)
            try check(box.selectedRow == 1, "The app's selection did not highlight the moved row.")
            try check(events.count == 1, "Applying the app's selection sent a second event.")
        }
    }

    static let cases: [Case] = [
        Case("MainActorOrderTests.stepFollowsTheLayoutOfItsPass") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let steps = SpecSteps("roc-spec 1\n")
            host.specSteps = steps
            defer { host.specSteps = nil }
            let view = try require(host.primaryWindow.window.contentView, "The window has no content.")
            var passes = 0
            var pending: Bool?
            Task { @MainActor in
                // Something moves in the pass that the step waits for.
                let settled = await Host.settleSpec({ host }, steps: steps) {
                    passes += 1
                    view.needsLayout = true
                }
                pending = settled === host ? view.needsLayout : true
            }
            try wait { pending != nil }
            try check(pending == false && passes == 1, "A step began in a window that its own pass had left to lay out.")
        },
        Case("MainActorOrderTests.stepBeginsInAnEventOfItsOwn") {
            let f = try TextFieldFixture(kind: "ui-text-field", value: "", selection: nil, edited: true)
            defer { f.stop() }
            let editor = try f.focus()
            let undo = try require(editor.undoManager, "The editor has no undo manager.")
            editor.insertText("a", replacementRange: editor.selectedRange())
            f.apply(value: "app")
            var level: Int?
            Task { @MainActor in
                await Host.nextPass()
                level = undo.groupingLevel
            }
            var passes = 0
            Task { @MainActor in
                for _ in 0..<5 {
                    await withCheckedContinuation { next in MainActorHop.post { next.resume() } }
                    passes += 1
                }
            }
            try wait { passes == 5 }
            try check(level == nil, "A step began in the event of the one before.")
            try MainLoop.takeEvents { level != nil }
            try check(level == 0 && !undo.canUndo, "A step began while the event before it still had its group of Undo.")
        },
        Case("MainActorOrderTests.nestedLoopRunsWhatWasPostedBehindIt") {
            // All of these are in the run loop's list before the first one runs.
            var during: [Int] = [], ran: [Int] = [], ended = false
            MainActorHop.post {
                let end = Date().addingTimeInterval(2)
                while ran.last != 3, Date() < end {
                    _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
                }
                during = ran
                ended = true
            }
            MainActorHop.post { ran.append(1) }
            MainActorHop.post { ran.append(2) }
            MainActorFIFO.shared.post { ran.append(3) }
            try wait { ended && ran.count == 3 }
            try check(during == [1, 2, 3], "A nested run loop ran \(during) of the three callbacks that were posted before it began.")
        },
        Case("MainActorOrderTests.callbacksThatPostThemselvesRunOnceAPass") {
            let run = Reposting(rounds: 40)
            run.start()
            try wait { run.isOver }
            try check(run.passes.count >= 40 && run.passes.allSatisfy { Set($0.ran).count == $0.ran.count },
                      "A callback that posts itself ran twice in a pass: \(run.passes.map(\.ran)).")
            // Two for each callback, and room for what other work of the process posts. Blocks
            // that ask for more than they serve double in each pass.
            try check(run.passes.allSatisfy { $0.blocks <= 16 }, "The blocks grew from pass to pass: \(run.passes.map(\.blocks)).")
        },
        Case("MainActorOrderTests.pageSettlesAcrossBatches") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let request = host.requests.claimWork()
            let record = Record()
            host.post {
                record.receive(1)
                host.post {
                    record.receive(3)
                    host.post { record.receive(4) }
                }
            }
            host.post { record.receive(2) }
            var settled = false
            Task { @MainActor in
                await host.pending.settled(.posted)
                settled = true
            }
            try check(record.arrivals.isEmpty && host.pending.posted == 2,
                      "Posting did not count both callbacks immediately.")
            try wait { settled }
            try check(record.arrivals == [1, 2, 3, 4] && host.pending.posted == 0 && host.pending.requests == 1,
                      "Settling posted work missed a FIFO batch or waited for the request.")
            request.finish()
        },
        Case("MainActorOrderTests.awaitWorkTimeoutRemovesWaiter") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let request = host.requests.claimWork()
            var settled: Host.WorkEnd?
            Task { @MainActor in settled = await host.awaitWorkOrTimeout(.milliseconds(50)) }
            try wait { host.pending.waiterCount == 1 || settled != nil }
            try check(host.pending.waiterCount == 1, "The request did not suspend the driver.")
            try wait { settled != nil }
            try check(settled == .timedOut && host.pending.waiterCount == 0 && host.pending.requests == 1,
                      "The deadline did not remove only the waiter.")
            request.finish()
            try check(host.pending.requests == 0, "A request could not finish after the waiter timed out.")
        },
        Case("MainActorOrderTests.awaitWorkWaitsForAMessageOnItsWay") {
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            let record = Record()
            var ended: Host.WorkEnd?, early: Bool?
            // The first job holds the queue, so what another thread sends then stays
            // on its way.
            MainActorFIFO.shared.post {
                let sent = DispatchSemaphore(value: 0)
                Thread.detachNewThread {
                    MainActorFIFO.shared.post { record.receive(1) }
                    sent.signal()
                }
                sent.wait()
                Task { @MainActor in ended = await host.awaitWorkOrTimeout() }
                try? wait { ended != nil || host.pending.waiterCount == 1 }
                early = ended != nil || host.pending.waiterCount != 1 || !record.arrivals.isEmpty
            }
            try wait { ended != nil }
            try check(early == false, "The driver did not wait for the message.")
            try check(ended == .settled && record.arrivals == [1], "The wait ended before the message: \(record.arrivals).")
        },
        Case("MainActorOrderTests.retirementSkipsPostedWork") {
            let host = HostSplitTests.makeHost()
            let request = host.requests.claimWork()
            let record = Record()
            var settled = false
            Task { @MainActor in
                await host.pending.settled(.requests)
                settled = true
            }
            try wait { host.pending.waiterCount == 1 }
            host.post { record.receive(1) }
            host.retire()
            try wait { settled && host.pending.posted == 0 }
            try check(record.arrivals.isEmpty && host.pending.waiterCount == 0,
                      "Retirement ran old posted work or left the driver suspended.")
            request.finish()
        },
        Case("MainActorOrderTests.pendingRejectsUnderflow", fatalMessage: "posted work ended without a matching start") {
            Pending().end(.posted)
        },
        Case("MainActorOrderTests.independentTasks") {
            let record = Record()
            Task { @MainActor in record.receive(1) }
            DispatchQueue.global().async {
                Task { @MainActor in record.receive(2) }
            }
            try check(record.arrivals.isEmpty, "A deferral ran inline.")
            try wait { record.arrivals.count == 2 }
            try check(record.onMain && record.arrivals.sorted() == [1, 2], "A task missed the main actor.")
        },
        Case("MainActorOrderTests.inputWaitsForTwoPassesAtMost") {
            // Each job takes 1 ms, and a message to a port stands for input:
            // the window server's events reach the run loop in the same way.
            let clock = TestClock()
            let queue = MainActorFIFO { clock.now.load(ordering: .relaxed) }
            let record = Record(), input = InputPort(ran: { record.arrivals.count })
            // The loop serves one message in each turn, and others compete.
            let others = (0..<5).map { _ in InputPort(ran: { 0 }) }
            defer { for port in others + [input] { port.close() } }
            for value in 0..<200 {
                queue.post {
                    record.receive(value)
                    clock.now.add(1_000_000, ordering: .relaxed)
                    if value % 50 == 10 { for port in others + [input] { port.send() } }
                }
            }
            try wait { record.arrivals.count == 200 && input.waited.count == 4 }
            try check(record.arrivals == Array(0..<200), "A pass that stopped early lost or reordered work.")
            // The pass under way ends, and at most one more pass goes first.
            try check(input.waited.allSatisfy { $0 <= 16 }, "Input waited for these numbers of jobs of 1 ms: \(input.waited)")
        },
        Case("MainActorOrderTests.steadyAnswersLeaveInputItsTurn") {
            // A worker answers with 8 jobs of 1 ms as soon as its last 8 have
            // run, so each pass finds the queue empty before the next answers.
            let clock = TestClock(), rounds = 200
            let queue = MainActorFIFO { clock.now.load(ordering: .relaxed) }
            let record = Record(), input = InputPort(ran: { record.arrivals.count })
            // Other messages keep the loop busy while the worker answers.
            let others = (0..<5).map { _ in InputPort(ran: { 0 }, act: { usleep(200) }) }
            defer { for port in others + [input] { port.close() } }
            let next = DispatchSemaphore(value: 1)
            DispatchQueue.global(qos: .userInteractive).async {
                for round in 0..<rounds {
                    next.wait()
                    for n in 0..<8 {
                        queue.post {
                            record.receive(round * 8 + n)
                            clock.now.add(1_000_000, ordering: .relaxed)
                            if round % 10 == 3, n == 1 { for port in others + [input] { port.send() } }
                            if n == 7 { next.signal() }
                        }
                    }
                }
            }
            try wait { record.arrivals.count == rounds * 8 && input.waited.count == rounds / 10 }
            try check(input.waited.allSatisfy { $0 <= 16 }, "Input waited for these numbers of jobs of 1 ms: \(input.waited)")
        },
        Case("MainActorOrderTests.slowJobsStillRun") {
            // Every job is longer than a pass's share, and each pass runs one.
            let clock = TestClock()
            let queue = MainActorFIFO { clock.now.load(ordering: .relaxed) }
            let record = Record()
            for value in 0..<5 {
                queue.post {
                    record.receive(value)
                    clock.now.add(3 * MainActorFIFO.share, ordering: .relaxed)
                }
            }
            try wait { record.arrivals.count == 5 }
            try check(record.arrivals == [0, 1, 2, 3, 4], "Slow work did not run in order.")
        },
        Case("MainActorOrderTests.mixedPriorities") {
            let queue = MainActorFIFO()
            let record = Record()
            let submitted = Mutex<[Int]>([])
            let start = DispatchSemaphore(value: 0)
            // The system may defer background work throughout a busy
            // build. Exercise four priorities whose submissions can run
            // within the test window, then compare every arrival.
            let qos: [DispatchQoS.QoSClass] = [.default, .userInitiated, .utility, .userInteractive]
            for (producer, priority) in qos.enumerated() {
                DispatchQueue.global(qos: priority).async {
                    start.wait()
                    for index in 0..<128 {
                        let value = producer * 128 + index
                        // Record the actual order of submission. No ordering
                        // between the producers is assumed.
                        submitted.withLock { expected in
                            expected.append(value)
                            queue.post { record.receive(value) }
                        }
                    }
                }
            }
            for _ in qos { start.signal() }
            try wait { record.arrivals.count == 512 }
            try check(record.onMain && record.arrivals == submitted.withLock { $0 },
                      "Priority changed the arrival order of callbacks.")
        },
        Case("MainActorOrderTests.concurrentProducers") {
            let queue = MainActorFIFO()
            let record = Record()
            for producer in 0..<8 {
                DispatchQueue.global(qos: producer.isMultiple(of: 2) ? .userInitiated : .utility).async {
                    for index in 0..<256 {
                        queue.post { record.receive(producer * 256 + index) }
                    }
                }
            }
            try wait { record.arrivals.count == 2048 }
            for producer in 0..<8 {
                let first = producer * 256
                try check(record.arrivals.filter { $0 / 256 == producer } == Array(first..<(first + 256)),
                          "Concurrent submission lost, duplicated or reordered a producer's callbacks.")
            }
        },
        Case("MainActorOrderTests.postDuringDrain") {
            let queue = MainActorFIFO()
            let record = Record()
            queue.post {
                record.receive(1)
                queue.post { record.receive(4) }
                _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                record.receive(2)
            }
            queue.post { record.receive(3) }
            try wait { record.arrivals.count == 4 }
            try check(record.arrivals == [1, 2, 3, 4], "A nested run loop started a second drain.")
        },
        Case("MainActorOrderTests.nestedPressRunsNothing") {
            try AlertTests.withHost { host in
                host.apply([0] + AlertTests.elem("ui-button", 1, in: 0))
                let click = QueuedEvent(node: 1, handler: 1, payload: [])
                host.turnQueue.beginApply()
                host.send(1, 1, [])
                host.settleInput()
                try check(AlertTests.events.isEmpty && host.turnQueue.queued.map(\.node) == [click.node],
                          "A press that arrived inside a turn ran a second one.")
                host.turnQueue.endApply()
                host.settleInput()
                try check(AlertTests.events == [click] && host.turnQueue.queued.isEmpty,
                          "The event that arrived inside a turn was lost.")
            }
        },
        Case("MainActorOrderTests.movedSelection") {
            try selectPlaceholder(remove: false)
        },
        Case("MainActorOrderTests.detachedSelection") {
            try selectPlaceholder(remove: true)
        },
        Case("MainActorOrderTests.opportunitiesAndRetirement") {
            var batch: [UInt8] = [0]
            var expected: [[UInt8]] = []
            for generation: UInt64 in [3, 1, 8] {
                batch += [31, 1]
                Wire.putU64(&batch, generation)
                var payload: [UInt8] = [255]
                Wire.putU64(&payload, generation)
                expected.append(payload)
            }
            var stub = HostSplitTests.mountStub(batch: batch)
            stub.eventCall = { _, _, payload in
                MainActor.assumeIsolated { events.append(payload.bytes) }
                payload.releaseBytes()
            }
            defer {
                stub.keys.releaseBytes()
                stub.`init`.cmds.releaseBytes()
                events.removeAll()
            }
            roc_test_engine_set_results(stub)
            let host = HostSplitTests.makeHost()
            defer { host.stop() }
            host.start()
            try check(events.isEmpty, "An opportunity ran inside the mount turn.")
            try wait { events.count == expected.count }
            try check(events == expected, "The host reordered opportunity generations.")
            host.apply(batch)
            host.retire()
            let barrier = Record()
            MainActorFIFO.shared.post { barrier.receive(1) }
            try wait { !barrier.arrivals.isEmpty }
            try check(events == expected, "A deferred callback reached a retired page.")
        },
    ]
}
