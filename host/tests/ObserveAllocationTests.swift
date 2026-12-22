import AppKit
import EngineStub
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
@testable import RocHost
import Synchronization

private final class GatedDetailSink: ObserveSink {
    let database: ObserveDatabase
    let entered: DispatchSemaphore
    let resume: DispatchSemaphore
    let cutOff: Bool
    private var first = true

    init(_ database: ObserveDatabase, entered: DispatchSemaphore, resume: DispatchSemaphore, cutOff: Bool) {
        self.database = database
        self.entered = entered
        self.resume = resume
        self.cutOff = cutOff
    }

    func write(_ batch: ObserveBatch) throws -> Bool {
        let firstBatch = first
        first = false
        if firstBatch {
            entered.signal()
            try check(resume.wait(timeout: .now() + 10) == .success, "The producer did not release the writer.")
        }
        let limited = try database.write(batch)
        return limited || (firstBatch && cutOff)
    }

    func finish(_ final: ObserveFinal, deferCompletion: Bool) throws {
        try database.finish(final, deferCompletion: deferCompletion)
    }
}

private struct DetailWrite: Equatable, Sendable {
    let priority: UInt32
    let summaryFirst: Bool
    let allocations: Int
}

private final class DetailWrites: Sendable {
    let value = Mutex<[DetailWrite]>([])
}

private final class PriorityDetailSink: ObserveSink {
    let entered: DispatchSemaphore
    let resume: DispatchSemaphore
    let writes: DetailWrites

    init(entered: DispatchSemaphore, resume: DispatchSemaphore, writes: DetailWrites) {
        self.entered = entered
        self.resume = resume
        self.writes = writes
    }

    func write(_ batch: ObserveBatch) throws -> Bool {
        if writes.value.withLock({ $0.isEmpty }) {
            entered.signal()
            try check(resume.wait(timeout: .now() + 10) == .success, "The producer did not release the writer.")
        }
        var first: ObserveFamily?
        var details = 0
        batch.forEachRecord { family, _, _ in
            if first == nil { first = family }
            if family == .allocations { details += 1 }
        }
        writes.value.withLock {
            $0.append(DetailWrite(priority: qos_class_self().rawValue, summaryFirst: first == .logs, allocations: details))
        }
        return false
    }

    func finish(_ final: ObserveFinal, deferCompletion: Bool) throws {}
}

@MainActor
enum ObserveAllocationTests {
    private static func inDirectory(_ action: (String) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try action(directory.path)
    }

    private static func expect(_ db: SqliteLibrary, _ sql: String, _ expected: String?) throws {
        let statement = try db.prepare(sql)
        let result = try statement.step() ? statement.text(0) : nil
        try check(result == expected, "Expected \(String(describing: expected)), got \(String(describing: result)) from \(sql).")
    }

