import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import Synchronization

@MainActor
enum ObserveThreadsModelTests {
    static let model = "observe_threads"

    static let cases: [Case] = [
        Case("ObserveThreadsModelTests.workerExitsDuringSampleTest") { try workerExitsDuringSample() },
        Case("ObserveThreadsModelTests.fullSampleQueueDropsTest") { try fullSampleQueueDrops() },
        Case("ObserveThreadsModelTests.concurrentQueueWrap") { try concurrentQueueWrap() },
        Case("ObserveThreadsModelTests.exitSurvivesRecordPressure") { try exitSurvivesRecordPressure() },
        Case("ObserveThreadsModelTests.registrationsReserveBoundedExitSpace") { try boundedExitSpace() },
        Case("ObserveThreadsModelTests.wakeupsAreCounted") {
            let before = ObserveSampler.wakeups()
            for _ in 0..<20 { usleep(2_000) }
            try check(ObserveSampler.wakeups() > before, "Twenty sleeps woke nothing, by the sampler's count.")
        },
    ]

    nonisolated private static func makeSample(_ snapshot: ObserveThreadRegistry.Snapshot) -> ObserveSample {
        ObserveSample(threads: snapshot, workingSet: 20_000_000, footprint: 18_000_000,
                      systemThreads: 12, wakeups: 40, openFiles: 9, handles: [(.file, 2)], gauges: ObserveGauges.State(), recorderBytes: 100, backlog: 0)
    }

    private static func workerExitsDuringSample() throws {
        let reading = DispatchSemaphore(value: 0)
        let finishRead = DispatchSemaphore(value: 0)
        let exiting = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        let sampled = DispatchSemaphore(value: 0)
        let result = Mutex<ObserveThreadRegistry.Snapshot?>(nil)
        let exitTime = Mutex<Int64?>(nil)
        let registry = ObserveThreadRegistry { port in
            reading.signal()
            guard port == 17, finishRead.wait(timeout: .now() + 5) == .success else { return nil }
            return (30, 10)
        }

        _ = registry.registerThread(1, name: "roc-worker-1", port: 17) { 1 }
        Thread.detachNewThread {
            let snapshot = registry.sample { 2 }
            result.withLock { $0 = snapshot }
            sampled.signal()
        }
        defer { finishRead.signal() }
        try check(reading.wait(timeout: .now() + 5) == .success, "The sampler did not read the live port.")
        Thread.detachNewThread {
            exiting.signal()
            let at = registry.threadExit(1) { 3 }
            exitTime.withLock { $0 = at }
            exited.signal()
        }
        try check(exiting.wait(timeout: .now() + 5) == .success, "The worker did not try to exit.")
        try check(exited.wait(timeout: .now() + .milliseconds(30)) == .timedOut,
                  "The worker retired its Mach port during thread_info.")
        finishRead.signal()
        try check(sampled.wait(timeout: .now() + 5) == .success, "The CPU sample did not return.")
        try check(exited.wait(timeout: .now() + 5) == .success, "The worker could not retire its Mach port.")
        try check(exitTime.withLock { $0 } == 3 && registry.threadExit(1) { 4 } == nil,
                  "The worker exit was not recorded exactly once.")

        let queue = ObserveSampleQueue()
        let first = try require(result.withLock { $0 }, "The registry discarded the in-flight sample.")
        queue.queueSample(makeSample(first))
        queue.queueSample(makeSample(registry.sample { 4 }))
        let rows = queue.take().samples
        try check(rows.map(\.threads.at) == [2, 4] && rows.map(\.threads.live) == [1, 0] &&
                  rows.map { $0.threads.cpu.map(\.thread.id) } == [[1], []] && rows[0].threads.cpu[0].user == 30,
                  "A retired port was sampled or the in-flight sample was lost.")
    }

