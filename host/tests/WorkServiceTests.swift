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
    static let cases: [Case] = [
        Case("WorkServiceTests.queuedJobsCancelWithoutAnswerOrPendingClaim") {
            let pending = Pending()
            let requests = Requests(pending: pending)
            var answers = 0
            var callbacks: [@MainActor @Sendable () -> Void] = []
            let context = ServiceContext(requests: requests, pageHandles: HandleTable(), post: { callbacks.append($0) },
                                         deliver: { _, _, _, _, _, _ in answers += 1 })
            let service = WorkService(context)
            @MainActor func enqueue(_ id: UInt32) {
                requests.begin(id, kind: 8, handler: service, allowsUpdates: false)
                var body: [UInt8] = []
                Wire.putStr(&body, "test")
                Wire.putU32(&body, 0)  // input byte count
                Wire.putU32(&body, 0)  // file count
                Wire.putU32(&body, 0)  // timeout
                body += [1, 0]        // cancel, no preparation
                var reader = Reader(body)
                service.start(id: id, kind: 8, progressMS: 0, handles: [], &reader)
            }

            enqueue(1)
            let old = try require(requests[1]?.request, "Missing queued work request.")
            try check(service.jobsInFlight == 1 && pending.requests == 1, "The queued job did not claim pending work.")
            requests.cancel(1, cancelHeld: { _ in false }, drop: { _ in })
            enqueue(1)
            service.deliverWork(old, [5], [])
            try check(answers == 0 && service.jobsInFlight == 1 && pending.requests == 1,
                      "A stale worker reply affected the replacement.")
            requests.teardown()
            service.teardown()
            callbacks.forEach { $0() }
            try check(answers == 0 && service.jobsInFlight == 0 && pending.requests == 0,
                      "Teardown left a worker job in flight.")
        },
        Case("WorkServiceTests.threadsRaceCancelsAndTimeouts", driveThreads),
    ]

    private static let threads = 4

    /// Real worker threads answer while the page cancels jobs, uses their ids
    /// again and lets others time out. Each request gets its own answer once,
    /// or none after its cancel, and every thread ends.
    private static func driveThreads() throws {
        installWorkerHooks()
        defer { workerRuntimeHooks = nil }
        struct Open { let serial: UInt32, endless: Bool }
        struct Seen { weak var worker: WorkerThread? }
        var seen: [Int: Seen] = [:]
        try ServiceTableTests.recording(configure: { $0.workCall = threadsStub }) { host in
            let service = try require(host.serviceTable[8] as? WorkService, "Missing work service.")
            service.work.schedule.limit = threads
            var random = Steps(state: 1)
            var open: [UInt32: Open] = [:]
            var serial: UInt32 = 0, read = 0, answered = 0, timedOut = 0
            @MainActor func start(_ id: UInt32, endless: Bool, timeout: UInt32 = 0, finish: Bool = false) -> [UInt8] {
                serial += 1
                open[id] = Open(serial: serial, endless: endless)
                var body: [UInt8] = []
                Wire.putStr(&body, "test")
                Wire.putU32(&body, 5)  // input byte count
                Wire.putU32(&body, serial)
                body.append(endless ? 1 : 0)
                Wire.putU32(&body, 0)  // file count
                Wire.putU32(&body, timeout)
                body += [finish ? 2 : 1, 0]  // cancel, no preparation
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
                host.apply([0] + (1...UInt32(threads)).flatMap { start($0, endless: true) }, layout: false)
                try MainLoop.wait { threadsEntered.load(ordering: .acquiring) == before + threads }
                noteWorkers()
            }

            try fill()
            host.apply([0] + (1...UInt32(threads)).flatMap { ServiceTableTests.cancel($0) }, layout: false)
            open.removeAll()

            for _ in 0..<60 {
                var batch: [UInt8] = [0]
                for id in 1...UInt32(32) {
                    if open[id] != nil {
                        // The answer of some is on its way from a worker now.
                        guard random.next(4) == 0 else { continue }
                        batch += ServiceTableTests.cancel(id)
                        open[id] = nil
                    }
                    if random.next(8) == 0 {
                        batch += start(id, endless: true, timeout: 1 + random.next(8))
                    } else {
                        batch += start(id, endless: false, finish: random.next(2) == 0)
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
                      "The pool's counts disagree with the page, or the run missed a case: \(service.jobSummary)")
            try check(schedule.live <= threads && counts.started == schedule.live + counts.stopped,
                      "The pool lost a worker: \(service.jobSummary)")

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
    let input = bytes.bytes.suffix(5)
    bytes.releaseBytes()
    if input.last == 1 {
        threadsEntered.add(1, ordering: .acquiringAndReleasing)
        runUntilStopped()
    }
    return .ownedBytes([0, 0, 0, 0] + input.dropLast())
}

/// A stop unwinds this from `roc_alloc`, so it holds nothing of Swift's.
private func runUntilStopped() -> Never {
    for _ in 0..<100_000 {
        rocDealloc(roc_alloc(16, 8), 8)
        usleep(100)
    }
    fatal("A stopped job was not unwound.")
}