    private static func checkExitWorkload(_ name: String, spec: Bool) throws {
        if CommandLine.arguments.dropFirst().first != "--case" {
            let child = try ChildRun.run(["--case", name], timeout: 15)
            let prefix = "roc-native-macos: observatory recording to "
            let suffix = " (full)"
            let announcement = child.errorText.split(separator: "\n").first {
                $0.hasPrefix(prefix) && $0.hasSuffix(suffix)
            }
            let path = announcement.map { String($0.dropFirst(prefix.count).dropLast(suffix.count)) }
            defer {
                if let path {
                    for suffix in ["-shm", "-wal", ""] { try? FileManager.default.removeItem(atPath: path + suffix) }
                }
            }
            try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
            let capture = try require(path, "The shutdown child did not announce its capture.")
            let db = try SqliteLibrary(path: capture, flags: SqliteLibrary.reader)
            try expect(db, "SELECT value FROM metadata WHERE key='final_state'", "complete")
            // The real engine drop still appears in the raw capture, after
            // the cutoff that preserves the state in the survivor report.
            try expect(db, """
                SELECT COUNT(*) FROM allocations JOIN metadata
                WHERE key='alloc_workload_cutoff_ns'
                    AND ((kind='alloc' AND bytes=123457 AND ts_ns<CAST(value AS INTEGER))
                         OR (kind='free' AND prior_bytes=123457 AND ts_ns>=CAST(value AS INTEGER)))
                """, "2")
            return
        }

        Observe.start(.init(detail: .full, lossless: true,
                            destination: FileManager.default.temporaryDirectory.path, sampleRate: 1))
        let state = rocAlloc(123_457, 16)
        var stub = HostSplitTests.mountStub(state: state)
        stub.dropCall = { state, commands, work in
            rocDealloc(state, 16)
            commands.releaseBytes()
            work.releaseBytes()
        }
        roc_test_engine_set_results(stub)
        let host = HostSplitTests.makeHost()
        let steps = SpecSteps("roc-spec 1")
        if spec { host.drive(steps) }
        host.start()
        stub.keys.releaseBytes()
        if spec {
            host.run(spec: steps)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 8))
            try check(false, "The spec did not reach its exit path.")
        } else {
            let app = AppDelegate(spec: nil)
            app.host = host
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }
    }

    static let cases: [Case] = [
        Case("ObserveAllocationTests.appWorkloadCutoff") {
            try checkExitWorkload("ObserveAllocationTests.appWorkloadCutoff", spec: false)
        },
        Case("ObserveAllocationTests.specWorkloadCutoff") {
            try checkExitWorkload("ObserveAllocationTests.specWorkloadCutoff", spec: true)
        },
        Case("ObserveAllocationTests.sampling") {
            let sampler = ObserveAllocationSampler(rate: 64)
            // The multiplicative hash maps 1 near the middle and 89
            // below the 1/64 threshold. Lower address bits are ignored.
            try check(sampler.weight(address: 16, bytes: 65_535) == 0, "An unsampled address was retained.")
            try check(sampler.weight(address: 16, bytes: 65_536) == 1, "A large block was not sampled.")
            try check(sampler.weight(address: 89 * 16, bytes: 32) == 64
                      && sampler.weight(address: 89 * 16 + 15, bytes: 32) == 64, "The sample used the wrong hash bits.")
            let all = ObserveAllocationSampler(rate: 1)
            try check(all.weight(address: 16, bytes: 0) == 1, "Rate 1 missed a zero-byte request.")
        },
        Case("ObserveAllocationTests.pageEntryPoints") {
            // Observe.start installs the process-lifetime allocator mode.
            // Run this case alone in a child to keep other tests in theirs.
            if CommandLine.arguments.dropFirst().first != "--case" {
                let child = try ChildRun.run(["--case", "ObserveAllocationTests.pageEntryPoints"])
                try check(!child.timedOut && child.reason == .exit && child.status == 0, child.errorText)
                return
            }
            try inDirectory { directory in
                Observe.start(.init(detail: .full, lossless: true, destination: directory, sampleRate: 1, detailBuffer: 1))
                let session = try require(Observe.current, "The recorder did not start.")
                let tick = ObserveTick(session, window: 0)
                let turn = tick.beginTurn()
                let old = rocAlloc(65_535, 64)
                try check(UInt(bitPattern: old) % 64 == 0, "Full recording broke page alignment.")
                old.storeBytes(of: UInt32(0x143A9475), as: UInt32.self)
                let grown = rocRealloc(old, 65_536, 64)
                try check(grown.load(as: UInt32.self) == 0x143A9475 && UInt(bitPattern: grown) % 64 == 0,
                          "The sampled reallocation broke data or alignment.")
                rocDealloc(grown, 64)
                let empty = rocRealloc(nil, 0, 16)
                rocDealloc(empty, 16)
                tick.finishTurn(turn, engineDone: session.now(), event: nil, handles: false, bytes: 17, layout: true)
                tick.recordCommand(turn: turn.id, opcode: 32, count: 1, bytes: 17)
                tick.finish()
                session.stop()

                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                try expect(db, "PRAGMA foreign_key_check", nil)
                try expect(db, "SELECT COUNT(*) FROM allocations WHERE turn_id=\(turn.id)", "5")
                try expect(db, """
                    SELECT group_concat(kind||':'||bytes||':'||coalesce(prior_bytes,-1)||':'||weight||':'||prior_weight)
                    FROM (SELECT * FROM allocations ORDER BY id)
                    """, "alloc:65535:-1:1:0,realloc:65536:65535:1:1,free:0:65536:0:1,realloc:0:-1:1:0,free:0:0:0:1")
                try expect(db, "SELECT COUNT(*) FROM commands JOIN turns ON turn_id=turns.id WHERE bytes=17", "1")
                try expect(db, "SELECT COUNT(*) FROM sqlite_schema WHERE name='allocations_by_address'", "1")
                try expect(db, "SELECT value FROM metadata WHERE key='deferred_indexes'", "built")
                try expect(db, "SELECT value FROM metadata WHERE key='alloc_sample_rate'", "1")
                try expect(db, "SELECT value FROM metadata WHERE key='alloc_sample_always_bytes'", "65536")
                try expect(db, "SELECT COUNT(*) FROM allocations WHERE at_ns=ts_ns", "5")
                try expect(db, "SELECT COUNT(*) FROM gaps", "0")
            }
        },
        Case("ObserveAllocationTests.workerEntryPoints") {
            try inDirectory { directory in
                let recording = try Observe(options: .init(detail: .full, lossless: true, destination: directory,
                                                          sampleRate: 1, detailBuffer: 1), onFailure: { print($0) }, onLimit: {})
                defer { recording.writer.stop() }
                try check(workerRuntimeHooks == nil, "Another case left worker hooks installed.")
                installWorkerHooks()
                defer { workerRuntimeHooks = nil }

                var stub = EngineStubResults()
                stub.workCall = { job, _ in
                    let action = job.bytes.first
                    job.releaseBytes()
                    if action == 2 {
                        _ = rocAlloc(23_457, 16)
                        return .empty  // A malformed answer discards this instance.
                    }
                    if action == 3 {
                        _ = rocAlloc(23_459, 16)
                        return .ownedBytes([0, 0, 0, 0])
                    }
                    for _ in 0..<12_000 {
                        let old = rocAlloc(397, 16)
                        let next = rocRealloc(old, 399, 16)
                        rocDealloc(next, 16)
                    }
                    return .ownedBytes([0, 0, 0, 0])
                }
                roc_test_engine_set_results(stub)
                let answered = DispatchSemaphore(value: 0)
                let retired = DispatchSemaphore(value: 0)
                WorkerRuntime.start(limit: 1)
                let worker = WorkerThread(seq: 7, observation: recording) { _, reply in
                    switch reply {
                    case .answered: answered.signal()
                    case .retired: retired.signal()
                    default: break
                    }
                }
                defer { worker.stop() }
                for job in UInt8(1)...3 {
                    worker.send(.run(JobOrder(id: UInt64(job), task: "allocation", mode: .work, payload: [job], files: [],
                                              prepare: [], prepareFiles: [], maxOutput: 0)))
                    try check(answered.wait(timeout: .now() + 15) == .success, "A lossless allocator job failed to return.")
                }
                let recordingDB = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
                try expect(recordingDB, "SELECT COUNT(*) FROM sqlite_schema WHERE name='allocations_by_address'", "0")
                recording.endAllocationWorkload()
                worker.stop()
                try check(retired.wait(timeout: .now() + 5) == .success, "The worker failed to retire.")
                recording.endAllocationWorkload() // A second exit request keeps the original boundary.
                try check(recording.writer.stop() == .complete, "The capture failed to close.")
                let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
                let rows = "(kind='alloc' AND bytes=397) OR (kind='realloc' AND bytes=399 AND prior_bytes=397) OR (kind='free' AND prior_bytes=399)"
                try expect(db, """
                    SELECT COUNT(*) FROM allocations JOIN threads ON threads.id=thread_id
                    WHERE (\(rows)) AND name GLOB 'roc-worker-*' AND turn_id>0
                    """, "36000")
                try expect(db, "SELECT SUM(weight*bytes-prior_weight*coalesce(prior_bytes,0)) FROM allocations", "0")
                try expect(db, """
                    SELECT SUM(weight*bytes-prior_weight*coalesce(prior_bytes,0))
                    FROM allocations JOIN metadata
                    WHERE key='alloc_workload_cutoff_ns' AND ts_ns<CAST(value AS INTEGER)
                    """, "23459")
                try expect(db, "SELECT COUNT(*) FROM allocations WHERE kind='free' AND prior_bytes=23457 AND turn_id>0", "1")
                try expect(db, "SELECT COUNT(*) FROM allocations WHERE kind='free' AND prior_bytes=23459 AND turn_id=0", "1")
                try expect(db, """
                    WITH touches AS (
                        SELECT address, ts_ns, id, 1 AS role FROM allocations WHERE weight>0
                        UNION ALL
                        SELECT CASE kind WHEN 'free' THEN address ELSE prior_address END,
                               ts_ns, id, 0 AS role FROM allocations WHERE prior_weight>0
                    ), ordered AS (
                        SELECT role, LEAD(role) OVER (PARTITION BY address ORDER BY ts_ns,id,role) AS next_role
                        FROM touches
                    )
                    SELECT COUNT(*) FROM ordered WHERE role=1 AND (next_role IS NULL OR next_role=1)
                    """, "0")
                try expect(db, "SELECT COUNT(*) FROM gaps", "0")
                try expect(db, "PRAGMA foreign_key_check", nil)
            }
        },
        Case("ObserveAllocationTests.losslessIdleProducers") {
            let wake = DispatchSemaphore(value: 0)
            let lane = ObserveDetailLane(capacity: 1 << 20, lossless: true, wake: { wake.signal() })
            defer { lane.close() }
            let chunkCount = (1 << 20) / ObserveDetailLane.chunkBytes
            var idle = (1...chunkCount).map { ObserveDetailProducer(thread: Int64($0)) }
            let data: [UInt8] = [1]
            for slot in idle.indices {
                try check(data.withUnsafeBytes { lane.record(.allocations, $0, producer: &idle[slot]) },
                          "An idle producer could not write its first row.")
            }
            try check(idle.filter { $0.hasChunk }.count == chunkCount - 1 && lane.hasPending,
                      "All lossless slots could be held as partial chunks.")
            try check(wake.wait(timeout: .now() + 1) == .success, "The last producer did not wake the writer.")

            let finished = DispatchSemaphore(value: 0)
            let accepted = Mutex(false)
            let thread = Thread {
                var extra = ObserveDetailProducer(thread: Int64(chunkCount + 1))
                let result = data.withUnsafeBytes { lane.record(.allocations, $0, producer: &extra) }
                accepted.withLock { $0 = result }
                finished.signal()
            }
            thread.start()
            try check(wake.wait(timeout: .now() + 5) == .success && lane.waitingProducers == 1,
                      "Producer seventeen did not wait for the published chunk.")
            let batch = lane.takeBatch()
            try check(batch.recordCount == 1 && batch.losses.isEmpty, "No published chunk was available to drain.")
            lane.commit(batch)
            try check(finished.wait(timeout: .now() + 5) == .success && accepted.withLock { $0 },
                      "Producer seventeen did not resume after the commit.")
            lane.close()
            let tail = lane.takeBatch()
            try check(tail.recordCount == chunkCount && tail.losses.isEmpty, "Closing lost an idle producer's rows.")
            lane.commit(tail)
        },
        Case("ObserveAllocationTests.detailDropsAndCutoff") {
            try inDirectory { directory in
                for cutOff in [false, true] {
                    let output = try ObserveOutput.reserve(directory + "/\(cutOff).db")
                    let origin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                    let options = Settings.Observation(detail: .full)
                    let entered = DispatchSemaphore(value: 0)
                    let resume = DispatchSemaphore(value: 0)
                    let writer = try ObserveWriter(lossless: false, detailCapacity: ObserveDetailLane.chunkBytes, makeSink: {
                        let database = try ObserveDatabase(output: output, options: options, ui: 1, origin: origin)
                        return GatedDetailSink(database, entered: entered, resume: resume, cutOff: cutOff)
                    })
                    defer {
                        resume.signal()
                        writer.stop()
                    }

                    writer.recordLog("notice", "hold", thread: 1, ui: 1, at: 1, id: 1, turn: 0)
                    try check(entered.wait(timeout: .now() + 5) == .success, "The writer did not reach the gate.")
                    let lane = try require(writer.detailLane, "The detail lane did not start.")
                    var producer = ObserveDetailProducer(thread: 2)
                    let attempts = 2_400
                    var accepted = 0
                    for address in 1...attempts {
                        let row = ObserveRecord([2, Int64(address), 0, 0, Int64(address * 16), 0, 32, -1, 1, 0])
                        if row.bytes.withUnsafeBytes({ lane.record(.allocations, $0, producer: &producer) }) {
                            accepted += 1
                        }
                    }
                    try check(accepted > 0 && accepted < attempts / 2, "The full pool did not drop a majority of detail rows.")
                    try check(lane.reservedBytes == ObserveDetailLane.chunkBytes, "Detail exceeded the pool cap.")
                    writer.recordLog("notice", "after allocations", thread: 1, ui: 1, at: 2, id: 2, turn: 0)
                    resume.signal()
                    try check(writer.stop() == (cutOff ? .outputLimit : .complete), "Unexpected writer state.")

                    let db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.reader)
                    let committed = cutOff ? 0 : accepted
                    let lost = attempts - committed
                    try expect(db, "SELECT COUNT(*) FROM allocations", String(committed))
                    try expect(db, "SELECT COUNT(*) FROM logs", cutOff ? "1" : "2")
                    try expect(db, "SELECT status||','||dropped FROM measurement_status WHERE family='allocations'", "partial,\(lost)")
                    try expect(db, "SELECT SUM(dropped) FROM gaps WHERE family='allocations' AND thread_id=2", String(lost))
                    try expect(db, "SELECT COUNT(*) FROM sqlite_schema WHERE name='allocations_by_address'", cutOff ? "0" : "1")
                    let summary = try ObserveSummary(db: db).render()
                    try check(summary.contains("detail lost") && summary.contains("advice"), "The exit summary omitted detail pressure.")
                    try expect(db, "PRAGMA foreign_key_check", nil)
                }
            }
        },
        Case("ObserveAllocationTests.summaryFirstAndShortChunkBoost") {
            let entered = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
            let writes = DetailWrites()
            let pressure = ObserveDetailLane.batchBytes / ObserveDetailLane.chunkBytes
            let writer = try ObserveWriter(lossless: false, detailCapacity: 2 * ObserveDetailLane.batchBytes, makeSink: {
                PriorityDetailSink(entered: entered, resume: resume, writes: writes)
            })
            defer {
                resume.signal()
                writer.stop()
            }
            writer.record(.logs, [])
            try check(entered.wait(timeout: .now() + 5) == .success, "The writer did not reach the gate.")
            let lane = try require(writer.detailLane, "The detail lane did not start.")
            var producer = ObserveDetailProducer(thread: 2)
            let payload: [UInt8] = [1]
            for _ in 0...pressure {
                try check(payload.withUnsafeBytes { lane.record(.allocations, $0, producer: &producer) },
                          "The prepared backlog did not fit.")
                lane.flush(&producer)
            }
            // Mostly empty chunks still occupy their full allocation in
            // each batch. Payload backlog is a separate gauge.
            try check(lane.backlogBytes < ObserveDetailLane.chunkBytes && lane.underPressure,
                      "The batch budget stopped using whole chunk storage.")
            writer.record(.logs, [])
            resume.signal()
            try check(writer.stop() == .complete, "The writer did not drain priority batches.")
            try check(writes.value.withLock({ $0 }) == [
                DetailWrite(priority: QOS_CLASS_UTILITY.rawValue, summaryFirst: true, allocations: 0),
                DetailWrite(priority: QOS_CLASS_USER_INITIATED.rawValue, summaryFirst: true, allocations: pressure),
                DetailWrite(priority: QOS_CLASS_UTILITY.rawValue, summaryFirst: false, allocations: 1),
            ], "The writer split or prioritized the backlog incorrectly.")
        },
        Case("ObserveAllocationTests.deferredIndexHonorsLimit") {
            try inDirectory { directory in
                let runs: [(Bool, Int64)] = [(true, 2), (false, 1), (true, 1)]
                for (reporting, maxMiB) in runs {
                    let output = try ObserveOutput.reserve(directory + "/index-\(maxMiB)-\(reporting).db")
                    let origin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                    let options = Settings.Observation(detail: .full, lossless: true, maxMiB: maxMiB)
                    let messages = Mutex<[String]>([])
                    let report = reporting ? ObserveReport(path: output.path, limitMessage: "index limit") {
                        message in messages.withLock { $0.append(message) }
                    } : nil
                    let limited = DispatchSemaphore(value: 0)
                    let writer = try ObserveWriter(lossless: true, detailCapacity: 2 << 20, report: report, makeSink: {
                        try ObserveDatabase(output: output, options: options, ui: 1, origin: origin)
                    }, reportOutputLimit: { limited.signal() })
                    defer { writer.stop() }
                    let lane = try require(writer.detailLane, "The detail lane did not start.")
                    var producer = ObserveDetailProducer(thread: 1)
                    let count: Int64 = 12_000
                    for i in 1...count {
                        let row = ObserveRecord([1, 1_000_000_000_000 + 1024*i, 10_251, 0,
                                                 0x7FFF_0000_0000 + 16*i, 0, 65_536, -1, 1, 0])
                        try check(row.bytes.withUnsafeBytes { lane.record(.allocations, $0, producer: &producer) },
                                  "The data batch exceeded its size limit.")
                    }
                    let bounded = maxMiB == 1
                    try check(writer.stop() == (bounded ? .outputLimit : .complete), "Wrong deferred index verdict.")
                    let db = try SqliteLibrary(path: output.path, flags: SqliteLibrary.reader)
                    try expect(db, "SELECT COUNT(*) FROM allocations", String(count))
                    try expect(db, "SELECT COUNT(*) FROM gaps", "0")
                    try expect(db, "SELECT value FROM metadata WHERE key='final_state'", bounded ? "output_limit" : "complete")
                    try expect(db, "SELECT value FROM metadata WHERE key='clean_shutdown'", bounded ? "0" : "1")
                    try expect(db, "SELECT value FROM metadata WHERE key='deferred_indexes'", bounded ? "pending" : "built")
                    try expect(db, "SELECT COUNT(*) FROM sqlite_schema WHERE name='allocations_by_address'", bounded ? "0" : "1")
                    try expect(db, "SELECT output_bytes>1048576 FROM recorder_health", bounded ? "0" : "1")
                    try expect(db, "SELECT output_limited FROM recorder_health", bounded ? "1" : "0")
                    try expect(db, "SELECT status FROM measurement_status WHERE family='allocations'", bounded ? "partial" : "complete")
                    if bounded {
                        try check(limited.wait(timeout: .now() + 5) == .success, "Lossless recording did not call its limit hook.")
                        if reporting {
                            try check(messages.withLock { $0.contains("index limit") && $0.contains { $0.contains("output_limit") } },
                                      "The reporter printed a stale clean summary or omitted the output-limit diagnostic.")
                        }
                    }
                }
            }
        },
        Case("ObserveAllocationTests.crashKeepsIndexPending") {
            try inDirectory { directory in
                let session = try Observe(options: .init(detail: .full, destination: directory, sampleRate: 1),
                                          onFailure: { print($0) }, onLimit: {})
                session.recordPageAllocation(.alloc, address: 16, bytes: 400)
                try check(session.writer.stop(crashed: true) == .appCrashed, "The crash drain failed.")
                let db = try SqliteLibrary(path: session.output.path, flags: SqliteLibrary.reader)
                try expect(db, "SELECT COUNT(*) FROM allocations", "1")
                try expect(db, "SELECT COUNT(*) FROM sqlite_schema WHERE name='allocations_by_address'", "0")
                try expect(db, "SELECT value FROM metadata WHERE key='deferred_indexes'", "pending")
                try expect(db, "SELECT COUNT(*) FROM metadata WHERE key='alloc_workload_cutoff_ns'", "0")
            }
        },
    ]
}
