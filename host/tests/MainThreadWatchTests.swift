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
            watch.beginTurn(3, kind: 2)
            var reads = 0
            _ = watch.look(at: 0) { reads += 1; return .working }
            _ = watch.look(at: 19 * ms) { reads += 1; return .working }
            watch.endTurn(3)
            let last = watch.look(at: 39 * ms) { reads += 1; return .working }
            try check(reads == 0 && last.ended.isEmpty && watch.close().isEmpty,
                      "Work under the patience was sampled.")
        },
        Case("MainThreadWatchTests.divides") {
            let watch = MainThreadWatch()
            watch.waitOpened(at: 0)
            watch.beginTick(7)
            watch.beginTurn(9, kind: 2)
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
            watch.endTurn(9)
            let ended = watch.look(at: 90 * ms) { .working }.ended
            try check(ended == [MainThreadWatch.Span(
                work: MainThreadWatch.Work(tick: 7, turn: 9, kind: 2), start: 0, end: 85 * ms,
                working: 20 * ms, waiting: 15 * ms, engineWaiting: 5 * ms, recorder: 5 * ms, unseen: 45 * ms)], "Unexpected \(ended)")
            watch.waitClosed()
            watch.endTick(7)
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
            watch.beginTick(7)
            for turn in 1...100 {
                watch.beginTurn(Int64(turn), kind: 2)
                _ = watch.look(at: Int64(turn) * 3 * ms) { .working }
                watch.endTurn(Int64(turn))
            }
            let spans = watch.close()
            try check(spans.map(\.work) == [MainThreadWatch.Work(wait: 1), MainThreadWatch.Work(tick: 7)]
                      && spans.allSatisfy { $0.working == $0.end - $0.start && $0.end == 300 * ms }, "Unexpected \(spans)")
        },
        // A callback begins a tick and a turn inside a turn, for 90 ms. Then a
        // run loop starts inside it, and what it suspends stands still.
        Case("MainThreadWatchTests.nestedWorkKeepsTheOuter") {
            let watch = MainThreadWatch()
            var now: Int64 = 0
            var ended: [MainThreadWatch.Span] = []
            @MainActor func pass(_ time: Int64, _ state: MainThreadWatch.State = .working) {
                for _ in 0..<(time / 5) {
                    ended += watch.look(at: now, read: { state }).ended
                    now += 5 * ms
                }
            }
            watch.beginTick(1)
            watch.beginTurn(2, kind: 2)
            watch.engineReturned()
            pass(30)
            watch.beginTick(3)
            watch.beginTurn(4, kind: 2)
            pass(90, .waiting)
            watch.endTurn(4)
            watch.endTick(3)
            pass(30)
            watch.suspend()
            pass(50, .waiting)
            watch.resume()
            pass(30)
            let open = watch.close()
            let inner = try require(ended.first { $0.work.turn == 4 }, "The inner turn has no span.")
            try check(inner.work.tick == 3 && inner.engineWaiting == inner.waiting && inner.waiting > 0, "Unexpected \(inner)")
            try check(open.map(\.work) == [MainThreadWatch.Work(tick: 1), MainThreadWatch.Work(tick: 1, turn: 2, kind: 2)], "Unexpected \(open)")
            let turn = open[1]
            try check(turn.start == 0 && turn.unseen == 0 && turn.waiting == 90 * ms && turn.engineWaiting == 0 && turn.suspended == 50 * ms
                      && turn.working + turn.waiting + turn.suspended == turn.end, "The outer turn was not followed: \(turn)")
        },
        // The main thread is ready for 200 ms and runs for 40 of them.
        Case("MainThreadWatchTests.ownThreadsAreCharged") {
            for (share, charged) in [(Int64(0), Int64(0)), (50, 80), (100, 160)] {
                let watch = MainThreadWatch(cores: 4)
                watch.beginTurn(5, kind: 2)
                // macOS adds what a thread used only every 10 ms.
                func used(_ now: Int64) -> MainThreadWatch.Times {
                    let at = now / (10 * ms) * (10 * ms)
                    return MainThreadWatch.Times(main: at / 5, others: at * 4 * share / 100)
                }
                for at in stride(from: Int64(0), through: 200 * ms, by: Int(5 * ms)) {
                    if at == 100 * ms { watch.engineReturned() }
                    _ = watch.look(at: at, read: { .working }, times: { used(at) })
                }
                let span = try require(watch.close().first, "The turn has no span.")
                try check(abs(span.own - charged * ms) <= 10 * ms && abs(span.engineOwn - charged * ms / 2) <= 10 * ms,
                          "Threads that used \(share) % of the processors were charged \(span.own) ns, \(span.engineOwn) ns of it in the engine.")
            }
        },
        // Work inside a suspended turn takes nothing off what it was charged.
        Case("MainThreadWatchTests.suspendedWorkKeepsItsCharge") {
            let watch = MainThreadWatch(cores: 1)
            watch.beginTurn(5, kind: 2)
            for at in stride(from: Int64(0), through: 200 * ms, by: Int(5 * ms)) {
                if at == 100 * ms { watch.suspend() }
                let ran = max(0, at - 100 * ms)
                _ = watch.look(at: at, read: { .working }, times: { .init(main: ran, others: at) })
            }
            let span = try require(watch.close().first, "The turn has no span.")
            try check(span.own == 95 * ms && span.suspended == 105 * ms, "Unexpected \(span)")
        },
        // The thread runs while the sampler is late, and was held up before.
        Case("MainThreadWatchTests.lateLookKeepsTheCharge") {
            let watch = MainThreadWatch(cores: 1)
            watch.beginTurn(5, kind: 2)
            for at in Array(stride(from: Int64(0), through: 80 * ms, by: Int(5 * ms))) + [140 * ms] {
                _ = watch.look(at: at, read: { .working }, times: { .init(main: max(0, at - 80 * ms), others: min(at, 80 * ms)) })
            }
            let span = try require(watch.close().first, "The turn has no span.")
            try check(span.own == 80 * ms && span.unseen == 50 * ms, "Unexpected \(span)")
        },
        Case("MainThreadWatchTests.otherProcessesAreNotCharged") {
            func others() -> Int64 {
                // The reading thread is left out by itself, so no other is named.
                ObserveSampler.times(main: 0, recorder: 0).others
            }
            let before = others()
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", "i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done"]
            try shell.run()
            shell.waitUntilExit()
            let ran = Int64(HostClock.processorTime(RUSAGE_CHILDREN))
            let between = others()
            let done = DispatchSemaphore(value: 0)
            Thread {
                let start = HostClock.threadCPU()
                while HostClock.threadCPU() - start < 5 * ms {}
                done.signal()
            }.start()
            done.wait()
            let own = others() - between
            try check(own >= 5 * ms, "A thread of the app that ran for 5 ms counted for \(own) ns.")
            try check(between - before < ran, "Another process counted as the app: \(between - before) ns of its \(ran) ns.")
        },
        Case("MainThreadWatchTests.idleSamplerWakesForWork") {
            let watch = MainThreadWatch()
            try check(watch.look(at: 0) { .waiting }.sleep == MainThreadWatch.idle, "An idle app was looked at more often.")
            // Work can open between the look and the sleep, or during the sleep.
            for before in [true, false] {
                let woke = DispatchSemaphore(value: 0)
                watch.waitClosed()
                if before { watch.waitOpened(at: 1) }
                let done = DispatchSemaphore(value: 0)
                let sampler = watchedThread {
                    watch.sleep(30_000 * ms, atMost: 30_000 * ms)
                    woke.signal()
                    done.wait()
                }
                defer { done.signal() }
                if !before {
                    try MainLoop.wait { ObserveSampler.threadState(sampler) == .waiting }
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
            watch.beginTurn(4, kind: 2)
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
        // macOS gives a thread that is queued for a core the state of one that
        // runs, and it is ready to work.
        Case("MainThreadWatchTests.readsEachRunState") {
            for (run, state) in [(TH_STATE_RUNNING, MainThreadWatch.State.working), (TH_STATE_WAITING, .waiting),
                                 (TH_STATE_UNINTERRUPTIBLE, .waiting), (TH_STATE_STOPPED, .unknown), (TH_STATE_HALTED, .unknown)] {
                try check(ObserveSampler.state(run) == state, "The state \(run) of macOS was read as \(ObserveSampler.state(run)).")
            }
            try check(ObserveSampler.state(nil) == .unknown, "A thread that ended has a state.")
        },
        Case("MainThreadWatchTests.readsARunningAndABlockedThread") {
            try check(ObserveSampler.threadState(pthread_mach_thread_np(pthread_self())) == .working,
                      "A thread that runs was not read as working.")
            let release = DispatchSemaphore(value: 0)
            let blocked = watchedThread { release.wait() }
            defer { release.signal() }
            // It can wait for a moment on its way there too, and then run again.
            try MainLoop.wait { (0..<30).allSatisfy { _ in ObserveSampler.threadState(blocked) == .waiting } }
        },
        Case("MainThreadWatchTests.aQueuedThreadReadsAsWorking") {
            // Work of the lowest priority runs on some of the cores at most.
            // With one thread more than those, one is always in the queue.
            let counters = (0...backgroundCores()).map { _ in Counter() }
            defer { for counter in counters { counter.stop() } }
            var states: [MainThreadWatch.State] = []
            try MainLoop.wait {
                for counter in counters {
                    if let state = counter.stateInQueue() { states.append(state) }
                }
                return !states.isEmpty
            }
            try check(states.allSatisfy { $0 == .working }, "Queued threads were read as \(states).")
        },
    ]

    /// The cores that take work of the lowest priority: the efficiency cores,
    /// or all of them on a Mac that has no such kind.
    private static func backgroundCores() -> Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel1.logicalcpu", &count, &size, nil, 0) == 0, count > 0 else {
            return ProcessInfo.processInfo.activeProcessorCount
        }
        return Int(count)
    }

    /// A thread that only counts, so it stands still only when no core runs it.
    private final class Counter: Sendable {
        private let count = Atomic<Int>(0)
        private let lowered = Atomic<Bool>(false)
        private let stopped = Atomic<Bool>(false)
        private let port = Atomic<mach_port_t>(0)

        init() {
            let thread = Thread { [self] in
                port.store(pthread_mach_thread_np(pthread_self()), ordering: .relaxed)
                // Lowered only now, so a busy Mac doesn't keep it from beginning.
                pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0)
                lowered.store(true, ordering: .releasing)
                while !stopped.load(ordering: .relaxed) { count.add(1, ordering: .relaxed) }
            }
            thread.start()
        }

        /// The state that macOS gives while the count stands still on both
        /// sides of the question, or nil when the thread ran or does not have
        /// its low priority yet. Its port is there once it has.
        func stateInQueue() -> MainThreadWatch.State? {
            guard lowered.load(ordering: .acquiring) else { return nil }
            let before = count.load(ordering: .relaxed)
            let start = HostClock.now()
            let state = ObserveSampler.threadState(port.load(ordering: .relaxed))
            while HostClock.elapsed(from: start, to: HostClock.now()) < 100_000 {}
            return count.load(ordering: .relaxed) == before ? state : nil
        }

        /// Its port is not read after this.
        func stop() { stopped.store(true, ordering: .relaxed) }
    }

    /// Start a thread and give its port. The body must keep it alive for as
    /// long as the port is read.
    private static func watchedThread(_ body: @escaping @Sendable () -> Void) -> mach_port_t {
        let port = Mutex<mach_port_t>(0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            port.withLock { $0 = pthread_mach_thread_np(pthread_self()) }
            ready.signal()
            body()
        }
        thread.start()
        ready.wait()
        return port.withLock { $0 }
    }
}
