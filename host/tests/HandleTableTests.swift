import EngineStub
import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

@MainActor
enum HandleTableTests {
    private final class ReleaseProbe: ExclusiveResource {
        private(set) var calls = 0
        func close() { calls += 1 }
    }

    /// A resource whose close waits until the test lets it end.
    final class SlowProbe: ExclusiveResource, Sendable {
        let began = DispatchSemaphore(value: 0), mayEnd = DispatchSemaphore(value: 0)

        func close() {
            began.signal()
            mayEnd.wait()
        }
    }

    private static let file = FileEntry(testSize: 17, name: "example.txt", mime: "text/plain")

    /// A shared resource, which ends with its last holder.
    private final class SharedProbe: HostResource, Sendable {
        let ended: Ended

        final class Ended: Sendable { let count = Atomic<Int>(0) }

        init(_ ended: Ended) { self.ended = ended }

        deinit { ended.count.add(1, ordering: .relaxed) }
    }

    /// A file whose server is gone.
    private final class StuckProbe: HostResource, Sendable {
        let gate: Gate

        final class Gate: Sendable { let began = DispatchSemaphore(value: 0), mayEnd = DispatchSemaphore(value: 0) }

        init(_ gate: Gate) { self.gate = gate }

        deinit {
            gate.began.signal()
            gate.mayEnd.wait()
        }
    }

    /// Let go of 51 files of which the first can't close, or of an input that is
    /// the last holder of them.
    @MainActor private static func closeBehindAStuckFile(inInput: Bool) throws {
        let table = HandleTable(.page, closesElsewhere: true), ended = SharedProbe.Ended(), gone = StuckProbe.Gate()
        defer { gone.mayEnd.signal() }
        func mint(_ resource: HostResource, as kind: HandleKind) throws -> UnsafeMutableRawPointer {
            try require(table.mint(resource, as: kind), "Could not mint a handle.")
        }
        func retire(_ box: UnsafeMutableRawPointer) throws {
            try check(table.route(RocBoxU64.allocation(of: box)), "The handle was not retired.")
        }
        var boxes = [try mint(StuckProbe(gone), as: .file)]
        for _ in 0..<50 { boxes.append(try mint(SharedProbe(ended), as: .file)) }
        if inInput {
            let files = try require(table.send(boxes.map { RocBoxU64.value(of: $0) }), "The files were not sent.")
            let input = try mint(KeptPreparationInput(bytes: [], files: files), as: .kept)
            for box in boxes { try retire(box) }
            _ = table.drainReleased()
            boxes = [input]
        }
        for box in boxes { try retire(box) }
        _ = table.drainReleased()
        gone.began.wait()
        try check(ended.count.load(ordering: .relaxed) == 0, "Two files closed at once.")
        // The first look sees where the close is, and the second that it hasn't moved.
        HandleClosing.files.lookNow()
        HandleClosing.files.lookNow()
        let done = DispatchSemaphore(value: 0)
        HandleClosing.files.add { _ in done.signal() }
        done.wait()
        let closed = ended.count.load(ordering: .relaxed)
        try check(closed == 50, "\(closed) of 50 files closed behind one that can't.")
    }

    /// Files have no limit for the app, so several threads can do this at once.
    nonisolated private static func churn(_ table: HandleTable) {
        let ended = SharedProbe.Ended()
        for round in 1...40 {
            let box = table.mint(SharedProbe(ended), as: .file)!
            let token = RocBoxU64.value(of: box)
            precondition(table.update(token, with: SharedProbe(ended), as: .file))
            precondition(ended.count.load(ordering: .relaxed) == 2 * round - 1)
            precondition(table.held(token, as: .file) is SharedProbe)
            precondition(table.route(RocBoxU64.allocation(of: box)))
            precondition(table.held(token, as: .file) == nil)
            precondition(table.drainReleased() == [token])
            precondition(ended.count.load(ordering: .relaxed) == 2 * round)
        }
        let unused = table.mint(SharedProbe(ended), as: .file)!
        table.releaseUnsent(unused)
        table.discard()
    }

    /// The token of a handle that Roc dropped before another hosted call.
    nonisolated private static func closedToken() -> UInt64 {
        let box = WorkerContext.job("test").pointee.thread.table.mint(ReleaseProbe(), as: .database)!
        let token = RocBoxU64.value(of: box)
        rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
        _ = WorkerContext.job("test")
        return token
    }

