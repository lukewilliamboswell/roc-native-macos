import EngineStub
import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost
import Synchronization

@MainActor
enum AllocationTallyTests {
    static let cases: [Case] = [
        Case("AllocationTallyTests.pageAllocator") {
            let start = pageHeap
            let live = pageLive.bytes
            try exercise(usable: { pointer, _ in malloc_size(pointer) }) {
                (pageHeap.delta(since: start), pageLive.bytes - live)
            }
        },
        Case("AllocationTallyTests.workerAllocatorAndDiscard") {
            try check(workerRuntimeHooks == nil, "Another case left worker hooks registered.")
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            let jump = UnsafeMutablePointer<jmp_buf>.allocate(capacity: 1)
            let stop = UnsafeMutablePointer<Atomic<UInt8>>.allocate(capacity: 1)
            stop.initialize(to: Atomic(0))
            let message = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
            let context = UnsafeMutablePointer<WorkerContext>.allocate(capacity: 1)
            // The runtime tells it when the test computes for longer than a slice.
            let worker = WorkerThread(seq: 0) { _, _ in }
            context.initialize(to: WorkerContext(jump: jump, stop: stop, message: message,
                                                 tableStart: .init(message), worker: Unmanaged.passUnretained(worker).toOpaque()))
            defer {
                context.discardHeap()
                context.deinitialize(count: 1)
                context.deallocate()
                message.deallocate()
                stop.deinitialize(count: 1)
                stop.deallocate()
                jump.deallocate()
            }
            let page = pageHeap
            // Roc's allocator finds the arena by the coroutine that runs it.
            let task = try require(zl_spawn({ _ in
                arenaFailure.withLock { $0 = AllocationTallyTests.exerciseArena() }
                arenaDone.signal()
                return 0
            }, context, nil), "Could not start a coroutine.")
            defer { zl_drop(task) }
            zl_wake(task, zl_place(), 1)
            try check(arenaDone.wait(timeout: .now() + 10) == .success, "The arena's coroutine did not finish.")
            if let failure = arenaFailure.withLock({ $0 }) { throw failure }
            try check(pageHeap == page, "A worker's allocator traffic changed the page's counters.")
        },
        Case("AllocationTallyTests.workerPeakAcrossJobsAndDiscard") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let recording = try Observe(options: .init(detail: .summary, lossless: true, destination: directory.path),
                                        onFailure: { print($0) }, onLimit: {})
            defer { recording.writer.stop() }
            try check(workerRuntimeHooks == nil, "Another case left worker hooks registered.")
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }

            var stub = EngineStubResults()
            stub.workCall = { job, _ in
                let action = job.bytes.first
                job.releaseBytes()
                switch action {
                case 1:
                    rocDealloc(rocAlloc(1 << 20, 16), 16)
                case 2:
                    // Leave one live payload in the arena for the next job.
                    _ = rocAlloc(64, 16)
                default:
                    let old = rocAlloc(512 << 10, 16)
                    let next = rocRealloc(old, 768 << 10, 16)
                    rocDealloc(next, 16)
                    // A malformed answer discards the arena without a long jump.
                    return .empty
                }
                return .ownedBytes([0, 0, 0, 0])
            }
            roc_test_engine_set_results(stub)

