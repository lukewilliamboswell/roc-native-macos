import Foundation
@testable import HostCore
@testable import HostTestSupport
@testable import RocHost
import Synchronization

@MainActor
enum FileJobTests {
    /// A timer that a test fires by hand.
    final class Timer: Sendable {
        private let look = Mutex<(@Sendable () -> Void)?>(nil)

        var later: @Sendable (@escaping @Sendable () -> Void) -> Void {
            { [self] next in look.withLock { $0 = next } }
        }

        var isSet: Bool { look.withLock { $0 != nil } }

        func fire() throws {
            let next = try require(look.withLock { $0.take() }, "Nothing asked for the timer.")
            next()
        }
    }

    private static func queue() -> DispatchQueue {
        DispatchQueue(label: "roc-native-macos.files.test", attributes: .concurrent)
    }

    static let cases: [Case] = [
        Case("FileJobTests.cancelWhileRunningOnFileQueue") {
            try check(Thread.isMainThread, "File jobs must be cancelled from the main thread.")
            let files = FileService(ServiceContext(requests: Requests(pending: Pending()), pageHandles: HandleTable()), ServiceWindow(nil))
            let ready = DispatchSemaphore(value: 0)
            let done = DispatchSemaphore(value: 0)
            let observed = Mutex(false)
            for round in 1...100 {
                let job = FileJob()
                try check(!job.isCancelled, "A new file job was already cancelled.")
                files.queue.async {
                    ready.signal()
                    let deadline = DispatchTime.now() + 2
                    var cancelled = false
                    while DispatchTime.now() < deadline {
                        // The worker checks this between chunks, while the
                        // main thread can cancel through the effect handler.
                        cancelled = job.isCancelled
                        if cancelled { break }
                        sched_yield()
                    }
                    let sawCancellation = cancelled && !Thread.isMainThread
                    observed.withLock { $0 = sawCancellation }
                    done.signal()
                }
                try check(ready.wait(timeout: .now() + 2) == .success, "File job \(round) did not start.")
                job.cancel()
                try check(done.wait(timeout: .now() + 3) == .success, "File job \(round) did not finish.")
                try check(observed.withLock { $0 }, "File job \(round) did not see cancellation on its queue.")
            }
        },
        Case("FileJobTests.jobsWaitForAPlace") {
            let jobs = FileJobs(on: queue(), places: 4, spares: 2, later: { _ in })
            let gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            let ran = Mutex<[Int]>([])
            for index in 0..<10 {
                jobs.add { _ in
                    gate.wait()
                    ran.withLock { $0.append(index) }
                    ended.signal()
                }
            }
            try check(jobs.load == (4, 0, 6), "\(jobs.load)")
            let dropped = FileJob()
            jobs.add(dropped) { _ in ran.withLock { $0.append(99) } }
            try check(jobs.cancel(dropped) && jobs.load == (4, 0, 6), "A waiting job was not withdrawn.")
            for _ in 0..<10 { gate.signal() }
            for _ in 0..<10 { ended.wait() }
            try check(ran.withLock { $0.sorted() } == Array(0..<10), "A waiting job was lost, or a withdrawn one ran.")
        },
        Case("FileJobTests.aListWaitsAsOneInItsTurn") {
            let jobs = FileJobs(on: queue(), places: 1, later: { _ in })
            let gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            let ran = Mutex<[Int]>([])
            let running = Mutex<FileJob?>(nil)
            jobs.add { _ in gate.wait() }
            let first = FileJob(), second = FileJob()
            jobs.add(first, count: 3) { place, _ in ran.withLock { $0.append(place) } }
            jobs.add { _ in ran.withLock { $0.append(10) } }
            jobs.add(second, count: 3) { place, job in
                running.withLock { $0 = job }
                ran.withLock { $0.append(20 + place) }
                ended.signal()
                gate.wait()
            }
            try check(jobs.load == (1, 0, 7), "\(jobs.load)")
            gate.signal()
            ended.wait()
            try check(ran.withLock { $0 } == [0, 1, 2, 10, 20], "\(ran.withLock { $0 })")
            try check(jobs.withdraw(second) == 2 && jobs.withdraw(first) == 0, "The wrong number of jobs was withdrawn.")
            try check(running.withLock { $0?.isCancelled } == true, "A job did not hear that its list was cancelled.")
            gate.signal()
            try MainLoop.wait { jobs.load == (0, 0, 0) }
            try check(ran.withLock { $0.count } == 5, "A withdrawn job ran.")
        },
        Case("FileJobTests.aWithdrawnJobLeavesNoPlaceToTheNext", sanitizerSkip: .reusedAddress) {
            let jobs = FileJobs(on: queue(), places: 1, later: { _ in })
            let gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            let ran = Mutex<[Int]>([])
            jobs.add { _ in gate.wait() }
            func withdraw() -> ObjectIdentifier {
                let job = FileJob()
                jobs.add(job) { _ in }
                _ = jobs.cancel(job)
                return ObjectIdentifier(job)
            }
            // Made first, so that it cannot take the address itself.
            let waiting = FileJob()
            let old = withdraw()
            // A new job at the address of the withdrawn one, before anything
            // else is made there.
            var others: [FileJob] = [], next = FileJob()
            while ObjectIdentifier(next) != old, others.count < 10_000 {
                others.append(next)
                next = FileJob()
            }
            try check(ObjectIdentifier(next) == old, "No job was made at the old address.")
            jobs.add(waiting) { _ in ran.withLock { $0.append(1) } }
            jobs.add(next) { _ in
                ran.withLock { $0.append(2) }
                ended.signal()
            }
            gate.signal()
            ended.wait()
            try check(ran.withLock { $0 } == [1, 2], "A new job took the place of a withdrawn one.")
        },
        Case("FileJobTests.nothingPassesAJobThatComputes") {
            let timer = Timer()
            let jobs = FileJobs(on: queue(), places: 1, later: timer.later)
            let gate = DispatchSemaphore(value: 0), begun = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            let ran = Mutex<[Int]>([])
            jobs.add { job in
                job.compute {
                    begun.signal()
                    gate.wait()
                }
                ran.withLock { $0.append(1) }
            }
            jobs.add { _ in
                ran.withLock { $0.append(2) }
                ended.signal()
            }
            begun.wait()
            for _ in 0..<3 { try timer.fire() }
            try check(jobs.load == (1, 0, 1), "A job that computes counts as stalled. \(jobs.load)")
            gate.signal()
            ended.wait()
            try check(ran.withLock { $0 } == [1, 2], "A later job passed one that computes.")
        },
        Case("FileJobTests.aJobThatNeverReturnsGivesItsPlaceAway") {
            let timer = Timer()
            let jobs = FileJobs(on: queue(), places: 4, spares: 4, later: timer.later)
            let gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            func block(_ count: Int) {
                for _ in 0..<count {
                    jobs.add { _ in
                        gate.wait()
                        ended.signal()
                    }
                }
            }
            block(4)
            jobs.add { _ in done.signal() }
            try timer.fire()
            try check(jobs.load == (4, 0, 1), "One look decided that a job had stalled. \(jobs.load)")
            try timer.fire()
            done.wait()
            try MainLoop.wait { jobs.load == (4, 4, 0) }
            // Each spare can be taken too. After that the rest wait, and
            // nothing wakes the app to look again.
            block(5)
            for _ in 0..<2 { try timer.fire() }
            try check(jobs.load == (8, 8, 1) && !timer.isSet, "The number of stuck jobs is not bounded. \(jobs.load)")
            jobs.add { _ in done.signal() }
            for _ in 0..<9 { gate.signal() }
            for _ in 0..<9 { ended.wait() }
            done.wait()
        },
        Case("FileJobTests.aSlowJobKeepsItsPlace") {
            let timer = Timer()
            let jobs = FileJobs(on: queue(), places: 1, spares: 4, later: timer.later)
            let gate = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            let slow = FileJob()
            jobs.add(slow) { _ in gate.wait() }
            jobs.add { _ in done.signal() }
            for _ in 0..<5 {
                try check(slow.next(), "The job was cancelled.")
                try timer.fire()
            }
            try check(jobs.load == (1, 0, 1), "A job that still moves lost its place. \(jobs.load)")
            try timer.fire()
            done.wait()
            gate.signal()
        },
        Case("FileJobTests.aJobHearsThatItStalls") {
            let timer = Timer()
            let jobs = FileJobs(on: queue(), places: 1, spares: 1, later: timer.later)
            let gate = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            let heard = Mutex<[String]>([])
            func add(_ name: String) {
                jobs.add(FileJob(onStall: { heard.withLock { $0.append(name) } })) { _ in
                    gate.wait()
                    ended.signal()
                }
            }
            func heardNow() -> [String] { heard.withLock { names in defer { names = [] }; return names.sorted() } }
            // Nothing waits for the place, but the job must hear.
            add("a")
            try timer.fire()
            try check(heardNow() == [], "One look decided that a job had stalled.")
            try timer.fire()
            try check(heardNow() == ["a"] && !timer.isSet, "A job did not hear that it had stalled.")
            // With the last spare taken, those that wait can't begin either.
            add("b")
            add("c")
            try timer.fire()
            try check(heardNow() == [], "A job that waits behind one that moves heard of a stall.")
            try timer.fire()
            try check(heardNow() == ["b", "c"], "The jobs behind the last spare did not hear of it.")
            add("d")
            try check(heardNow() == ["d"], "A job that can't begin did not hear of it.")
            for _ in 0..<4 { gate.signal() }
            for _ in 0..<4 { ended.wait() }
            try MainLoop.wait { jobs.load == (0, 0, 0) }
        },
        Case("FileJobTests.cancelAnswersWhileAReadIsStuck") {
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                let gate = DispatchSemaphore(value: 0), stuck = DispatchSemaphore(value: 0)
                host.root.listeners["drop"] = (handler: 7, kind: 2, policies: 0)
                host.deliverFiles({
                    stuck.signal()
                    gate.wait()
                    return []
                }, type: "drop", at: host.root)
                stuck.wait()
                files.cancelWork(in: host.primaryWindow)
                try check(host.pending.posted == 0, "A closed window waited for a stuck volume.")
                gate.signal()
            }
        },
    ]
}
