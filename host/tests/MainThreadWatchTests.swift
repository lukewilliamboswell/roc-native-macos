import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport
import Synchronization

@MainActor
enum MainThreadWatchTests {
    private nonisolated static let ms: Int64 = 1_000_000

    static let cases: [Case] = [
        Case("MainThreadWatchTests.shortWorkIsNotSampled") {
            let watch = MainThreadWatch()
            _ = watch.exchangeTurn(.init(id: 3, kind: 2))
            var reads = 0
            _ = watch.look(at: 0) { reads += 1; return .working }
            _ = watch.look(at: 19 * ms) { reads += 1; return .working }
            _ = watch.exchangeTurn(.init())
            let last = watch.look(at: 39 * ms) { reads += 1; return .working }
            try check(reads == 0 && last.ended.isEmpty && watch.close().isEmpty,
                      "Work under the patience was sampled.")
        },
        Case("MainThreadWatchTests.divides") {
            let watch = MainThreadWatch()
            watch.waitOpened(at: 0)
            _ = watch.exchangeTick(7)
            _ = watch.exchangeTurn(.init(id: 9, kind: 2, engine: true))
            _ = watch.look(at: 0) { .working }
            let first = watch.look(at: 20 * ms) { .working }
            try check(first.sleep == MainThreadWatch.interval, "Open work was not looked at more often.")
            _ = watch.look(at: 25 * ms) { .waiting }
            watch.engineReturned()
            // The recorder is asked on this thread, which is the main one.
            watch.waitForRecorder { _ = watch.look(at: 30 * ms) { .waiting } }
            _ = watch.look(at: 35 * ms) { .unknown }
            // Ten milliseconds are believed, and the rest was not seen.
            _ = watch.look(at: 85 * ms) { .waiting }
            _ = watch.exchangeTurn(.init())
            let ended = watch.look(at: 90 * ms) { .working }.ended
            try check(ended == [MainThreadWatch.Span(
                work: MainThreadWatch.Work(tick: 7, turn: 9, kind: 2), start: 0, end: 85 * ms,
                working: 20 * ms, waiting: 15 * ms, engineWaiting: 5 * ms, recorder: 5 * ms, unseen: 45 * ms)], "Unexpected \(ended)")
            watch.waitClosed()
            _ = watch.exchangeTick(0)
            let whole = watch.look(at: 95 * ms) { .working }.ended
            try check(whole == [MainThreadWatch.Work(wait: 1), MainThreadWatch.Work(tick: 7)].map {
                MainThreadWatch.Span(work: $0, start: 0, end: 90 * ms,
                                     working: 25 * ms, waiting: 15 * ms, engineWaiting: 5 * ms, recorder: 5 * ms, unseen: 45 * ms)
            }, "Unexpected \(whole)")
        },
        // Turns of 3 ms each are never open for long, but their tick is, and
        // input waits for all.
        Case("MainThreadWatchTests.shortTurnsAddUp") {
            let watch = MainThreadWatch()
            watch.waitOpened(at: 0)
            _ = watch.exchangeTick(7)
            for turn in 1...100 {
                _ = watch.exchangeTurn(.init(id: Int64(turn), kind: 2))
                _ = watch.look(at: Int64(turn) * 3 * ms) { .working }
            }
            let spans = watch.close()
            try check(spans.map(\.work) == [MainThreadWatch.Work(wait: 1), MainThreadWatch.Work(tick: 7)]
                      && spans.allSatisfy { $0.working == $0.end - $0.start && $0.end == 300 * ms }, "Unexpected \(spans)")
        },
        Case("MainThreadWatchTests.idleSamplerWakesForWork") {
            let watch = MainThreadWatch()
            try check(watch.look(at: 0) { .waiting }.sleep == MainThreadWatch.idle, "An idle app was looked at more often.")
            // Work can open between the look and the sleep, or during the sleep.
            for before in [true, false] {
                let woke = DispatchSemaphore(value: 0)
                watch.waitClosed()
                if before { watch.waitOpened(at: 1) }
                Thread {
                    watch.sleep(30_000 * ms, atMost: 30_000 * ms)
                    woke.signal()
                }.start()
                if !before {
                    Thread.sleep(forTimeInterval: 0.01)
                    watch.waitOpened(at: 1)
                }
                try check(woke.wait(timeout: .now() + 3) == .success,
                          "The sampler slept through an input wait that began \(before ? "before" : "after") it slept.")
            }
            watch.waitClosed()
            let began = HostClock.now()
            watch.sleep(30_000 * ms, atMost: ms)
            try check(HostClock.elapsed(from: began, to: HostClock.now()) < 10_000 * UInt64(ms), "The sampler slept past its next row.")
        },
        Case("MainThreadWatchTests.hangIsWrittenWhileOpen") {
            let watch = MainThreadWatch()
            _ = watch.exchangeTurn(.init(id: 4, kind: 2))
            var ended: [MainThreadWatch.Span] = []
            for at in stride(from: Int64(0), through: 1_200 * ms, by: Int(5 * ms)) {
                ended += watch.look(at: at, read: { .waiting }).ended
            }
            try check(ended.count == 2 && ended.allSatisfy { $0.work.turn == 4 && $0.waiting == $0.end - $0.start },
                      "A hang left \(ended.count) spans.")
            let rest = try require(watch.close().first, "The open span was lost at the end.")
            try check(rest.start == ended[1].end && rest.end == 1_200 * ms && watch.close().isEmpty,
                      "The last span does not follow the one before it.")
        },
        Case("MainThreadWatchTests.blockedReadsAsWaiting") {
            let release = DispatchSemaphore(value: 0)
            let blocked = watchedThread(.userInitiated) { release.wait() }
            defer { release.signal() }
            // A busy Mac can take a while to run it as far as the semaphore.
            try MainLoop.wait { ObserveSampler.threadState(blocked) == .waiting }
            for _ in 0..<30 {
                try check(ObserveSampler.threadState(blocked) == .waiting, "A thread at a semaphore was not read as waiting.")
            }
        },
        Case("MainThreadWatchTests.runningReadsAsWorking") {
            try check(ObserveSampler.threadState(pthread_mach_thread_np(pthread_self())) == .working,
                      "A thread that runs was not read as working.")
            for (run, state) in [(TH_STATE_RUNNING, MainThreadWatch.State.working), (TH_STATE_WAITING, .waiting),
                                 (TH_STATE_UNINTERRUPTIBLE, .waiting), (TH_STATE_STOPPED, .unknown), (TH_STATE_HALTED, .unknown)] {
                try check(ObserveSampler.state(run) == state, "The state \(run) of macOS was read as \(ObserveSampler.state(run)).")
            }
            try check(ObserveSampler.state(nil) == .unknown, "A thread that ended has a state.")
        },
    ] + loadedCases

