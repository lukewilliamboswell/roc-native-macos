import EngineStub
import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

@MainActor
enum WorkServiceTests {
    private static func request(timeoutMS: UInt32 = 0) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putStr(&body, "test")
        Wire.putU32(&body, 0)  // input byte count
        Wire.putU32(&body, 0)  // file count
        Wire.putU32(&body, timeoutMS)
        Wire.putU32(&body, 0)  // memory limit
        return body + [1, 1, 0]  // quit, cancel, no preparation
    }

    static let cases: [Case] = [
        Case("WorkServiceTests.queuedJobsCancelWithoutAnswerOrPendingClaim") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            var answers = 0
            var callbacks: [@MainActor @Sendable () -> Void] = []
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), postAnswer: { callbacks.append($0) },
                                         deliver: { _, _, _, _, _, _ in answers += 1 })
            let service = WorkService(context)
            @MainActor func enqueue(_ id: UInt64) {
                requests.begin(id, kind: 8, handler: service, allowsUpdates: false)
                var reader = Reader(request())
                service.start(id: id, kind: 8, progressMS: 0, handles: [], &reader)
            }

            enqueue(1)
            let old = try require(requests[1]?.request, "Missing queued work request.")
            try check(service.jobsInFlight == 1 && pending.requests == 1, "The queued job did not claim pending work.")
            requests.cancel(1, cancelHeld: { _ in false }, drop: { _ in })
            enqueue(2)
            service.deliverWork(old, [5], .none)
            try check(answers == 0 && service.jobsInFlight == 1 && pending.requests == 1,
                      "A stale worker reply affected another request.")
            requests.teardown()
            service.teardown()
            callbacks.forEach { $0() }
            try check(answers == 0 && service.jobsInFlight == 0 && pending.requests == 0,
                      "Teardown left a worker job in flight.")
        },
        Case("WorkServiceTests.theTimeoutIsTheApps") {
            let requests = Requests(pending: Pending())
            var callbacks: [@MainActor @Sendable () -> Void] = []
            let service = WorkService(ServiceContext(requests: requests, pageHandles: HandleTable(), postAnswer: { callbacks.append($0) }, deliver: { _, _, _, _, _, _ in }))
            for (id, ms) in [(1, 0), (2, 1_800_000), (3, .max)] as [(UInt64, UInt32)] {
                requests.begin(id, kind: 8, handler: service, allowsUpdates: false)
                var reader = Reader(request(timeoutMS: ms))
                service.start(id: id, kind: 8, progressMS: 0, handles: [], &reader)
                let job = try require(service.work.jobs[id], "The job is not queued.")
                try check(job.deadline == (ms == 0 ? nil : job.end(after: 0) + UInt64(ms) * 1_000_000), "\(ms) ms became \(String(describing: job.deadline)).")
            }
            requests.teardown()
            service.teardown()
            callbacks.forEach { $0() }
        },
        Case("WorkServiceTests.threadsRaceCancelsAndTimeouts", driveThreads),
        Case("WorkServiceTests.jobAfterFaultBuildsFile") {
            registerWorkers()
            var stub = EngineStubResults()
            stub.workCall = builderStub
            roc_test_engine_set_results(stub)
            let replied = DispatchSemaphore(value: 0)
            let outcome = Mutex<JobOutcome?>(nil)
            let worker = WorkerThread(seq: 0) { _, reply in
                guard case .answered(_, let answer) = reply else { return }
                outcome.withLock { $0 = answer }
                replied.signal()
            }
            defer { worker.stop() }
            @MainActor func run(_ id: UInt64, fault: Bool) throws -> JobOutcome {
                worker.send(.run(JobOrder(id: id, task: "builder", mode: .work, payload: [fault ? 1 : 0], handles: .none,
                                          prepare: .none, maxOutput: 100)))
                try check(replied.wait(timeout: .now() + 10) == .success, "The job did not answer.")
                return try require(outcome.withLock { $0 }, "The job has no outcome.")
            }
            let page = HandleTable()
            guard case .done(_, let first, _) = try run(1, fault: false), first.count == 1 else {
                throw CheckFailure(message: "The first builder failed.", file: #filePath, line: #line)
            }
            guard case .lost = try run(2, fault: true) else {
                throw CheckFailure(message: "The fault was not reported.", file: #filePath, line: #line)
            }
            guard case .done(_, let last, _) = try run(3, fault: false), last.count == 1 else {
                throw CheckFailure(message: "A builder failed in the instance that follows a fault.", file: #filePath, line: #line)
            }
            let box = try require(page.receive(last)?.first, "The page did not get the file.")
            let file = page.batchFile(RocBoxU64.value(of: box))
            try check(file?.name == "built" && file?.size == 3, "The file built after a fault is wrong.")
        },
        Case("WorkServiceTests.aStoreKnowsWhetherItsJobSaves") {
            registerWorkers()
            try ServiceTableTests.recording(configure: { $0.workCall = storingStub }) { host in
                let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
                for (id, saves) in [(UInt64(1), true), (2, false)] {
                    hasStored.store(false, ordering: .relaxed)
                    var body: [UInt8] = []
                    Wire.putStr(&body, "store")
                    for _ in 0..<4 { Wire.putU32(&body, 0) }  // input, files, timeout, memory limit
                    body += [saves ? 2 : 1, 1, 0]  // quit, cancel, no preparation
                    host.apply([0] + ServiceTableTests.effect(id, kind: 8, body: body), layout: false)
                    service.pumpWork()
                    try check(holdThread { hasStored.load(ordering: .acquiring) }, "The job stored nothing: \(service.updatedJobSummary())")
                    // The main thread has yet to hear how the store ended, so it is still here.
                    let stores = InFlight.current.active(in: 0..<InFlight.current.next).compactMap { if case .storedByJob(let saves) = $0.item { saves } else { nil } }
                    try check(stores == [saves], "A job that saves (\(saves)) made the stores \(stores).")
                    try MainLoop.wait { host.request(id) == nil && InFlight.current.active(in: 0..<InFlight.current.next).isEmpty }
                }
            }
        },
        Case("WorkServiceTests.aQuittingAppStartsNoJob") {
            registerWorkers()
            try ServiceTableTests.recording(configure: { $0.workCall = threadsStub }) { host in
                let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
                var body: [UInt8] = []
                Wire.putStr(&body, "test")
                Wire.putU32(&body, 5)  // input byte count
                body += [1, 0, 0, 0, 0]
                Wire.putU32(&body, 0)  // file count
                Wire.putU32(&body, 0)  // timeout
                Wire.putU32(&body, 0)  // memory limit
                body += [1, 1, 0]  // quit, cancel, no preparation
                host.apply([0] + ServiceTableTests.effect(1, kind: 8, body: body), layout: false)
                service.stopStarting()
                try MainLoop.wait { !service.work.pumpQueued }
                try check(service.work.schedule.waiting == 1 && service.work.schedule.counts.started == 0, "A job started: \(service.updatedJobSummary())")
                try check(service.work.schedule.heedsWaits && !service.work.heedsWaits, "The pool heeds a wait whose place no job can take.")
            }
        },
    ]

    private static let threads = 4

    /// Real worker threads answer while the page cancels jobs, uses their ids
    /// again and lets others time out. Each request gets its own answer once,
    /// or none after its cancel, and every thread ends.
    private static func driveThreads() throws {
        registerWorkers()
        struct Open { let serial: UInt32, endless: Bool }
        struct Seen { weak var worker: WorkerThread? }
        var seen: [Int: Seen] = [:]
        try ServiceTableTests.recording(configure: { $0.workCall = threadsStub }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = threads
            var random = Steps(state: 1)
            var open: [UInt64: Open] = [:]
            var serial: UInt32 = 0, read = 0, answered = 0, timedOut = 0
            /// The last request of each of the 32 places.
            var places: [Int: UInt64] = [:]
            var lastID: UInt64 = 0
            @MainActor func start(at place: Int, endless: Bool, timeout: UInt32 = 0, finish: Bool = false) -> [UInt8] {
                serial += 1
                lastID += 1
                let id = lastID
                places[place] = id
                open[id] = Open(serial: serial, endless: endless)
                var body: [UInt8] = []
                Wire.putStr(&body, "test")
                Wire.putU32(&body, 5)  // input byte count
                Wire.putU32(&body, serial)
                body.append(endless ? 1 : 0)
                Wire.putU32(&body, 0)  // file count
                Wire.putU32(&body, timeout)
                Wire.putU32(&body, 0)  // memory limit
                body += [1, finish ? 2 : 1, 0]  // quit, cancel, no preparation
                return ServiceTableTests.effect(id, kind: 8, body: body)
            }
            @MainActor func readAnswers() throws {
                for frame in ServiceTableTests.received[read...] {
                    let job = try require(open.removeValue(forKey: frame.id),
                                          "Request \(frame.id) was answered twice or after its cancel.")
                    var output: [UInt8] = [0, 0, 0, 0]
                    Wire.putU32(&output, job.serial)
                    let expected = job.endless ? Wire.serviceAnswer(tag: 7, [], handleCount: 0, last: true)
                        : Wire.serviceAnswer(tag: 10, output, handleCount: 0, last: true)
                    try check(frame.bytes == expected, "Request \(frame.id) got the answer of another job.")
                    if job.endless { timedOut += 1 } else { answered += 1 }
                }
                read = ServiceTableTests.received.count
            }
            @MainActor func noteWorkers() {
                for (id, worker) in service.work.workers { seen[id] = Seen(worker: worker) }
            }
            /// Put every thread inside a job that only a stop ends.
            @MainActor func fill() throws {
                let before = threadsEntered.load(ordering: .acquiring)
                host.apply([0] + (1...threads).flatMap { start(at: $0, endless: true) }, layout: false)
                try MainLoop.wait { threadsEntered.load(ordering: .acquiring) == before + threads }
                noteWorkers()
            }

            try fill()
            host.apply([0] + (1...threads).flatMap { ServiceTableTests.cancel(places[$0]!) }, layout: false)
            open.removeAll()

            for _ in 0..<60 {
                var batch: [UInt8] = [0]
                for place in 1...32 {
                    if let id = places[place], open[id] != nil {
                        // The answer of some is on its way from a worker now.
                        guard random.next(4) == 0 else { continue }
                        batch += ServiceTableTests.cancel(id)
                        open[id] = nil
                    }
                    if random.next(8) == 0 {
                        batch += start(at: place, endless: true, timeout: 1 + random.next(8))
                    } else {
                        batch += start(at: place, endless: false, finish: random.next(2) == 0)
                    }
                }
                host.apply(batch, layout: false)
                _ = CFRunLoopRunInMode(.defaultMode, 0.002, true)
                noteWorkers()
                try readAnswers()
            }
            try MainLoop.wait { host.pending.requests == 0 }
            try readAnswers()
            let schedule = service.work.schedule, counts = schedule.counts
            try check(open.isEmpty && service.jobsInFlight == 0 && schedule.running == 0 && schedule.waiting == 0,
                      "A job was lost.")
            try check(counts.answered == answered && counts.timedOut == timedOut && counts.lost == 0
                      && answered > 0 && timedOut > 0 && counts.stopped > threads,
                      "The pool's counts disagree with the page, or the run missed a case: \(service.updatedJobSummary())")
            try check(schedule.live <= threads && counts.started == schedule.live + counts.stopped,
                      "The pool lost a worker: \(service.updatedJobSummary())")

            // Teardown finds every thread inside a job.
            try fill()
            host.stop()
            try check(service.work.workers.isEmpty && host.pending.requests == 0, "Teardown kept a worker or a claim.")
            try MainLoop.wait { seen.values.allSatisfy { $0.worker == nil } }
            try check(ServiceTableTests.received.count == read, "A stopped worker delivered an answer.")
        }
    }

    /// The same choices in each run. The threads still interleave freely.
    private struct Steps {
        var state: UInt64
        mutating func next(_ bound: UInt32) -> UInt32 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt32(state >> 33) % bound
        }
    }
}