            let replied = DispatchSemaphore(value: 0)
            let reply = Mutex<WorkerReply?>(nil)
            let worker = WorkerThread(seq: 0, observation: recording) { _, answer in
                reply.withLock { $0 = answer }
                replied.signal()
            }
            defer { worker.stop() }
            @MainActor func run(_ id: UInt8) throws -> JobOutcome {
                worker.send(.run(JobOrder(id: UInt64(id), task: "peak", mode: .work, payload: [id], handles: .none,
                                          prepare: .none, maxOutput: 0)))
                guard replied.wait(timeout: .now() + 5) == .success else { fatal("the worker peak test did not reply") }
                guard case .answered(let received, let outcome) = reply.withLock({ $0 }), received == UInt64(id) else {
                    throw CheckFailure(message: "The worker answered the wrong job.", file: #filePath, line: #line)
                }
                return outcome
            }

            guard case .done = try run(1) else {
                throw CheckFailure(message: "The scratch allocation job failed.", file: #filePath, line: #line)
            }
            try check(recording.writer.heapUsage() == (0, 1 << 20),
                      "A successful job's transient live bytes did not reach the shared peak.")

            // Add another instance's reported live bytes between jobs. The
            // old peak must not combine with those bytes at the next boundary.
            recording.writer.noteHeap(delta: 256 << 10, peakDelta: 256 << 10)
            guard case .done = try run(2) else {
                throw CheckFailure(message: "The retained allocation job failed.", file: #filePath, line: #line)
            }
            try check(recording.writer.heapUsage() == ((256 << 10) + 64, 1 << 20),
                      "The next job reused the previous peak or omitted its retained payload.")
            recording.writer.noteHeap(delta: -(256 << 10), peakDelta: 0)

            guard case .lost(let fault, _, _) = try run(3), fault == WorkFault.contract.rawValue else {
                throw CheckFailure(message: "The malformed answer did not discard the arena.", file: #filePath, line: #line)
            }
            let peak = Int64((512 << 10) + (768 << 10) + 64)
            try check(recording.writer.heapUsage() == (0, peak),
                      "Discard omitted the realloc overlap or left a retained payload in the shared heap.")

            try check(recording.writer.stop() == .complete, "The worker capture failed to close.")
            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            let heap = try db.prepare("SELECT value FROM metadata WHERE key='roc_peak_bytes'")
            try check(try heap.step() && heap.integer(0) == peak, "The capture omitted the worker peak.")
            let arena = try db.prepare("""
                SELECT usable_bytes, blocks FROM arena_released WHERE job_id > 0
                """)
            try check(try arena.step() && arena.integer(0) == 64 && arena.integer(1) == 1,
                      "The capture omitted the retained payload from the discarded arena.")
        },
        Case("AllocationTallyTests.nestedTurns") {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let recording = try Observe(options: .init(detail: .summary, lossless: true, destination: directory.path),
                                        poison: true, onFailure: { print($0) }, onLimit: {})
            defer { recording.writer.stop() }
            let outside = rocAlloc(0, 8)
            let tick = ObserveTick(recording, window: 0)
            let outer = tick.beginTurn()
            let first = rocAlloc(32, 8)
            tick.startedEffect(since: tick.startEffect())
            // A turn can interrupt another in its own tick, or in one of its own.
            let within = tick.beginTurn()
            for _ in 0..<2 { tick.startedEffect(since: tick.startEffect()) }
            tick.finishTurn(within, engineDone: recording.now(), event: nil, handles: false, bytes: 0, layout: true)
            let nestedTick = ObserveTick(recording, window: 0)
            let inner = nestedTick.beginTurn()
            let second = rocRealloc(nil, 1024, 8)
            rocDealloc(second, 8)
            nestedTick.finishTurn(inner, engineDone: recording.now(), event: nil, handles: false, bytes: 0, layout: true)
            nestedTick.finish()
            rocDealloc(first, 8)
            tick.finishTurn(outer, engineDone: recording.now(), event: nil, handles: false, bytes: 0, layout: true)
            tick.finish()
            rocDealloc(outside, 8)
            recording.stop()
            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            for (sql, expected) in [
                ("SELECT allocs||','||reallocs||','||frees FROM alloc_totals WHERE turn_id=0", "1,0,1"),
                ("SELECT allocs||','||reallocs||','||frees FROM alloc_totals WHERE turn_id=\(outer.id)", "1,0,1"),
                ("SELECT allocs||','||reallocs||','||frees FROM alloc_totals WHERE turn_id=\(inner.id)", "0,1,1"),
                ("SELECT alloc_calls||','||alloc_bytes||','||free_calls FROM ticks WHERE id=\(tick.id)", "1,32,1"),
                ("SELECT alloc_calls||','||alloc_bytes||','||free_calls FROM ticks WHERE id=\(nestedTick.id)", "0,1024,1"),
                ("SELECT group_concat(effects_started) FROM (SELECT effects_started FROM turns ORDER BY id)", "1,2,0"),
                ("SELECT effects_started FROM ticks WHERE id=\(tick.id)", "3"),
                ("SELECT value FROM metadata WHERE key='poison'", "1"),
                ("SELECT CAST(value AS INTEGER)>=1024 FROM metadata WHERE key='roc_peak_bytes'", "1"),
            ] {
                let statement = try db.prepare(sql)
                try check(try statement.step() && statement.text(0) == expected, "Unexpected result from \(sql).")
            }
            try check(recording.writer.heapUsage().live == 0, "Closing the capture left live bytes.")
        },
    ]

    /// Generate growth and shrink sequences straddling all five classes.
    nonisolated private static func exerciseArena() -> (any Error)? {
        do {
            let context = try require(WorkerContext.current, "The coroutine has no arena.")
            try exercise(usable: { _, size in max(size, 1) }) {
                (context.pointee.allocations, context.pointee.liveBytes)
            }
            let before = context.pointee.allocations
            _ = rocAlloc(0, 64)
            _ = rocAlloc(4096, 8)
            try check(context.pointee.liveBytes == 4097 && context.pointee.liveCount == 2,
                      "The arena omitted live blocks before discard.")
            context.discardHeap()
            let result = context.pointee.allocations.delta(since: before)
            try check(context.pointee.liveCount == 0 && context.pointee.liveBytes == 0 && context.pointee.head == nil,
                      "Discard left a live block.")
            try check(result.allocs == 2 && result.frees == 0 && result.releasedBytes == 0,
                      "Discard fabricated allocator calls.")
            return nil
        } catch {
            return error
        }
    }

    /// Compare every sample with the allocator's live block and independently
    /// count calls and requested versus usable bytes.
    nonisolated private static func exercise(usable: (UnsafeMutableRawPointer, Int) -> Int,
                                 snapshot: () -> (AllocTally, Int)) throws {
        let sizes = [0, 1, 64, 65, 1024, 1025, 65_536, 65_537, 1_048_576, 1_048_577]
        let buckets = [0, 0, 0, 1, 1, 2, 2, 3, 3, 4]
        var allocs: Int64 = 0
        var reallocs: Int64 = 0
        var frees: Int64 = 0
        var requested = 0
        var released = 0
        var classes = [Int64](repeating: 0, count: 5)
        func verify(_ liveBytes: Int) throws {
            let (tally, actualLive) = snapshot()
            try check(actualLive == liveBytes && actualLive >= 0, "Live heap drifted to \(actualLive), expected \(liveBytes).")
            try check(tally.allocs == allocs && tally.reallocs == reallocs && tally.frees == frees,
                      "The allocation call totals changed.")
            try check(tally.allocatedBytes == requested && tally.releasedBytes == released,
                      "The requested or usable byte total changed.")
            let actual = [tally.class64, tally.class1K, tally.class64K, tally.class1M, tally.classLarge]
            try check(actual == classes && actual.reduce(0, +) == allocs + reallocs,
                      "Size classes do not count every request once.")
        }
        for k in 0..<128 {
            let first = k % sizes.count
            let last = (k * 7 + 3) % sizes.count
            let block: UnsafeMutableRawPointer
            if k.isMultiple(of: 2) {
                block = rocAlloc(sizes[first], 16)
                allocs += 1
            } else {
                block = rocRealloc(nil, sizes[first], 16)
                reallocs += 1
            }
            requested += sizes[first]
            classes[buckets[first]] += 1
            let oldUsable = usable(block, sizes[first])
            try verify(oldUsable)
            let resized = rocRealloc(block, sizes[last], 16)
            let newUsable = usable(resized, sizes[last])
            reallocs += 1
            requested += sizes[last]
            released += oldUsable
            classes[buckets[last]] += 1
            try verify(newUsable)
            rocDealloc(resized, 16)
            rocDealloc(nil, 16)
            frees += 1
            released += newUsable
            try verify(0)
        }
    }
}

// The coroutine's step is a C function pointer and cannot capture these.
private let arenaDone = DispatchSemaphore(value: 0)
private let arenaFailure = Mutex<(any Error)?>(nil)