    private static func concurrentQueueWrap() throws {
        let queue = ObserveSampleQueue()
        let published = DispatchSemaphore(value: 0)
        let checkpoint = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let rounds = 2_048
        Thread.detachNewThread {
            for at in 1...rounds {
                let entry = ObserveThreadRegistry.Entry(id: 1, name: "roc-worker-1", started: 0, port: 1)
                let cpu = ObserveThreadRegistry.CPU(thread: entry, user: Int64(at), system: 0)
                let snapshot = ObserveThreadRegistry.Snapshot(at: Int64(at), live: 1, cpu: [cpu])
                queue.queueSample(makeSample(snapshot))
                if at.isMultiple(of: 512) {
                    checkpoint.signal()
                    guard resume.wait(timeout: .now() + 5) == .success else { break }
                }
            }
            queue.close()
            published.signal()
        }
        let deadline = DispatchTime.now() + 5
        var last: Int64 = 0
        var received = 0
        var dropped = 0
        func drain() throws {
            let batch = queue.take()
            dropped += batch.dropped
            received += batch.samples.count
            for sample in batch.samples {
                let at = sample.threads.at
                try check(at > last && sample.threads.cpu.first?.user == at,
                          "Reused sample slot changed time, contents or order.")
                last = at
            }
        }
        while published.wait(timeout: .now()) == .timedOut {
            try drain()
            if checkpoint.wait(timeout: .now()) == .success {
                try drain()
                resume.signal()
            }
            try check(.now() < deadline, "The sampler did not complete the concurrent queue run.")
            Thread.sleep(forTimeInterval: 0.0001)
        }
        try drain()
        try check(received > ObserveSampleQueue.capacity && received + dropped == rounds,
                  "The queue did not wrap, or lost a sample without counting it.")
    }

    private final class BlockedSink: ObserveSink {
        let db: ObserveDatabase
        let entered: DispatchSemaphore
        let resume: DispatchSemaphore
        var first = true

        init(_ db: ObserveDatabase, entered: DispatchSemaphore, resume: DispatchSemaphore) {
            self.db = db
            self.entered = entered
            self.resume = resume
        }

        func write(_ batch: ObserveBatch) throws -> Bool {
            if first {
                first = false
                entered.signal()
                guard resume.wait(timeout: .now() + 5) == .success else {
                    throw ItfProblem("Did not resume blocked SQLite writer")
                }
            }
            return try db.write(batch)
        }

        func finish(_ final: ObserveFinal, deferCompletion: Bool) throws {
            try db.finish(final, deferCompletion: deferCompletion)
        }

        func publishCompletion() throws { try db.publishCompletion() }
        func summary() throws -> String? { try db.summary() }
        func markIncomplete(_ state: ObserveWriterState) throws { try db.markIncomplete(state) }
    }

