import Foundation
@testable import HostCore
@testable import HostObserve
@testable import HostTestSupport

/// Ends the process when one case or one trace runs for too long, and sees how
/// long it waits. A thread of its own keeps the time, because the main thread
/// may be what is stuck.
final class CaseLimit: @unchecked Sendable {
    static let seconds = 120.0

    private let limit: Double
    private let sampled: pid_t
    private let lock = NSLock()
    private let changed = DispatchSemaphore(value: 0)
    private var current: (name: String, deadline: DispatchTime)?
    private static let interval = 0.05
    private var looked: UInt64 = 0
    private var waiting: UInt64 = 0

    /// Time since `start` in which no thread of the process had anything to
    /// run. A thread that is queued for a core has.
    var waited: UInt64 { lock.withLock { waiting } }

    /// The process that `sampled` names has its stacks printed.
    init(seconds: Double = CaseLimit.seconds, sampling sampled: pid_t = getpid()) {
        limit = seconds
        self.sampled = sampled
        let thread = Thread { [self] in watch() }
        thread.name = "host-test case limit"
        thread.start()
    }

    func start(_ name: String) {
        lock.withLock {
            looked = HostClock.now()
            waiting = 0
        }
        set((name, .now() + limit))
    }

    func stop() {
        set(nil)
    }

    private func set(_ value: (name: String, deadline: DispatchTime)?) {
        lock.withLock { current = value }
        changed.signal()
    }

    private func watch() {
        // Tests send signals to the process, and none of them is for this thread.
        var all = sigset_t()
        sigfillset(&all)
        pthread_sigmask(SIG_BLOCK, &all, nil)
        while true {
            let next = lock.withLock { current.map { min($0.deadline, .now() + Self.interval) } } ?? .distantFuture
            if changed.wait(timeout: next) == .success { continue }
            // The lock stays held, so a case that ends now cannot go on.
            lock.lock()
            if let current {
                if current.deadline <= .now() { Self.end(current.name, after: limit, sampling: sampled) }
                look()
            }
            lock.unlock()
        }
    }

    /// On a busy Mac this thread looks late, and nobody saw the time before.
    private func look() {
        let now = HostClock.now()
        let seen = min(HostClock.elapsed(from: looked, to: now), UInt64(2 * Self.interval * 1_000_000_000))
        looked = now
        if ChildRun.running.load(ordering: .relaxed) == 0, Self.othersWait() { waiting += seen }
    }

    private static func othersWait() -> Bool {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return false }
        let threads = UnsafeBufferPointer(start: list, count: Int(count))
        defer {
            for thread in threads { mach_port_deallocate(mach_task_self_, thread) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(MemoryLayout<thread_act_t>.stride * threads.count))
        }
        let own = pthread_mach_thread_np(pthread_self())
        return threads.allSatisfy { $0 == own || ObserveSampler.threadState($0) == .waiting }
    }

    /// Name the case, print where every thread is, and stop the process
    /// without running anything that could wait for the stuck thread.
    private static func end(_ name: String, after limit: Double, sampling sampled: pid_t) -> Never {
        write("FAIL \(name): did not end within \(limit.formatted(.number.grouping(.never))) seconds\n")
        let sample = Process()
        sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        sample.arguments = [String(sampled), "1", "-mayDie", "-file", "/dev/stdout"]
        sample.standardOutput = FileHandle.standardError
        sample.standardError = FileHandle.standardError
        let ended = DispatchSemaphore(value: 0)
        sample.terminationHandler = { _ in ended.signal() }
        do {
            try sample.run()
            if ended.wait(timeout: .now() + 30) == .timedOut {
                kill(sample.processIdentifier, SIGKILL)
                write("The stack sample did not end within 30 seconds.\n")
            }
        } catch {
            write("Could not sample the stacks: \(error)\n")
        }
        _exit(1)
    }

    /// Standard error without the lock of the C stream, which the stuck
    /// thread may hold.
    private static func write(_ text: String) {
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(STDERR_FILENO, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            sent += count
        }
    }
}
