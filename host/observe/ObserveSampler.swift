import Foundation
import HostCore
import Synchronization

package final class ObserveGauges: Sendable {
    struct State {
        var rocLive: Int64 = 0
        var rocPeak: Int64 = 0
        var effects: Int64 = 0
        var workers: Int64 = 0
    }

    private let state = Mutex(State())

    func heap(live: Int64, peak: Int64) {
        state.withLock {
            $0.rocLive = live
            $0.rocPeak = peak
        }
    }

    package func effects(_ change: Int) { state.withLock { $0.effects += Int64(change) } }
    package func workers(_ change: Int) { state.withLock { $0.workers += Int64(change) } }
    func read() -> State { state.withLock { $0 } }
}

final class ObserveThreadRegistry: Sendable {
    struct Entry: Sendable {
        let id: Int64
        let name: String
        let started: Int64
        let port: mach_port_t
    }

    struct Retirement: Sendable {
        let thread: Entry
        let at: Int64
    }

    struct CPU: Sendable {
        let thread: Entry
        let user: Int64
        let system: Int64
    }

    struct Snapshot: Sendable {
        let at: Int64
        let live: Int
        let cpu: [CPU]
    }

    typealias ReadCPU = @Sendable (mach_port_t) -> (user: Int64, system: Int64)?
    private struct Handoff {
        var reserved = 0
        var dropped = 0
        var closed = false
        var exits: [Retirement] = []
    }

    private let entries = Mutex<[Int64: Entry]>([:])
    // Each live entry reserves its exit's space until the writer takes it.
    // The writer never uses the live-port lock, which spans Mach calls.
    private let handoff = Mutex(Handoff())
    private let readCPU: ReadCPU

    init(readCPU: @escaping ReadCPU = ObserveSampler.threadTime) {
        self.readCPU = readCPU
    }

    func registerThread(_ id: Int64, name: String, port: mach_port_t, now: () -> Int64) -> Int64? {
        entries.withLock { live in
            precondition(live[id] == nil)
            let admitted = handoff.withLock { state in
                guard !state.closed else { return false }
                guard state.reserved < 1_024 else {
                    state.dropped += 1
                    return false
                }
                state.reserved += 1
                return true
            }
            guard admitted else { return nil }
            let at = now()
            live[id] = Entry(id: id, name: name, started: at, port: port)
            return at
        }
    }

    func threadExit(_ id: Int64, now: () -> Int64) -> Int64? {
        entries.withLock { live in
            guard let thread = live.removeValue(forKey: id) else { return nil }
            return handoff.withLock { state in
                let at = now()
                if !state.closed { state.exits.append(Retirement(thread: thread, at: at)) }
                return at
            }
        }
    }

    var hasPendingExits: Bool {
        handoff.withLock { !$0.exits.isEmpty || $0.dropped != 0 }
    }

    func takeExits() -> (exits: [Retirement], dropped: Int) {
        handoff.withLock { state in
            let exits = state.exits
            let dropped = state.dropped
            state.exits = []
            state.dropped = 0
            state.reserved -= exits.count
            return (exits, dropped)
        }
    }

    func close() { handoff.withLock { $0.closed = true } }

    func sample(now: () -> Int64) -> Snapshot {
        entries.withLock { live in
            let at = now()
            let cpu = live.values.compactMap { thread -> CPU? in
                guard let time = readCPU(thread.port) else { return nil }
                return CPU(thread: thread, user: time.user, system: time.system)
            }
            return Snapshot(at: at, live: live.count, cpu: cpu)
        }
    }
}

struct ObserveSample: Sendable {
    let threads: ObserveThreadRegistry.Snapshot
    let workingSet: Int64
    let footprint: Int64
    /// Every thread of the process, and the times one of them has woken.
    let systemThreads: Int64
    let wakeups: Int64
    let openFiles: Int64
    let handles: [(kind: HandleKind, open: Int)]
    let gauges: ObserveGauges.State
    let recorderBytes: Int64
    let backlog: Int64

    var cpuBytes: Int { threads.cpu.count * MemoryLayout<ObserveThreadRegistry.CPU>.stride }
}

