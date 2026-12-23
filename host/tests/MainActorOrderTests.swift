import EngineStub
import Foundation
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
                try check(AlertTests.events.isEmpty && host.turnQueue.queued == [click],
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
