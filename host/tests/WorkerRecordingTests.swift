import EngineStub
import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

@MainActor
enum WorkerRecordingTests {
    static let cases: [Case] = [
        Case("WorkerRecordingTests.heldReplies", driveHeldReplies),
        Case("WorkerRecordingTests.serviceCapture", process: .own, driveService),
        Case("WorkerRecordingTests.processorTimeFollowsTheJob", followProcessorTime),
        Case("WorkerRecordingTests.aStoppedWaitForADatabaseIsRecorded", process: .own, driveStoppedWaits),
    ]

    /// A job that computes on two threads, one that waits as long, and one that
    /// still runs when the page goes away.
    private static func followProcessorTime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = try Observe(options: .init(lossless: true, destination: directory.path), onFailure: { print($0) }, onLimit: {})
        defer { recording.writer.stop() }
        let ui = recording.ui
        func timing(_ name: String, _ id: UInt64) -> WorkerJobTiming {
            let timing = WorkerJobTiming(ObservedEffect(recording, id: id, kind: 8), task: name)
            timing.started = timing.queued
            return timing
        }
        func onThread(_ body: @escaping @Sendable () -> Void) {
            let done = DispatchSemaphore(value: 0)
            Thread { body(); done.signal() }.start()
            done.wait()
        }
        let compute: @Sendable () -> Void = {
            let start = HostClock.threadCPU()
            while HostClock.threadCPU() - start < 10_000_000 {}
        }
        let moves = timing("moves", 1), waits = timing("waits", 2), runs = timing("runs", 3)
        onThread { moves.run(on: ui); compute(); moves.wait() }
        onThread { moves.run(on: ui); compute(); moves.pause(); moves.markEnded() }
        onThread { waits.run(on: ui); usleep(20_000); waits.pause(); waits.markEnded() }
        let computed = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        Thread { runs.run(on: ui); compute(); computed.signal(); release.wait(); runs.pause() }.start()
        computed.wait()
        usleep(1_000)
        moves.record(outcome: .ok)
        waits.record(outcome: .ok)
        runs.record(outcome: .cancelled)
        release.signal()
        try check(recording.writer.stop() == .complete, "The recording failed.")
        let db = try SqliteLibrary(path: recording.output.path, flags: SqliteLibrary.reader)
        let jobs = try db.prepare("SELECT task, cpu_ns, run_ns FROM worker_jobs ORDER BY effect_id")
        for (task, least, most) in [("moves", Int64(20_000_000), Int64.max), ("waits", 0, 10_000_000), ("runs", 9_900_000, Int64.max)] {
            try check(try jobs.step() && jobs.text(0) == task, "The job \(task) is missing.")
            let cpu = jobs.integer(1) ?? -1
            try check(cpu >= least && cpu < most, "The job \(task) has \(cpu) ns of processor time in \(jobs.integer(2) ?? 0) ns.")
        }
    }

    private static func driveHeldReplies() throws {
        let spec = SpecSteps("roc-spec 1\n0\tpool\t2\n0\thold-answers\n1\thold-answers\n2\tawait-work\n")
        let hold = spec.lines[2], wait = spec.lines[3]
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        try ServiceTableTests.recording(spec: spec, configure: { $0.workCall = workerRecordingStub }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            @MainActor func startHold() throws {
                if case .next = host.perform(hold) { return }
                try check(false, "The hold step failed.")
            }
            @MainActor func releaseHold() throws {
                guard case .later(let work) = host.perform(wait) else { throw ItfProblem("Await-work did not wait for the jobs.") }
                var released = false
                Task { @MainActor in if case .awaitWork = await work() { released = true } }
                try MainLoop.wait { released }
            }
            @MainActor func waitForHeld(_ count: Int) throws {
                try MainLoop.wait { service.work.heldAnswers?.count == count }
            }

            // The setup holds from before the page's first effect.
            host.apply([0] + effect(1), layout: false)
            try waitForHeld(1)
            host.apply([0] + effect(3), layout: false)
            try waitForHeld(2)
            try startHold()
            try check(ServiceTableTests.received.isEmpty && host.pending.requests == 2,
                      "A held answer completed its request.")
            try releaseHold()
            try check(ServiceTableTests.received.map(\.id) == [1, 3] && host.pending.requests == 0,
                      "Await-work did not deliver the held answers in order.")

            try startHold()
            host.apply([0] + effect(4), layout: false)
            try waitForHeld(1)
            host.apply([0] + ServiceTableTests.cancel(4), layout: false)
            try check(service.work.schedule.counts.stopped == 0 && service.work.heldAnswers?.count == 0
                      && host.pending.requests == 0, "Cancelling a held answer kept it, or stopped a worker that was done.")
            host.apply([0] + effect(5, input: 1), layout: false)
            try waitForHeld(1)
            try releaseHold()
            try check(ServiceTableTests.received.map(\.id) == [1, 3, 5] && host.pending.requests == 0,
                      "Superseding a held answer delivered a stale frame or lost the replacement.")

            try startHold()
            host.apply([0] + effect(6, input: 1, timeout: 60_000), layout: false)
            try waitForHeld(1)
            try check(service.work.schedule.nextDeadline == nil && service.work.schedule.running == 0,
                      "A held answer kept its job's deadline or its worker's slot.")
            try releaseHold()
            try check(ServiceTableTests.received.map(\.id) == [1, 3, 5, 6], "A job that ended in time had no answer.")
            try startHold()

            host.apply([0] + effect(7, input: 1), layout: false)
            try waitForHeld(1)
            host.stop()
            try check(service.work.heldAnswers == nil && host.pending.requests == 0
                      && ServiceTableTests.received.map(\.id) == [1, 3, 5, 6],
                      "Teardown retained or delivered a held answer.")
        }
    }

    // Own the process-wide recorder in a child so the other suites can use
    // the host without a recorder.
    private static func driveService() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        Observe.start(.init(lossless: true, destination: directory.path))
        let capture = try require(Observe.current, "The worker capture did not start.")
        defer { capture.stop() }
        installWorkerHooks()

        defer {
            workerRecordingRelease.signal()
            workerRecordingReleaseStopped.signal()
        }
        var releasedAt: [Int64: Int64] = [:]
        var shutdownEnd: Int64 = 0
        try ServiceTableTests.recording(configure: { $0.workCall = workerRecordingStub }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = 1
            // The jobs here block their threads. Once their slice was over the next would start.
            service.holdClock()
            host.apply([0] + effect(1), layout: false)
            try MainLoop.wait { ServiceTableTests.received.count == 1 }
            host.apply([0] + effect(2, finish: true), layout: false)
            try MainLoop.wait { workerRecordingEntered.load(ordering: .acquiring) == 2 }

            host.apply([0] + effect(3) + effect(4, timeout: 100), layout: false)
            service.pumpWork()
            host.apply([0] + ServiceTableTests.cancel(3), layout: false)
            try check(service.moveClock(by: 100), "The clock did not move.")
            service.endOverdue()
            try MainLoop.wait { ServiceTableTests.received.map(\.id) == [1, 4] }
            host.apply([0] + ServiceTableTests.cancel(2), layout: false)
            try check(host.request(2) == nil && host.pending.requests == 1,
                      "The cancelled flight should close while await-work still counts the finishing worker.")

            releasedAt[2] = capture.now()
            workerRecordingRelease.signal()
            try MainLoop.wait { service.work.schedule.counts.dropped == 1 }
            try check(host.pending.requests == 0, "The finishing worker leaked its pending-work claim.")
            host.apply([0] + effect(5, timeout: 60_000), layout: false)
            try MainLoop.wait { workerRecordingEntered.load(ordering: .acquiring) == 5 }
            weak let timedWorker = service.work.workers.values.first
            try expire(5, service)
            try MainLoop.wait { ServiceTableTests.received.map(\.id) == [1, 4, 5] }
            releasedAt[5] = capture.now()
            workerRecordingRelease.signal()
            try MainLoop.wait { timedWorker == nil }

            let path = directory.appendingPathComponent("empty.txt")
            try Data().write(to: path)
            let file = try require(FileEntry.open(path.path).file, "Could not open the empty file.")
            let boxes = try (0..<pageHandleCapacity).map { _ in
                try require(host.pageHandles.mint(file, as: .file), "Could not fill the page's file table.")
            }
            host.apply([0] + effect(6, file: RocBoxU64.value(of: boxes[0])), layout: false)
            try MainLoop.wait { ServiceTableTests.received.count == 4 }
            let fault = Wire.serviceAnswer(tag: 11, [WorkFault.resourceLimit.rawValue], handleCount: 0, last: true)
            try check(ServiceTableTests.received.last == .init(id: 6, bytes: fault),
                      "A worker file rejected by the page must answer with ResourceLimit.")
            try check(host.pageHandles.liveCount(of: .file) == pageHandleCapacity,
                      "The worker reply changed the full file table.")
            for box in boxes { host.pageHandles.releaseUnsent(box) }

            // Retire the host with a stopped job and a finishing job still
            // inside their guards. Both must be recorded before either exits.
            host.apply([0] + effect(7), layout: false)
            try MainLoop.wait { workerRecordingEntered.load(ordering: .acquiring) == 7 }
            weak let stoppedWorker = service.work.workers.values.first
            host.apply([0] + ServiceTableTests.cancel(7), layout: false)
            host.apply([0] + effect(8, finish: true), layout: false)
            try MainLoop.wait { workerRecordingEntered.load(ordering: .acquiring) == 8 }
            weak let finishingWorker = service.work.workers.values.first
            weak let finishingJob = service.work.jobs.values.first
            host.apply([0] + ServiceTableTests.cancel(8) + effect(9), layout: false)
            host.stop()
            shutdownEnd = capture.now()
            try check(service.work.workers.isEmpty && finishingJob == nil && host.pending.requests == 0,
                      "Teardown retained a worker, job, or pending-work claim.")
            workerRecordingRelease.signal()
            workerRecordingReleaseStopped.signal()
            try MainLoop.wait { finishingWorker == nil && stoppedWorker == nil }
            try check(ServiceTableTests.received.map(\.id) == [1, 4, 5, 6], "A stopped worker delivered an answer.")
        }
        try check(capture.writer.stop() == .complete, "The worker capture failed to close.")
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        try checkJobs(db, releasedAt: releasedAt, shutdownEnd: shutdownEnd)
        try checkActions(db)
        // 3 left while it waited, and the pool had been asked to look for it.
        // The end of 4 asks it again, so cancelling 2 adds none, and later 2 answers. 5 was
        // stopped, which the main thread hears later.
        let wakes = try db.prepare("""
            SELECT group_concat(line, ', ') FROM (
              SELECT w.id || ' ' || r.part || ' ' || r.count AS line
              FROM request_work r JOIN (SELECT DISTINCT request, effect_id AS id FROM effects) w ON w.request = r.request
              WHERE r.op = 'main-wake' AND w.id IN (2, 3, 5) ORDER BY w.id, r.part)
            """)
        let found = try wakes.step() ? wakes.text(0) ?? "" : ""
        try check(found == "2 after-end 1, 2 request 1, 3 after-end 1, 5 after-end 1, 5 request 2", "The jobs woke the main thread otherwise: \(found).")
        let summary = try ObserveSummary(db: db).render()
        try check(summary.contains("9 jobs, 1 ok,"), "The summary counted the rejected file reply as a success.")
    }

    /// A cancel, a timeout and the memory limit each stop a job in its wait.
    private static func driveStoppedWaits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        Observe.start(.init(lossless: true, destination: directory.path))
        let capture = try require(Observe.current, "The capture did not start.")
        defer { capture.stop() }
        installWorkerHooks()
        try ServiceTableTests.recording(configure: { $0.workCall = waitingForDatabaseStub }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = 1
            for id in 1...3 as ClosedRange<UInt64> {
                host.apply([0] + effect(id, timeout: id == 2 ? 60_000 : 0, memory: id == 3 ? 1 : 0), layout: false)
                try MainLoop.wait { workerRecordingEntered.load(ordering: .acquiring) == id }
                if id == 1 { host.apply([0] + ServiceTableTests.cancel(id), layout: false) }
                if id == 2 { try expire(id, service) }
                try MainLoop.wait { host.pending.requests == 0 && service.work.schedule.leaving == 0 }
            }
            let fault = Wire.serviceAnswer(tag: 11, [WorkFault.outOfMemory.rawValue], handleCount: 0, last: true)
            try check(ServiceTableTests.received.last == .init(id: 3, bytes: fault), "The memory limit did not stop the job.")
        }
        try check(capture.writer.stop() == .complete, "The capture failed to close.")
        let db = try SqliteLibrary(path: capture.output.path, flags: SqliteLibrary.reader)
        let waits = try db.prepare("SELECT group_concat(arg) FROM (SELECT arg FROM spans WHERE span = 'database-busy' ORDER BY arg)")
        let found = try waits.step() ? waits.text(0) ?? "" : ""
        try check(found == "1,2,3", "The recording has the waits of the jobs \(found).")
    }

    /// End a job with a 60 s timeout, as the pool's timer would.
    private static func expire(_ id: UInt64, _ service: WorkService) throws {
        let job = try require(service.work.requested[id], "Job \(id) was not in flight.")
        try check(service.work.schedule.nextDeadline == job.end(after: 60_000), "The pool's timer had another job's deadline.")
        service.endOverdue(at: job.end(after: 60_000))
    }

    private static let task = String(repeating: "a", count: 127) + "é"

    private static func effect(_ id: UInt64, input: UInt8? = nil, timeout: UInt32 = 0, finish: Bool = false, file: UInt64? = nil, memory: UInt32 = 0) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, task)
        Wire.putU32(&body, 1)
        body.append(input ?? UInt8(id))
        Wire.putU32(&body, file == nil ? 0 : 1)
        if file != nil {
            Wire.putU64(&body, 0)
            Wire.putU64(&body, 0)
        }
        Wire.putU32(&body, timeout)
        Wire.putU32(&body, memory)
        body += [1, finish ? 2 : 1, 0]
        return ServiceTableTests.effect(id, kind: 8, handles: file.map { [$0] } ?? [], body: body)
    }

    private static func checkJobs(_ db: SqliteLibrary, releasedAt: [Int64: Int64], shutdownEnd: Int64) throws {
        let jobs = try db.prepare("""
            SELECT effect_id, outcome, wait, task, rtrim(threads.name, '0123456789'), queued_ns, worker_jobs.started_ns, ended_ns, run_ns,
              (SELECT coalesce(sum(end_ns-start_ns), 0) FROM spans
               WHERE arg = effect_id AND span = 'roc-work' AND spans.thread_id = worker_jobs.thread_id),
              (SELECT max(end_ns) FROM spans
               WHERE arg = effect_id AND span = 'roc-work' AND spans.thread_id = worker_jobs.thread_id),
              (SELECT ts_ns FROM effects
               WHERE effects.effect_id = worker_jobs.effect_id AND event IN ('cancelled', 'timed-out'))
            FROM worker_jobs JOIN threads ON worker_jobs.thread_id = threads.id ORDER BY effect_id
            """)
        let expected = [
            ("ok", "none", "roc-worker-"), ("cancelled", "none", "roc-worker-"),
            ("cancelled", "cpu", "ui"), ("timeout", "cpu", "ui"), ("timeout", "none", "roc-worker-"),
            ("failed", "none", "roc-worker-"), ("cancelled", "none", "roc-worker-"), ("cancelled", "none", "roc-worker-"),
            ("cancelled", "none", "ui"),
        ]
        for (index, (outcome, wait, thread)) in expected.enumerated() {
            let id = Int64(index + 1)
            try check(try jobs.step() && jobs.integer(0) == id, "Missing worker job \(id).")
            try check(jobs.text(1) == outcome && jobs.text(2) == wait && jobs.text(4) == thread,
                      "Worker job \(id) lost its outcome, wait reason or kind of thread.")
            try check(jobs.text(3) == String(task.dropLast()), "The task was not truncated at a UTF-8 boundary.")
            let queued = try require(jobs.integer(5), "The job had no queue time.")
            let started = try require(jobs.integer(6), "The job had no dispatch time.")
            let ended = try require(jobs.integer(7), "The job had no end time.")
            let run = try require(jobs.integer(8), "The job had no run time.")
            try check(queued <= started && started <= ended && run <= ended - started && run == jobs.integer(9),
                      "Worker job \(id) disagrees with its guarded call times.")
            try check(thread == "ui" ? (run == 0 && started == ended) : run > 0,
                      "Worker job \(id) has the wrong execution time for its dispatch state.")
            if [2, 5, 7, 8].contains(id) {
                let terminal = try require(jobs.integer(11), "The effect had no terminal event.")
                let workEnd = try require(jobs.integer(10), "The job had no guarded call.")
                try check(terminal < workEnd && workEnd <= ended,
                          "Worker job \(id) lost guarded execution after the effect ended.")
                if let release = releasedAt[id] {
                    try check(workEnd >= release, "Worker job \(id) closed its guard before the worker could return.")
                } else {
                    try check(workEnd == ended && ended <= shutdownEnd,
                              "Worker job \(id) was not closed at host teardown.")
                }
            }
        }
        try check(try !jobs.step(), "A worker job was recorded twice.")
    }

    private static func checkActions(_ db: SqliteLibrary) throws {
        let crossing = [("ui", "effect"), ("ui", "startWork"), ("ui", "post")]
        try checkActions(db, id: 1, actions: crossing + [
            ("roc-worker-", "resultPosted"), ("ui", "resultDelivered"), ("ui", "workerReplied"), ("ui", "send"),
        ])
        try checkActions(db, id: 2, actions: crossing + [("ui", "cancelEffect"), ("roc-worker-", "resultPosted")])
        try checkActions(db, id: 6, actions: crossing + [
            ("roc-worker-", "resultPosted"), ("ui", "resultDelivered"), ("ui", "workerReplied"), ("ui", "send"),
        ])
    }

    private static func checkActions(_ db: SqliteLibrary, id: Int, actions: [(String, String)]) throws {
        let steps = try db.prepare("""
            SELECT rtrim(threads.name, '0123456789'), action, transitions.turn_id, worker_jobs.id FROM transitions
            JOIN threads ON transitions.thread_id = threads.id
            JOIN worker_jobs ON transitions.instance = 'effect-' || worker_jobs.id
            WHERE model = 'effect_records' AND kind = 'step' AND effect_id = \(id) ORDER BY seq
            """)
        for (thread, action) in actions {
            try check(try steps.step() && steps.text(0) == thread && steps.text(1) == action,
                      "Worker job \(id) lost or reordered \(action).")
            if action == "resultPosted" {
                try check(steps.integer(2) == steps.integer(3), "The worker continued under another job's capture id.")
            }
        }
        try check(try !steps.step(), "Worker job \(id) emitted an extra transition.")
    }
}