/// One sampler publishes slots, one writer consumes them. The two cursors
/// transfer ownership in opposite directions. The writer closes publication
/// atomically, so shutdown can drain even if the next Mach read is still in flight.
final class ObserveSampleQueue: @unchecked Sendable {
    static let capacity = 1_024
    private static let closed = Int.min
    private static let count = Int.max
    private let capacity: Int
    private let slots: UnsafeMutablePointer<ObserveSample?>
    private let published = Atomic(0)
    private let consumed = Atomic(0)
    private let overflow = Atomic(0)
    private let queuedCPUBytes = Atomic(0)
    private var reportedOverflow = 0 // writer-owned

    init(capacity: Int = ObserveSampleQueue.capacity) {
        precondition(capacity > 0)
        self.capacity = capacity
        slots = .allocate(capacity: capacity)
        slots.initialize(repeating: nil, count: capacity)
    }

    deinit {
        slots.deinitialize(count: capacity)
        slots.deallocate()
    }

    var isClosed: Bool { published.load(ordering: .relaxed) < 0 }
    var hasPending: Bool {
        published.load(ordering: .acquiring) & Self.count != consumed.load(ordering: .relaxed) ||
            overflow.load(ordering: .acquiring) & Self.count != reportedOverflow
    }

    var reservedBytes: Int { capacity * MemoryLayout<ObserveSample?>.stride }
    var backlogBytes: Int {
        let next = published.load(ordering: .acquiring) & Self.count
        let waiting = next - consumed.load(ordering: .acquiring)
        return waiting * MemoryLayout<ObserveSample?>.stride + max(0, queuedCPUBytes.load(ordering: .relaxed))
    }
    var cpuBytes: Int { max(0, queuedCPUBytes.load(ordering: .relaxed)) }

    #if HOST_TEST
    var pendingDrops: Int { (overflow.load(ordering: .acquiring) & Self.count) - reportedOverflow }
    var queuedCount: Int {
        (published.load(ordering: .acquiring) & Self.count) - consumed.load(ordering: .acquiring)
    }
    #endif

    func close() {
        _ = published.bitwiseOr(Self.closed, ordering: .acquiringAndReleasing)
        _ = overflow.bitwiseOr(Self.closed, ordering: .acquiringAndReleasing)
    }

    /// The sampler only contends with close. It never takes the writer's
    /// condition lock and never waits for a slot under either pressure mode.
    func queueSample(_ sample: ObserveSample) {
        let next = published.load(ordering: .relaxed)
        guard next >= 0 else { return }
        guard next - consumed.load(ordering: .acquiring) < capacity else {
            let drops = overflow.load(ordering: .relaxed)
            if drops >= 0 {
                _ = overflow.compareExchange(expected: drops, desired: drops + 1, ordering: .releasing)
            }
            return
        }
        let slot = slots + next % capacity
        slot.pointee = sample
        _ = queuedCPUBytes.wrappingAdd(sample.cpuBytes, ordering: .relaxed)
        if !published.compareExchange(expected: next, desired: next + 1, ordering: .releasing).exchanged {
            slot.pointee = nil
            _ = queuedCPUBytes.wrappingSubtract(sample.cpuBytes, ordering: .relaxed)
        }
    }

    func take() -> (samples: [ObserveSample], dropped: Int) {
        let end = published.load(ordering: .acquiring) & Self.count
        let start = consumed.load(ordering: .relaxed)
        var samples: [ObserveSample] = []
        samples.reserveCapacity(end - start)
        var cpuBytes = 0
        for index in start..<end {
            let slot = slots + index % capacity
            let sample = slot.pointee!
            samples.append(sample)
            cpuBytes += sample.cpuBytes
            slot.pointee = nil
        }
        _ = queuedCPUBytes.wrappingSubtract(cpuBytes, ordering: .relaxed)
        consumed.store(end, ordering: .releasing)
        let drops = overflow.load(ordering: .acquiring) & Self.count
        let dropped = drops - reportedOverflow
        reportedOverflow = drops
        return (samples, dropped)
    }
}

