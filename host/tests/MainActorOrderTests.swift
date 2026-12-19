import Foundation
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
        box.windowStart(0, owner: owner)
        box.viewRows(3)
        box.finish(owner)
        box.select(row: 0)
        let selected = Node(.element("ui-row"))
        selected.id = 7
        selected.listeners["select"] = (11, 5, 0)
        owner.append(selected)
        box.finish(owner)
        try check(events.isEmpty, "A deferred selection ran inside the list update.")
        let other = Node(.element("ui-row"))
        other.id = 8
        other.listeners["select"] = (12, 5, 0)
        owner.insert(other, before: selected)
        if remove { selected.detach() }
        box.finish(owner)
        defer {
            other.detach()
            selected.detach()
        }
        let barrier = Record()
        MainActorFIFO.shared.post { barrier.receive(1) }
        try wait { !barrier.arrivals.isEmpty }
        if remove {
            try check(events.isEmpty, "A detached row or its replacement received the selection.")
        } else {
            try check(events == [[7, 0, 0, 0, 11, 0, 0, 0]], "The selection did not follow the moved row.")
        }
    }

    static let cases: [Case] = [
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
            let qos: [DispatchQoS.QoSClass] = [.background, .userInitiated, .utility, .userInteractive]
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
                DispatchQueue.global(qos: producer.isMultiple(of: 2) ? .userInitiated : .background).async {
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