// The stub stores a C function pointer and cannot capture the gate.
// Only the isolated child uses these signals.
private let workerRecordingEntered = Atomic<UInt8>(0)
private let workerRecordingRelease = DispatchSemaphore(value: 0)
private let workerRecordingReleaseStopped = DispatchSemaphore(value: 0)

private func seeBusyDatabase(_ bytes: RocList) -> UInt8 {
    let id = bytes.bytes.last ?? 0
    bytes.releaseBytes()
    [2, id].withUnsafeBytes { WorkerContext.job("test").pointee.thread.files.busy.saw([SqliteAnswer.busy], to: $0, on: 1) }
    workerRecordingEntered.store(id, ordering: .releasing)
    return id
}

// The stop unwinds this, so it holds nothing of Swift's.
private func waitingForDatabaseStub(_ bytes: RocList, _ handles: RocList) -> RocList {
    if seeBusyDatabase(bytes) == 3 { rocDealloc(rocAlloc(2 << 20, 16), 16) }
    runUntilStopped()
}

private func workerRecordingStub(_ bytes: RocList, _ handles: RocList) -> RocList {
    let id = bytes.bytes.last ?? 0
    bytes.releaseBytes()
    if let elements = handles.elements {
        // Echo the input file's worker token and release the owned list and
        // box. WorkerThread resolves the token before draining the table.
        let box = elements.load(as: UnsafeMutableRawPointer.self)
        var reply: [UInt8] = []
        Wire.putU32(&reply, 1)
        Wire.putU64(&reply, RocBoxU64.value(of: box))
        rocDealloc(RocBoxU64.allocation(of: box), RocBoxU64.alignment)
        rocDealloc(elements - Int(ROC_BOX_U64_LIST_HEADER_BYTES), RocBoxU64.alignment)
        return .ownedBytes(reply)
    }
    if [2, 5, 7, 8].contains(id) {
        workerRecordingEntered.store(id, ordering: .releasing)
        let release = id == 7 ? workerRecordingReleaseStopped : workerRecordingRelease
        guard release.wait(timeout: .now() + 8) == .success else {
            fatal("The worker recording test did not release the blocked job.")
        }
    }
    return .ownedBytes([0, 0, 0, 0])
}