    private static func fullSampleQueueDrops() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let output = try ObserveOutput.reserve(path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let origin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let options = Settings.Observation(detail: .summary, lossless: true, destination: path)
        let writer = try ObserveWriter(lossless: true, makeSink: {
            try BlockedSink(ObserveDatabase(output: output, options: options, ui: 1, origin: origin),
                            entered: entered, resume: resume)
        })
        defer {
            resume.signal()
            writer.stop()
        }
        _ = writer.record(.logs, ObserveRecord([1, 0, 1, 0], ["dbg", "blocked"]).bytes)
        try check(entered.wait(timeout: .now() + 5) == .success, "The writer did not enter the blocked transaction.")
        let produced = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            for at in 1...1_027 {
                let snapshot = ObserveThreadRegistry.Snapshot(at: Int64(at), live: 0, cpu: [])
                writer.samples.queueSample(ObserveSample(threads: snapshot, workingSet: 5, footprint: 7,
                                                         systemThreads: 1, wakeups: 0, openFiles: 3, handles: [],
                                                         gauges: ObserveGauges.State(), recorderBytes: 100, backlog: 0))
            }
            produced.signal()
        }
        try check(produced.wait(timeout: .now() + 2) == .success,
                  "The sampler waited for a full queue in lossless mode.")
        resume.signal()
        try check(writer.stop() == .complete, "The recorder did not drain after sample overflow.")
        let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
        let samples = try db.prepare("""
            SELECT COUNT(*), MIN(ts_ns), MAX(ts_ns), SUM(ts_ns) FROM samples
            """)
        try check(try samples.step() && samples.integer(0) == 1_024 && samples.integer(1) == 1 &&
                  samples.integer(2) == 1_024 && samples.integer(3) == 524_800,
                  "The writer failed to preserve the first 1,024 sampled times.")
        let gaps = try db.prepare("SELECT dropped, seq_end - seq_start + 1 FROM gaps WHERE family='samples'")
        try check(try gaps.step() && gaps.integer(0) == 3 && gaps.integer(1) == 3,
                  "Sample overflow did not leave a gap with the number of drops.")
        let status = try db.prepare("""
            SELECT status, dropped FROM measurement_status WHERE family='samples'
            """)
        try check(try status.step() && status.text(0) == "partial" && status.integer(1) == 3,
                  "Dropped samples did not mark the family partial.")
    }

    private static func exitSurvivesRecordPressure() throws {
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".db").path
        let output = try ObserveOutput.reserve(path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let origin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let options = Settings.Observation(detail: .summary, lossless: false, destination: path)
        let registry = ObserveThreadRegistry { _ in (30, 10) }
        let writer = try ObserveWriter(lossless: false, capacity: 64, registry: registry, makeSink: {
            try BlockedSink(ObserveDatabase(output: output, options: options, ui: 1, origin: origin),
                            entered: entered, resume: resume)
        })
        defer {
            resume.signal()
            writer.stop()
        }
        _ = registry.registerThread(2, name: "roc-worker-1", port: 17) { 1 }
        writer.samples.queueSample(makeSample(registry.sample { 2 }))
        try check(entered.wait(timeout: .now() + 5) == .success, "The writer did not detach the worker's sample.")
        let record = ObserveRecord([1, 0, 1, 0], ["dbg", "full"]).bytes
        try check(writer.record(.logs, record) && !writer.record(.logs, record),
                  "The producer buffer was not full when the worker exited.")
        let retired = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = registry.threadExit(2) { 3 }
            retired.signal()
        }
        try check(retired.wait(timeout: .now() + 2) == .success, "The worker exit waited for SQLite.")
        try check(registry.threadExit(2) { 4 } == nil, "The worker exited twice.")
        resume.signal()
        try check(writer.stop() == .complete, "The writer did not flush the worker exit.")
        let db = try SqliteLibrary(path: path, flags: SqliteLibrary.reader)
        let query = try db.prepare("""
            SELECT t.name, t.started_ns, s.ts_ns, t.exited_ns, cpu.user_ns
            FROM thread_samples cpu JOIN samples s ON s.id=cpu.sample_id
            JOIN threads t ON t.id=cpu.thread_id WHERE t.id=2
            """)
        try check(try query.step() && query.text(0) == "roc-worker-1" && query.integer(1) == 1 &&
                  query.integer(2) == 2 && query.integer(3) == 3 && query.integer(4) == 30,
                  "The sampled worker's exit timestamp was lost under producer pressure.")
    }

    private static func boundedExitSpace() throws {
        let registry = ObserveThreadRegistry { _ in nil }
        for thread in 1...1_024 {
            try check(registry.registerThread(Int64(thread), name: "worker", port: 17) { 1 } == 1,
                      "A registration with room was rejected.")
            try check(registry.threadExit(Int64(thread)) { 2 } == 2, "A reserved exit was rejected.")
        }
        try check(registry.registerThread(1_025, name: "worker", port: 17) { 3 } == nil,
                  "Registrations exceeded the exit handoff's bound.")
        let batch = registry.takeExits()
        try check(batch.exits.count == 1_024 && batch.dropped == 1,
                  "A reserved exit or registration drop was lost.")
        try check(registry.registerThread(1_025, name: "worker", port: 17) { 4 } == 4,
                  "Taking committed retirements did not free a reservation.")
    }

    private final class Replay {
        let registry = ObserveThreadRegistry { port in (Int64(port), 0) }
        let queue = ObserveSampleQueue(capacity: 2)
        var inFlight: ObserveSample?
        var exits: [ItfValue: ItfValue] = [:]
        var persistedExits: Set<ItfValue> = []
        var written: [ObserveSample] = []
        var dropped = 0

        func apply(_ step: ItfTrace.State, state: [String: ItfValue]) throws {
            guard let clock = state["clock"]?.int else { throw ItfProblem("Missing sample clock") }
            let thread = step.picks["thread"]?.int
            switch step.action {
            case "init", "done": break
            case "registerThread":
                let id = try require(thread, "Missing registration id")
                _ = registry.registerThread(Int64(id), name: "worker", port: mach_port_t(id)) { Int64(clock) }
            case "threadExit":
                let id = try require(thread, "Missing retirement id")
                let at = try require(registry.threadExit(Int64(id)) { Int64(clock) }, "Worker disappeared before exit")
                exits[.int(id)] = .int(Int(at))
            case "sample":
                inFlight = ObserveThreadsModelTests.makeSample(registry.sample { Int64(clock) })
            case "queueSample":
                queue.queueSample(try require(inFlight, "Missing in-flight sample"))
                inFlight = nil
            case "writeSamples":
                let retired = registry.takeExits()
                try check(retired.dropped == 0, "Unexpected registration loss during replay.")
                for exit in retired.exits {
                    let id = ItfValue.int(Int(exit.thread.id))
                    try check(exits[id] == .int(Int(exit.at)) && persistedExits.insert(id).inserted,
                              "Retirement timestamp changed or was submitted more than once.")
                }
                let batch = queue.take()
                written += batch.samples
                dropped += batch.dropped
            case "stop":
                queue.close()
                registry.close()
                if let inFlight { queue.queueSample(inFlight) }
                inFlight = nil
            default: throw ItfProblem("Unknown thread action \(step.action)")
            }

            func encode(_ sample: ObserveSample) -> ItfValue {
                .record(["at": .int(Int(sample.threads.at)),
                         "threads": .set(Set(sample.threads.cpu.map { .int(Int($0.thread.id)) }))])
            }
            guard case .list(let pending) = state["queued"], let expectedDrops = state["dropped"]?.int else {
                throw ItfProblem("Missing modeled sample queue")
            }
            try check(queue.isClosed == (state["stopped"] == .bool(true)) &&
                      queue.backlogBytes - queue.cpuBytes == pending.count * MemoryLayout<ObserveSample?>.stride &&
                      state["exits"] == .map(exits) &&
                      state["persistedExits"] == .set(persistedExits) &&
                      registry.hasPendingExits == (state["exitQueue"] != .set([])) &&
                      state["inFlight"] == .list(inFlight.map { [encode($0)] } ?? []) &&
                      state["written"] == .list(written.map(encode)) &&
                      dropped + queue.pendingDrops == expectedDrops,
                      "Registry, sample queue or writer disagreed with the model.")
        }
    }

    static func replay(_ file: URL, report: (ReplayEvent) throws -> Void) throws -> Int {
        let trace = try ItfTrace(data: Data(contentsOf: file))
        let driver = Replay()
        for index in trace.states.indices {
            let expected = String(describing: trace.states[index])
            do {
                let step = try trace.state(at: index)
                guard case .record(let variables) = step.values, case .record(let state) = variables["state"],
                      (step.action == "init") == (index == 0) else {
                    throw ItfProblem("Expected a registry state with init only at step 0")
                }
                let checkpoint = ReplayFailure(model: model, trace: file.path, step: index,
                                               problem: "Swift stopped during \(step.action)",
                                               expected: expected, observed: nil, stopped: true)
                try report(.step(checkpoint.description))
                try driver.apply(step, state: state)
            } catch {
                throw ReplayFailure(model: model, trace: file.path, step: index,
                                    problem: String(describing: error), expected: expected, observed: nil)
            }
        }
        return trace.states.count - 1
    }
}