    #if HOST_TEST_SANITIZED
    /// Loads every core, so how long it takes depends on what else the Mac
    /// does. Only `check -- --bench` and the full gate run it.
    private static let loadedCases: [Case] = [
        Case("MainThreadWatchTests.queuedReadsAsWorking") {
            // The load outranks the watched thread on every core. The thread
            // never blocks, so it was queued for a core around each sample
            // over which it used no processor time. A round ends with its last
            // sample, because each costs its length on every core.
            var counts: [MainThreadWatch.State: Int] = [:]
            var samples = 0
            for _ in 0..<4 {
                let release = DispatchSemaphore(value: 0)
                let group = DispatchGroup()
                let sampled = Atomic(false)
                let end = HostClock.now() + 150_000_000
                let busy: @Sendable () -> Void = {
                    while !sampled.load(ordering: .relaxed), HostClock.now() < end {}
                }
                // It starts before the load, which could otherwise hold it back.
                let queued = watchedThread(.background) {
                    busy()
                    release.wait()
                }
                defer { release.signal() }
                for _ in 0..<(2 * ProcessInfo.processInfo.activeProcessorCount) {
                    group.enter()
                    let thread = Thread {
                        busy()
                        group.leave()
                    }
                    thread.qualityOfService = .userInteractive
                    thread.start()
                }
                func used() throws -> Int64 {
                    let time = try require(ObserveSampler.threadTime(queued), "The watched thread has no times.")
                    return time.user + time.system
                }
                while samples < 5 {
                    let before = try used()
                    let state = ObserveSampler.threadState(queued)
                    Thread.sleep(forTimeInterval: 0.001)
                    let after = try used()
                    guard HostClock.now() < end else { break }
                    if after == before {
                        counts[state, default: 0] += 1
                        samples += 1
                    }
                }
                sampled.store(true, ordering: .relaxed)
                group.wait()
                guard samples == 5 else { continue }
                try check(2 * (counts[.working] ?? 0) > samples, "A thread that was queued for a core was read as \(counts).")
                return
            }
            try check(false, "The load never made the watched thread wait for a core, so its state was not checked.")
        },
    ]
    #else
    private static let loadedCases: [Case] = []
    #endif

    /// Start a thread and give its port. The body must keep it alive for as
    /// long as the port is read.
    private static func watchedThread(_ quality: QualityOfService, _ body: @escaping @Sendable () -> Void) -> mach_port_t {
        let port = Mutex<mach_port_t>(0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            port.withLock { $0 = pthread_mach_thread_np(pthread_self()) }
            ready.signal()
            body()
        }
        thread.qualityOfService = quality
        thread.start()
        ready.wait()
        return port.withLock { $0 }
    }
}