// The stub stores a C function pointer and cannot capture this.
private let threadsEntered = Atomic<Int>(0)

private func threadsStub(_ bytes: RocList, _ handles: RocList) -> RocList {
    if bytes.elements!.load(fromByteOffset: bytes.length - 1, as: UInt8.self) == 1 {
        bytes.releaseBytes()
        threadsEntered.add(1, ordering: .acquiringAndReleasing)
        runUntilStopped()
    }
    let serial = bytes.bytes.suffix(5).dropLast()
    bytes.releaseBytes()
    return .ownedBytes([0, 0, 0, 0] + serial)
}

/// A stop unwinds this from `roc_alloc`, so it holds nothing of Swift's.
func runUntilStopped() -> Never {
    for _ in 0..<100_000 {
        rocDealloc(roc_alloc(16, 8), 8)
        usleep(100)
    }
    fatal("A stopped job was not unwound.")
}

private let hasStored = Atomic<Bool>(false)

/// Build a file, and ask to store it as `Files.store!` does.
private func storingStub(_ bytes: RocList, _ handles: RocList) -> RocList {
    bytes.releaseBytes()
    let file = RocBoxU64.value(of: RocHosted.hostedMint())
    guard RocHosted.hostedOpen(file, .ownedBytes(Array("kept".utf8)), .empty) == 0, RocHosted.hostedAppend(file, .ownedBytes([1, 2, 3])) == 0,
          RocHosted.hostedFinish(file) == 0, RocHosted.hostedStore(file, 0, 3, .ownedBytes(Array("quit-store".utf8))) == 0 else { return .empty }
    hasStored.store(true, ordering: .releasing)
    return .ownedBytes([0, 0, 0, 0])
}

/// Fault, or answer with a file made as `Files.build!` makes one.
private func builderStub(_ bytes: RocList, _ handles: RocList) -> RocList {
    let fault = bytes.elements!.load(as: UInt8.self) == 1
    bytes.releaseBytes()
    if fault { WorkerContext.job("test").fault(.contract, "contract: a test") }
    let file = RocBoxU64.value(of: RocHosted.hostedMint())
    guard RocHosted.hostedOpen(file, .ownedBytes(Array("built".utf8)), .empty) == 0,
          RocHosted.hostedAppend(file, .ownedBytes([1, 2, 3])) == 0,
          RocHosted.hostedFinish(file) == 0 else { return .empty }
    var answer: [UInt8] = []
    Wire.putU32(&answer, 1)  // file count
    withUnsafeBytes(of: file.littleEndian) { answer += $0 }
    return .ownedBytes(answer)
}