package enum ObserveSampler {
    static func start(_ session: Observe, registry: ObserveThreadRegistry, port: mach_port_t) {
        let writer = session.writer
        let origin = session.origin
        let recorder = writer.thread
        let thread = Thread {
            var next: UInt64 = 0
            while !writer.samples.isClosed {
                let began = HostClock.now()
                let (ended, sleep) = session.watch.look(at: Int64(began - origin), read: { threadState(port) }, times: { times(main: port, recorder: recorder) })
                ended.forEach(session.recordMainThread)
                if began >= next { autoreleasepool {
                    next = began + 100_000_000
                    let memory = processMemory()
                    let threads = registry.sample {
                        Int64(HostClock.now() - origin)
                    }
                    let buffers = writer.recorderMemory()
                    writer.samples.queueSample(ObserveSample(
                        threads: threads, workingSet: memory.resident, footprint: memory.footprint,
                        systemThreads: systemThreads(), wakeups: wakeups(), openFiles: openFiles(),
                        handles: HandleKind.allCases.map { ($0, $0.open) },
                        gauges: writer.gauges.read(), recorderBytes: buffers.bytes, backlog: buffers.backlog))
                } }
                let now = HostClock.now()
                let elapsed = Int64(now - began)
                if elapsed < sleep { session.watch.sleep(sleep - elapsed, atMost: Int64(next) - Int64(now)) }
            }
        }
        thread.name = "roc-observe-sampler"
        // It must look at a busy main thread, so it runs at that priority.
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// The process has the time of every thread, also of those that ended.
    static func times(main: mach_port_t, recorder: mach_port_t) -> MainThreadWatch.Times {
        // Whatever runs between the reads belongs to no other thread.
        let mine = threadCPU(main) ?? 0
        let apart = mine + (threadCPU(recorder) ?? 0) + HostClock.threadCPU()
        return MainThreadWatch.Times(main: mine, others: max(0, Int64(HostClock.processorTime(RUSAGE_SELF)) - apart))
    }

    package static func threadCPU(_ port: mach_port_t) -> Int64? { threadTime(port).map { $0.user + $0.system } }

    static func threadTime(_ port: mach_port_t) -> (user: Int64, system: Int64)? {
        guard let info = basicInfo(port) else { return nil }
        func nanoseconds(_ time: time_value_t) -> Int64 {
            Int64(time.seconds) * 1_000_000_000 + Int64(time.microseconds) * 1_000
        }
        return (nanoseconds(info.user_time), nanoseconds(info.system_time))
    }

    /// See docs/captures.adoc, "What the main thread waited for".
    static func threadState(_ port: mach_port_t) -> MainThreadWatch.State {
        state(basicInfo(port)?.run_state)
    }

    /// macOS has no other state for a thread that is queued for a core.
    static func state(_ run: integer_t?) -> MainThreadWatch.State {
        switch run {
        case TH_STATE_RUNNING: .working
        case TH_STATE_WAITING, TH_STATE_UNINTERRUPTIBLE: .waiting
        default: .unknown
        }
    }

    private static func basicInfo(_ port: mach_port_t) -> thread_basic_info? {
        var info = thread_basic_info()
        let words = MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: words) {
                thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info : nil
    }

    static func systemThreads() -> Int64 {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size ? Int64(info.pti_threadnum) : 0
    }

    /// The process's descriptors: files, sockets, pipes and queues.
    static func openFiles() -> Int64 {
        let stride = MemoryLayout<proc_fdinfo>.stride
        // With no buffer the call answers with the room that it needs, and some to spare.
        let room = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        guard room > 0 else { return 0 }
        return withUnsafeTemporaryAllocation(byteCount: Int(room), alignment: MemoryLayout<proc_fdinfo>.alignment) { buffer in
            Int64(max(0, proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, buffer.baseAddress, room)) / Int32(stride))
        }
    }

    static func wakeups() -> Int64 {
        var power = task_power_info_data_t()
        let words = MemoryLayout<task_power_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &power) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: words) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int64(clamping: power.task_interrupt_wakeups) : 0
    }

    private static func processMemory() -> (resident: Int64, footprint: Int64) {
        var basic = mach_task_basic_info()
        let basicWords = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
        var basicCount = mach_msg_type_number_t(basicWords)
        let basicStatus = withUnsafeMutablePointer(to: &basic) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: basicWords) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
            }
        }
        var vm = task_vm_info_data_t()
        let vmWords = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var vmCount = mach_msg_type_number_t(vmWords)
        let vmStatus = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: vmWords) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        return (basicStatus == KERN_SUCCESS ? Int64(clamping: basic.resident_size) : 0,
                vmStatus == KERN_SUCCESS ? Int64(clamping: vm.phys_footprint) : 0)
    }
}