    /// Run the stub's job once.
    private static func answer() throws -> JobOutcome {
        let outcome = Mutex<JobOutcome?>(nil), replied = DispatchSemaphore(value: 0)
        WorkerRuntime.start(limit: 1)
        let worker = WorkerThread(seq: 0) { _, reply in
            if case .answered(_, let answered) = reply { outcome.withLock { $0 = answered } }
            replied.signal()
        }
        worker.send(.run(JobOrder(id: 1, task: "test", mode: .work, payload: [], handles: .none,
                                  prepare: .none, maxOutput: 0)))
        try check(replied.wait(timeout: .now() + 5) == .success, "The job did not answer.")
        worker.stop()
        return try require(outcome.withLock { $0 }, "The worker answered something else.")
    }

    static let cases: [Case] = [
        Case("HandleTableTests.pageRangeLifetime") {
            let first = HandleTable(.small(1))
            let other = HandleTable()
            let retained = PageHandleRange(other)
            defer { withExtendedLifetime(retained) {} }
            for _ in 0..<100 {
                try withExtendedLifetime(PageHandleRange(first)) {
                    try check(isPageHandle(first.slots), "The first byte was outside the page.")
                    try check(isPageHandle(first.slots + first.slotBytes - 1), "The last byte was outside the page.")
                    try check(isPageHandle(other.slots), "Registration displaced the older page.")
                }
                try check(!isPageHandle(first.slots), "A released page range was still registered.")
                try check(isPageHandle(other.slots), "Releasing a range retired another page.")
            }
        },
        Case("HandleTableTests.pageRangeReaders") {
            // Hold the tables alive while their ranges are recycled. Readers
            // know the addresses only, just like a worker releasing a box.
            let page = HandleTable()
            let active = PageHandleRange(page)
            let end = Int(bitPattern: page.slots) + page.slotBytes - 1
            let spare = HandleTable()
            let heap = Int(bitPattern: spare.slots)
            let missed = Atomic<Bool>(false)
            let readers = DispatchGroup()
            let ready = DispatchSemaphore(value: 0)
            let run = DispatchSemaphore(value: 0)
            for _ in 0..<3 {
                readers.enter()
                Thread {
                    ready.signal()
                    run.wait()
                    for _ in 0..<10_000 {
                        if !isPageHandle(UnsafeMutableRawPointer(bitPattern: end)!) ||
                           isPageHandle(UnsafeMutableRawPointer(bitPattern: heap)!) {
                            missed.store(true, ordering: .relaxed)
                        }
                    }
                    readers.leave()
                }.start()
            }
            for _ in 0..<3 { ready.wait() }
            for _ in 0..<3 { run.signal() }
            let next = HandleTable()
            for _ in 0..<1_000 {
                try withExtendedLifetime(PageHandleRange(next)) {
                    try check(isPageHandle(next.slots), "A new page failed to register.")
                }
            }
            readers.wait()
            withExtendedLifetime((active, spare)) {}
            try check(!missed.load(ordering: .relaxed), "A worker classified a page or heap address incorrectly.")
        },
        Case("HandleTableTests.threadedCapture") {
            let temporary = FileManager.default.temporaryDirectory
                .resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString + ".db").path
            let supplied = ProcessInfo.processInfo.environment["ROC_HANDLE_TABLE_TEST_CAPTURE"]
            let recording = try Observe(options: .init(lossless: true, destination: supplied ?? temporary),
                                        onFailure: { print($0) }, onLimit: {})
            defer {
                recording.writer.stop()
                if supplied == nil { try? FileManager.default.removeItem(atPath: temporary) }
            }
            let group = DispatchGroup()
            let ready = DispatchSemaphore(value: 0)
            let run = DispatchSemaphore(value: 0)
            for i in 1...2 {
                group.enter()
                Thread {
                    recording.registerThread("capture-worker-\(i)")
                    ready.signal()
                    run.wait()
                    churn(HandleTable(.small(i), record: recording.handleTable("worker-\(i)")))
                    recording.threadExit()
                    group.leave()
                }.start()
            }
            ready.wait()
            ready.wait()
            run.signal()
            run.signal()
            let tick = ObserveTick(recording, window: recording.nextID())
            let turn = tick.beginTurn()
            churn(HandleTable(.small(3), record: recording.handleTable("page")))
            tick.finishTurn(turn, engineDone: recording.now(), event: nil, handles: false, bytes: 0, layout: false)
            tick.finish()
            group.wait()
            try check(recording.writer.stop() == .complete, "Handle-table capture did not finish.")
            let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
            let counts = try db.prepare("""
                SELECT count(DISTINCT instance), count(DISTINCT thread_id),
                       sum(kind='snapshot'), sum(kind='step'), count(DISTINCT CASE WHEN kind='step' THEN action END)
                  FROM transitions WHERE model='handle_table'
                """)
            try check(try counts.step() && counts.integer(0) == 3 && counts.integer(1) == 3 &&
                      counts.integer(2) == 9 && counts.integer(3) == 729 && counts.integer(4) == 7,
                      "Capture lost actions, threads or snapshot boundaries.")
            let routes = try db.prepare("""
                SELECT count(*), count(DISTINCT turn_id), min(turn_id)
                  FROM transitions WHERE model='handle_table' AND instance LIKE 'page-%' AND action='route'
                """)
            try check(try routes.step() && routes.integer(0) == 40 && routes.integer(1) == 1 &&
                      routes.integer(2) == turn.id, "Deferred routes lost their page turn.")
        },
        Case("HandleTableTests.deferredRoutesKeepSnapshotOrder") {
            var rows: [(action: String, args: [Int64], mayWait: Bool)] = []
            let table = HandleTable(.small(2)) { rows.append(($0, $1, $2)) }
            let first = try require(table.mint(file, as: .file), "Could not mint the first handle.")
            let last = try require(table.mint(file, as: .file), "Could not mint the last handle.")
            let token = RocBoxU64.value(of: first)
            // Two mints and 197 lookups leave the route at step 200.
            for _ in 0..<197 { _ = table.held(token, as: .file) }
            let before = rows.count
            try check(table.route(RocBoxU64.allocation(of: last)), "Could not retire the last handle.")
            try check(table.route(RocBoxU64.allocation(of: first)), "Could not retire the first handle.")
            try check(rows.count == before, "The allocator called the recorder before returning.")

            table.flushRouteTraces(mayWait: false)
            let recorded = rows.dropFirst(before)
            try check(recorded.map(\.action) == ["route", ""], "Routes and their checkpoint were reordered.")
            try check(recorded.map(\.args) == [[1, 1, 1, 0, 1, 1], [2, 2, 1, 1, 0, 1, 1, 1, 0, 1, 2, 0, 1, 0]],
                      "The boxes that Roc dropped together are not one step in their order.")
            try check(recorded.allSatisfy { !$0.mayWait }, "The crash flush allowed recorder back-pressure.")

            table.discard()
            try check(rows.dropFirst(before).map(\.action) == ["route", "", "discard", ""],
                      "Discard re-recorded an already flushed route.")
        },
        Case("HandleTableTests.mintedTokenResolves") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            let entry = try require(table.held(RocBoxU64.value(of: box), as: .file) as? FileEntry, "The token did not resolve.")
            try check(entry === file, "The token resolved to the wrong file.")
        },
        Case("HandleTableTests.reusedSlotRejectsOldToken") {
            let table = HandleTable()
            let first = try require(table.mint(file, as: .file), "Failed to mint the first handle.")
            let stale = RocBoxU64.value(of: first)
            try check(table.route(RocBoxU64.allocation(of: first)), "Failed to retire the first handle.")
            _ = table.drainReleased()
            let next = try require(table.mint(file, as: .file), "Failed to mint a replacement handle.")
            try check(next == first, "The test must reuse the same slot.")
            try check(RocBoxU64.value(of: next) != stale, "The reused slot issued the same token.")
            try check(table.held(stale, as: .file) == nil, "The old token still resolves.")
            try check(table.batchFile(stale) == nil, "A batch accepted a stale file token.")
            try check(table.held(RocBoxU64.value(of: next), as: .file) != nil, "The replacement token did not resolve.")
        },
        Case("HandleTableTests.fullAtCapacity") {
            for limits in [HandleLimits.job, .page] {
                let table = HandleTable(limits), capacity = limits.capacity
                for slot in 1...capacity {
                    try check(table.mint(file, as: .file) != nil, "Failed to mint handle \(slot) of \(capacity).")
                }
                try check(table.mint(file, as: .file) == nil, "The table minted more than \(capacity) handles.")
            }
        },
        Case("HandleTableTests.anOperationLooksAtTheSameSlotsHoweverManyAreHeld") {
            @MainActor func visits(holding held: Int) throws -> [Int] {
                let table = HandleTable(.page)
                for _ in 0..<held { _ = try require(table.mint(file, as: .file), "Could not mint a handle.") }
                var counts: [Int] = [], before = table.slotVisits
                func count() {
                    counts.append(table.slotVisits - before)
                    before = table.slotVisits
                }
                // The first takes a new slot, and the second the one it left.
                for _ in 0..<2 {
                    let box = try require(table.mint(file, as: .file), "Could not mint a handle.")
                    count()
                    try check(table.held(RocBoxU64.value(of: box), as: .file) != nil, "The handle does not resolve.")
                    count()
                    try check(table.route(RocBoxU64.allocation(of: box)), "The handle was not retired.")
                    count()
                    try check(table.drainReleased().count == 1, "The handle was not released.")
                    count()
                }
                // One closes when its operation ends, and one at the next call.
                for operates in [true, false] {
                    let box = try require(table.mint(ReleaseProbe(), as: .database), "Could not mint a handle.")
                    let token = RocBoxU64.value(of: box)
                    count()
                    if operates {
                        try check(table.pin(token, as: .database) != nil, "The operation did not begin.")
                        count()
                    }
                    try check(table.route(RocBoxU64.allocation(of: box)), "The handle was not retired.")
                    table.closeDropped()
                    count()
                    if operates {
                        table.unpin(token, as: .database)
                        count()
                    }
                    try check(table.liveCount == held, "The dropped handle stayed open.")
                }
                return counts
            }
            let few = try visits(holding: 16), many = try visits(holding: 4_000)
            try check(few == many && few.allSatisfy { $0 > 0 }, "Holding 16 handles: \(few). Holding 4,000: \(many).")
        },
        Case("HandleTableTests.snapshotGrowsWithUseNotCapacity") {
            var rows: [[Int64]] = []
            let table = HandleTable(.page) { action, args, _ in if action.isEmpty { rows.append(args) } }
            _ = try require(table.mint(file, as: .file), "Could not mint the handle.")
            table.discard()
            try check(rows == [[4096, 0, 0, 0], [4096, 1, 1, 0, 0, 0, 0, 0]], "A snapshot recorded slots that were never used: \(rows).")
        },
        Case("HandleTableTests.routeOutside") {
            let table = HandleTable()
            let outside = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
            defer { outside.deallocate() }
            try check(!table.route(outside), "The table claimed an outside allocation.")
        },
        Case("HandleTableTests.routeDead", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            _ = table.route(table.slots)
        },
        Case("HandleTableTests.routeRetired", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            let ptr = RocBoxU64.allocation(of: box)
            _ = table.route(ptr)
            _ = table.route(ptr)
        },
        Case("HandleTableTests.routeMisaligned", fatalMessage: "roc_dealloc of a handle that is not live") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            _ = table.route(RocBoxU64.allocation(of: box) + 1)
        },
        Case("HandleTableTests.invalidToken") {
            let table = HandleTable()
            let box = try require(table.mint(file, as: .file), "Failed to mint a handle.")
            let token = RocBoxU64.value(of: box)
            let other = try require(table.mint(ReleaseProbe(), as: .database), "Failed to mint a non-file handle.")
            try check(table.batchFile(RocBoxU64.value(of: other)) == nil, "A batch accepted the wrong handle kind.")
            let invalidTokens: [UInt64] = [0, token & ~0xffff, (token & ~0xffff) | 65, token & 0xff_ffff]
            for invalid in invalidTokens {
                try check(table.held(invalid, as: .file) == nil, "Lookup accepted invalid token \(invalid).")
                try check(table.batchFile(invalid) == nil, "A batch accepted an invalid file token.")
                try check(!table.update(invalid, with: file, as: .file), "Update accepted invalid token \(invalid).")
            }
        },
        Case("HandleTableTests.pageDeallocKeepsBatchFile") {
            let host = HostSplitTests.makeHost()
            activatePage(host)
            defer { host.retire() }
            let pageHandles = host.pageHandles
            let box = try require(pageHandles.mint(file, as: .file), "Failed to mint a page file.")
            let token = RocBoxU64.value(of: box)
            rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
            try check(pageHandles.held(token, as: .file) == nil, "Deallocation left the page handle live.")
            try check(pageHandles.batchFile(token) === file, "Deallocation dropped the file before its batch ran.")
            try check(pageHandles.drainReleased() == [token], "The page did not drain the released token.")
            try check(pageHandles.batchFile(token) == nil, "The page batch path resolved a drained token.")
        },
        Case("HandleTableTests.thePageLetsGoOfItsFilesInOneList") {
            let table = HandleTable(.page, closesElsewhere: true), ended = SharedProbe.Ended()
            let gate = DispatchSemaphore(value: 0)
            HandleClosing.files.add { _ in gate.wait() }
            let before = HandleClosing.files.entries
            for _ in 0..<1_000 {
                let box = try require(table.mint(SharedProbe(ended), as: .file), "Could not mint a handle.")
                try check(table.route(RocBoxU64.allocation(of: box)), "The handle was not retired.")
            }
            try check(table.drainReleased().count == 1_000 && table.liveCount == 0, "The handles were not released.")
            let lists = HandleClosing.files.entries - before
            try check(lists == 1 && ended.count.load(ordering: .relaxed) == 0, "The files took \(lists) entries, and the main thread closed \(ended.count.load(ordering: .relaxed)).")
            gate.signal()
            let done = DispatchSemaphore(value: 0)
            HandleClosing.files.add { _ in done.signal() }
            done.wait()
            try check(ended.count.load(ordering: .relaxed) == 1_000, "A file stayed open.")
        },
        Case("HandleTableTests.aFileThatCannotCloseHoldsBackNoOther") { try closeBehindAStuckFile(inInput: false) },
        Case("HandleTableTests.aFileOfAKeptInputHoldsBackNoOther") { try closeBehindAStuckFile(inInput: true) },
        Case("HandleTableTests.closesTakeHalfTheThreads") {
            let probes = (0..<40).map { _ in SlowProbe() }
            try Closes.start(probes)
            for probe in probes.prefix(24) { probe.began.wait() }
            let load = HandleClosing.load
            try check((24...32).contains(load.running) && load.running + load.waiting == 40, "\(load.running) closes ran at once and \(load.waiting) waited.")
            for probe in probes { probe.mayEnd.signal() }
            for (index, probe) in probes.enumerated() where index >= 24 { try check(probe.began.wait(timeout: .now() + 5) == .success, "Close \(index) never ran.") }
            Closes.wait()
        },
        Case("HandleTableTests.aKindThatStaysIsNotSent") {
            let table = HandleTable(), resource = ReleaseProbe()
            let box = try require(table.mint(resource, as: .rows), "No handle.")
            let token = RocBoxU64.value(of: box)
            try check(table.send([token]) == nil && table.liveCount(of: .rows) == 1, "Rows left their job.")
            table.close(token)
            try check(resource.calls == 1 && table.liveCount(of: .rows) == 0, "The rows did not close.")
        },
        Case("HandleTableTests.pageDropDrainsFinalHandle") {
            let host = HostSplitTests.makeHost()
            defer { host.retire() }
            let pageHandles = host.pageHandles
            let resource = ReleaseProbe()
            let box = try require(pageHandles.mint(resource, as: .database), "Failed to mint a page resource.")
            let token = RocBoxU64.value(of: box)
            var stub = HostSplitTests.mountStub(state: box)
            defer { stub.keys.releaseBytes() }
            stub.`init` = InitForHost(cmds: .empty, state: box, work: .empty)
            stub.dropCall = { state, commands, work in
                commands.releaseBytes()
                work.releaseBytes()
                guard let state else { fatal("page drop did not receive its state") }
                rocDealloc(RocBoxU64.allocation(of: state), RocBoxU64.alignment)
            }
            roc_test_engine_set_results(stub)
            host.start()
            try check(resource.calls == 0, "A mounted engine lost its state handle.")
            host.stop()
            Closes.wait()
            let releasedAtDrop = resource.calls
            let pendingAfterDrop = pageHandles.drainReleased()
            host.stop()
            var calls = [EngineStubCall](repeating: ROC_TEST_ASK, count: 5)
            let count = roc_test_engine_calls(&calls, calls.count)
            try check(releasedAtDrop == 1 && pendingAfterDrop.isEmpty,
                      "Engine drop left a released handle waiting for another turn.")
            try check(resource.calls == 1 && pageHandles.held(token, as: .database) == nil &&
                      Array(calls.prefix(count)) == [ROC_TEST_VERSION, ROC_TEST_KEYS, ROC_TEST_INIT, ROC_TEST_DROP],
                      "Repeated teardown released the resource again or kept its token.")
        },
        Case("HandleTableTests.workerAnswerKeepsRetiredFileUntilDrain") {
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            var stub = EngineStubResults()
            stub.workCall = { job, handles in
                job.releaseBytes()
                guard handles.length == 1, let elements = handles.elements else { return .empty }
                let box = elements.load(as: UnsafeMutableRawPointer.self)
                var answer: [UInt8] = []
                Wire.putU32(&answer, 1)
                let token = RocBoxU64.value(of: box)
                Wire.putU64(&answer, token)
                // The platform mints a builder's handle before it takes the
                // token of the file that the builder starts from.
                let builder = RocHosted.hostedMint()
                defer { rocDealloc(RocBoxU64.allocation(of: builder), RocBoxU64.alignment) }
                let b = RocBoxU64.value(of: builder)
                // Unboxing the last reference can retire the file before a
                // hosted call receives the token, even in the same expression.
                rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                rocDealloc(elements - Int(ROC_BOX_U64_LIST_HEADER_BYTES), MemoryLayout<Int>.alignment)
                let files = WorkerContext.job("file test").pointee.thread.files
                guard files.size(token) == 3, files.read(token, 1, 2) == [2, 3],
                      files.read(token, 2, 2) == nil,
                      files.open(b, "copy", "") == 0, files.copy(token, 2, 1, to: b), files.copy(token, 0, 2, to: b),
                      files.finish(b) == 0, let bytes = files.read(b, 0, 3)
                else { return .ownedBytes(answer) }
                return .ownedBytes(answer + bytes)
            }
            roc_test_engine_set_results(stub)

            let replied = DispatchSemaphore(value: 0)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data([1, 2, 3]).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let expectedFile = try require(FileEntry.open(url.path).file, "Could not open the worker file.")
            let page = HandleTable()
            let pageBox = try require(page.mint(expectedFile, as: .file), "Could not mint the page's file.")
            let order = try require(page.send([RocBoxU64.value(of: pageBox)]), "The page could not send its file.")
            let result = Mutex((answer: SentHandles?.none, copied: false, drained: false))
            WorkerRuntime.start(limit: 1)
            let worker = WorkerThread(seq: 0) { worker, reply in
                if case .answered(_, .done(let bytes, let handles, _)) = reply {
                    let firstToken: UInt64 = (1 << 24) | (1 << 16) | 1
                    result.withLock {
                        $0.answer = handles
                        $0.copied = bytes == [3, 1, 2]
                        $0.drained = worker.table.liveCount == 0 && worker.table.batchFile(firstToken) == nil
                    }
                }
                replied.signal()
            }
            worker.send(.run(JobOrder(id: 1, task: "file", mode: .work, payload: [], handles: order,
                                      prepare: .none, maxOutput: 0)))
            guard replied.wait(timeout: .now() + 5) == .success else { fatal("the worker test did not reply") }
            worker.stop()
            let answered = try require(result.withLock { $0.answer }.flatMap(page.receive), "The page did not get the answer.")
            try check(answered.count == 1 && page.batchFile(RocBoxU64.value(of: answered[0])) === expectedFile, "The worker answer lost its retired file before copying the entry.")
            try check(result.withLock { $0.copied }, "A worker could not read and copy a file retired during its call.")
            try check(result.withLock { $0.drained }, "The worker answer still held the token after draining.")
        },
        Case("HandleTableTests.aCallKeepsTheHandleThatRocDroppedForIt") {
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            var stub = EngineStubResults()
            // Roc drops two boxes, and the next hosted call names one of them.
            stub.workCall = { job, _ in
                job.releaseBytes()
                let table = WorkerContext.job("test").pointee.thread.table
                func drop() -> (ReleaseProbe, UInt64) {
                    let probe = ReleaseProbe(), box = table.mint(probe, as: .database)!
                    let token = RocBoxU64.value(of: box)
                    rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
                    return (probe, token)
                }
                let (used, token) = drop(), (other, _) = drop()
                let (_, resource) = WorkerContext.job("test", uses: token, as: .database)
                var held = [resource === used && used.calls == 0, other.calls == 1]
                _ = WorkerContext.job("test")
                held.append(used.calls == 0)
                table.unpin(token, as: .database)
                held.append(used.calls == 1)

                let (waited, waits) = drop()
                held += [zl_host_wait_begins(waits) == 0 && waited.calls == 0]
                zl_host_wait_ended(waits, 0)
                held += [waited.calls == 1, table.liveCount == 0]

                // A handle that left in a message is known but finds nothing.
                let sent = ReleaseProbe(), old = table.mint(sent, as: .database)!, gone = RocBoxU64.value(of: old)
                let message = table.send([gone])
                let (_, missing) = WorkerContext.job("test", uses: gone, as: .database)
                held += [message != nil && missing == nil && sent.calls == 0, zl_host_wait_begins(gone) == 48]
                rocDealloc(RocBoxU64.allocation(of: old), RocBoxU64.alignment)
                // The answer has no files. A closure here would belong to the main actor.
                var answer: [UInt8] = [0, 0, 0, 0]
                for value in held { answer.append(value ? 1 : 0) }
                return .ownedBytes(answer)
            }
            roc_test_engine_set_results(stub)

            guard case .done(let held, _, _) = try answer() else { return try check(false, "The job has no answer.") }
            try check(held == Array(repeating: 1, count: 9), "A call lost its handle, or a handle stayed open: \(held).")
        },
        Case("HandleTableTests.aSlowCloseKeepsItsPlaceAndHoldsUpNoOther") {
            let page = HandleTable(closesElsewhere: true), before = HandleKind.database.open
            let slow = SlowProbe(), other = SlowProbe()
            other.mayEnd.signal()
            for probe in [slow, other] {
                let box = try require(page.mint(probe, as: .database), "Could not mint a handle.")
                try check(page.route(RocBoxU64.allocation(of: box)), "The page lost its box.")
            }
            _ = page.drainReleased()
            try check(slow.began.wait(timeout: .now() + 5) == .success && other.began.wait(timeout: .now() + 5) == .success,
                      "One close waited for the other.")
            try MainLoop.wait { HandleKind.database.open == before + 1 }
            try check(page.liveCount == 0, "The page kept a handle that closes.")
            slow.mayEnd.signal()
            Closes.wait()
            try check(HandleKind.database.open == before, "A closed resource kept its place.")
        },
        Case("HandleTableTests.aWaitForRequestsWaitsForACloseToo") {
            let page = HandleTable(closesElsewhere: true), pending = Pending(), slow = SlowProbe()
            var settled = false, cancelled = false
            // The page's last request ends while its handle still closes.
            pending.begin(.requests)
            Task { await pending.settled(.requests); settled = true }
            let stopped = Task { await pending.settled(.requests); cancelled = true }
            try MainLoop.wait { pending.waiterCount == 2 }
            let box = try require(page.mint(slow, as: .database), "Could not mint a handle.")
            _ = page.route(RocBoxU64.allocation(of: box))
            _ = page.drainReleased()
            try check(slow.began.wait(timeout: .now() + 5) == .success, "The close did not begin.")
            pending.end(.requests)
            // A close that hangs holds up no wait that is cancelled.
            stopped.cancel()
            try MainLoop.wait { cancelled }
            try check(!settled && pending.waiterCount == 1 && HandleKind.database.closing == 1, "The wait ended before the close.")
            slow.mayEnd.signal()
            try MainLoop.wait { settled }
            try check(HandleKind.database.closing == 0, "The wait ended before the close.")
        },
        Case("HandleTableTests.awaitWorkWaitsForACloseAlone") {
            let host = HostSplitTests.makeHost(), page = HandleTable(closesElsewhere: true), slow = SlowProbe()
            defer { host.stop() }
            // A check that fails leaves no close behind for the next case.
            defer { slow.mayEnd.signal() }
            var ended: [Host.WorkEnd] = [], endsAtOnce: Bool?
            /// Let the driver wait until it is suspended or has ended.
            @MainActor func awaitWork() throws {
                (ended, endsAtOnce) = ([], nil)
                Task { @MainActor in ended.append(await host.awaitWorkOrTimeout()) }
                Task { @MainActor in endsAtOnce = !ended.isEmpty }
                try MainLoop.wait { endsAtOnce != nil && (host.pending.waiterCount == 1 || !ended.isEmpty) }
            }
            // The turn before let a handle go and asked for nothing.
            let box = try require(page.mint(slow, as: .database), "Could not mint a handle.")
            _ = page.route(RocBoxU64.allocation(of: box))
            _ = page.drainReleased()
            try check(slow.began.wait(timeout: .now() + 5) == .success, "The close did not begin.")
            try check(host.pending.requests == 0 && host.pending.posted == 0, "Something else is pending.")
            try awaitWork()
            try check(ended.isEmpty && HandleKind.database.closing == 1, "The wait ended before the close: \(ended).")
            try check(host.pending.left == "handles that close: 1 \(HandleKind.database.name)", "The driver would say that this is left: \(host.pending.left).")
            slow.mayEnd.signal()
            try MainLoop.wait { !ended.isEmpty }
            try check(ended == [.settled] && HandleKind.database.closing == 0, "The wait did not end with the close: \(ended).")

            try awaitWork()
            try check(ended == [.settled] && endsAtOnce == true, "With nothing pending, the driver waited.")
        },
        Case("HandleTableTests.aJobClosesAHandleThatRocStillHas") {
            let table = HandleTable(), probe = ReleaseProbe(), before = HandleKind.database.open
            let box = try require(table.mint(probe, as: .database), "Could not mint a handle."), token = RocBoxU64.value(of: box)
            try check(table.box(token, as: .database) == box && table.box(token, as: .file) == nil, "The table gave another box.")
            table.close(token)
            table.close(token)
            try check(probe.calls == 1 && HandleKind.database.open == before, "The handle did not close once.")
            try check(table.pin(token, as: .database) == nil && table.box(token, as: .database) == nil, "A closed handle was found.")
            try check(table.route(RocBoxU64.allocation(of: box)) && table.drainReleased() == [token] && probe.calls == 1, "Roc's box did not end quietly.")
        },
        Case("HandleTableTests.aStaleTokenIsAContractFault") {
            installWorkerHooks()
            defer { workerRuntimeHooks = nil }
            // Each job drops its box, and another hosted call comes before the
            // one that uses the token. The first job then waits on it.
            for waits in [true, false] {
                var stub = EngineStubResults()
                if waits {
                    stub.workCall = { _, _ in
                        _ = zl_host_wait_begins(HandleTableTests.closedToken())
                        return .empty
                    }
                } else {
                    stub.workCall = { _, _ in
                        _ = WorkerContext.job("test", uses: HandleTableTests.closedToken(), as: .database)
                        return .empty
                    }
                }
                roc_test_engine_set_results(stub)
                let reply = try HandleTableTests.answer()
                guard case .lost(let fault, let message, _) = reply else { return try check(false, "A stale token reached the hosted function.") }
                try check(fault == WorkFault.contract.rawValue && message.contains("a handle that is closed"), "Wrong fault: \(message)")
            }
        },
        Case("HandleTableTests.drainDuringOperation", fatalMessage: "a hosted function returned without ending its operation on a handle") {
            let table = HandleTable()
            let box = try require(table.mint(ReleaseProbe(), as: .database), "Failed to mint a handle.")
            _ = table.pin(RocBoxU64.value(of: box), as: .database)
            _ = table.drainReleased()
        },
        Case("HandleTableTests.releaseUnsentDuringOperation", fatalMessage: "cannot release an unsent handle during an operation") {
            let table = HandleTable()
            let box = try require(table.mint(ReleaseProbe(), as: .database), "Failed to mint a handle.")
            _ = table.pin(RocBoxU64.value(of: box), as: .database)
            table.releaseUnsent(box)
        },
        Case("HandleTableTests.drainReleasedOnce") {
            let table = HandleTable()
            let first = try require(table.mint(file, as: .file), "Failed to mint the first handle.")
            let kept = try require(table.mint(file, as: .file), "Failed to mint the kept handle.")
            let last = try require(table.mint(file, as: .file), "Failed to mint the last handle.")
            let firstToken = RocBoxU64.value(of: first), lastToken = RocBoxU64.value(of: last)
            try check(table.route(RocBoxU64.allocation(of: first)), "Failed to retire the first handle.")
            try check(table.route(RocBoxU64.allocation(of: last)), "Failed to retire the last handle.")
            try check(table.held(firstToken, as: .file) == nil, "Ordinary lookup accepted a retired handle.")
            try check(!table.update(firstToken, with: file, as: .file), "Update accepted a retired handle.")
            try check(table.batchFile(firstToken) === file, "The batch lost its file before draining.")

            let released = table.drainReleased()
            try check(released.count == 2 && Set(released) == [firstToken, lastToken], "Drain reported the wrong tokens.")
            try check(table.drainReleased().isEmpty, "A release was reported twice.")
            try check(table.batchFile(firstToken) == nil && table.batchFile(lastToken) == nil,
                      "Drained file tokens still resolve in the batch path.")
            try check(table.held(RocBoxU64.value(of: kept), as: .file) != nil && table.liveCount == 1, "Drain retired a live handle.")
        },
    ]
}
