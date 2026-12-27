import Foundation
@testable import HostCore
@testable import HostTestSupport
import RocABI
@testable import HostWorkers
@testable import RocHost
import Synchronization

@MainActor
enum RocListTests {
    static let releaseCase = "RocListTests.concurrentReleaseFreesExactlyOnce"

    static let cases: [Case] = [
        // Only this synthetic workload shares a page allocation across
        // threads, so its process has no main-thread heap counters.
        Case(releaseCase, process: .own) {
            // Publish two owners of each allocation before either queue runs.
            // Production Roc instances never share their allocations this way.
            let rounds = 20_000
            let lists = (0..<rounds).map { _ in
                let list = RocList.ownedBytes([42, 43])
                (list.elements! - MemoryLayout<Int>.size).storeBytes(of: 2, as: Int.self)
                return list
            }

            // Pass test allocation addresses to the queues and construct
            // each local wrapper there. The production list type is non-Sendable.
            let elements = lists.map { UInt(bitPattern: $0.elements!) }
            try HostTestHeapFrees.check(lists) {
                let queue = DispatchQueue(label: "roc-list-release", attributes: .concurrent)
                let ready = DispatchSemaphore(value: 0)
                let start = DispatchSemaphore(value: 0)
                let group = DispatchGroup()
                for owner in 0..<2 {
                    queue.async(group: group) {
                        ready.signal()
                        start.wait()
                        for address in elements {
                            let data = UnsafeMutableRawPointer(bitPattern: address)!
                            // The second owner holds a seamless slice of the same allocation.
                            let reference = owner == 0
                                ? RocList(elements: data, length: 2, capacity_or_alloc_ptr: 4)
                                : RocList(elements: data + 1, length: 1,
                                          capacity_or_alloc_ptr: Int(bitPattern: data) | 1)
                            reference.releaseBytes()
                        }
                    }
                }
                for _ in 0..<2 { ready.wait() }
                for _ in 0..<2 { start.signal() }
                group.wait()
            }
        },

        // It changes the hooks, which a worker of another case could still use.
        Case("RocListTests.releaseKeepsStaticAndEmptyLists", process: .own) {
            var storage = [0, 42]
            try storage.withUnsafeMutableBufferPointer { buffer in
                let list = RocList(elements: buffer.baseAddress! + 1, length: 1, capacity_or_alloc_ptr: 2)
                list.releaseBytes()
                try check(buffer[0] == 0, "Changed the reference count of a static list.")
            }
            RocList.empty.releaseBytes()
            let unique = RocList.ownedBytes([42])
            try HostTestHeapFrees.check([unique]) { unique.releaseBytes() }
        },
    ]
}

/// The lists that a release has to give to `roc_dealloc`. The hook hears of the
/// call before `roc_dealloc` frees the memory, so this says nothing of that free.
enum HostTestHeapFrees {
    private static let outstanding = Mutex(Set<UInt>())

    static func check(_ lists: [RocList], during release: () -> Void,
                      file: StaticString = #filePath, line: UInt = #line) throws {
        let addresses = Set(lists.map { UInt(bitPattern: $0.elements! - MemoryLayout<Int>.size) })
        outstanding.withLock { $0 = addresses }
        let hooks = workerRuntimeHooks
        workerRuntimeHooks = WorkerRuntimeHooks(
            hosted: RocHosted.self, allocate: { _, _ in nil },
            deallocate: { address in
                HostTestHeapFrees.outstanding.withLock { _ = $0.remove(UInt(bitPattern: address)) }
                return false
            },
            reallocate: { _, _, _ in nil }, checkStop: {}, observedJob: { 0 }, flushHandleTraces: {}, fault: { _, _, _ in })
        defer { workerRuntimeHooks = hooks }

        release()

        let remaining = outstanding.withLock { $0.count }
        if remaining > 0 {
            throw CheckFailure(message: "\(addresses.count - remaining) of \(addresses.count) lists reached roc_dealloc.",
                               file: file, line: line)
        }
    }
}
