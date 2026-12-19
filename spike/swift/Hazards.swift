// Stage B: Swift frames on a coroutine's stack, and what each hazard does
// when the coroutine parks beneath them and resumes, on the same thread
// (pinned) or on another (work stealing). One test a number; the host
// (host/src/main.zig) runs JOBS copies, each given its role, and prints
// each job's answer and the shared flags.
import Foundation

@_silgen_name("host_sleep") func park(_ ms: UInt64) -> UInt64
@_silgen_name("hz_flag") func flag(_ index: UInt64) -> UInt64
@_silgen_name("hz_set_flag") func setFlag(_ index: UInt64, _ value: UInt64)
@_silgen_name("hz_add_flag") func addFlag(_ index: UInt64, _ value: UInt64) -> UInt64
@_silgen_name("hz_tls_across_park") func tlsAcrossPark(_ tries: UInt64) -> UInt64
@_silgen_name("hz_big_frame") func bigFrame() -> UInt64
@_silgen_name("roc_job") func rocJob(_ kind: UInt64, _ arg: UInt64) -> UInt64
@_silgen_name("hz_guarded_roc")
func guardedRoc(_ jump: UnsafeMutableRawPointer, _ out: UnsafeMutablePointer<UInt64>, _ kind: UInt64, _ arg: UInt64) -> Bool
@_silgen_name("hz_set_target") func setTarget(_ jump: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?

/// Counts its own deinit in flag `slot`.
final class Probe {
    let slot: UInt64
    init(_ slot: UInt64) { self.slot = slot }
    deinit { _ = addFlag(slot, 1) }
}

final class Cell { var value: UInt64 = 0 }
nonisolated(unsafe) let cells = [Cell(), Cell()]
nonisolated(unsafe) let sharedLock: UnsafeMutablePointer<os_unfair_lock> = {
    let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    lock.initialize(to: os_unfair_lock())
    return lock
}()

/// Park (a yield: the job goes to the back of its executor's queue, where
/// an idle executor may take it) until the job comes back on another thread.
@inline(never) func parkUntilMoved(_ tries: Int) -> UInt64 {
    for _ in 0..<tries where park(0) == 1 { return 1 }
    return 0
}

@inline(never) func waitFlag(_ index: UInt64) {
    while flag(index) == 0 { _ = park(1) }
}

/// A modify access to `x`, open for as long as `body` runs.
@inline(never) func holdAccess(_ x: inout UInt64, _ body: () -> UInt64) -> UInt64 {
    let answer = body()
    x &+= 1
    return answer
}

@inline(never) func deep(_ left: UInt64) -> UInt64 {
    if left == 0 { return park(1) }
    return 1 &+ deep(left - 1)
}

/// 0: Swift -> Roc -> hosted -> park, with an object and a `defer` alive.
@inline(never) func throughRoc() -> UInt64 {
    let probe = Probe(0)
    defer { _ = addFlag(1, 1) }
    let moved = rocJob(1, 200_000)
    return moved | (probe.slot == 0 ? 2 : 0)
}

/// 1: what names the thread, before and after.
@inline(never) func threadIdentity() -> UInt64 {
    let before = Thread.current
    before.threadDictionary["spike"] = 1
    let pthreadBefore = pthread_self()
    let moved = parkUntilMoved(200_000)
    let sameThread: UInt64 = Thread.current === before ? 2 : 0
    let keyThere: UInt64 = Thread.current.threadDictionary["spike"] != nil ? 4 : 0
    let samePthread: UInt64 = pthread_equal(pthread_self(), pthreadBefore) != 0 ? 8 : 0
    return moved | sameThread | keyThere | samePthread
}

/// 3: an autorelease pool open across the park.
@inline(never) func poolAcrossPark() -> UInt64 {
    var moved: UInt64 = 0
    autoreleasepool {
        _ = Unmanaged.passRetained(Probe(0)).autorelease()
        moved = parkUntilMoved(200_000)
    }
    return moved | (flag(0) == 1 ? 2 : 0)
}

/// 4: two jobs on one thread, each with a pool open across a park: the
/// first pops its pool while the second's is open.
@inline(never) func poolsInterleaved(_ role: UInt64) -> UInt64 {
    if role == 0 {
        autoreleasepool {
            _ = Unmanaged.passRetained(Probe(0)).autorelease()
            setFlag(2, 1)
            waitFlag(3)
        }
        setFlag(4, 1)
        return 1
    }
    waitFlag(2)
    var diedInsideItsPool: UInt64 = 0
    autoreleasepool {
        _ = Unmanaged.passRetained(Probe(1)).autorelease()
        setFlag(3, 1)
        waitFlag(4)
        // The other job's pool is gone; this job's is still open.
        diedInsideItsPool = flag(1)
    }
    return 2 | (diedInsideItsPool << 4)
}

/// 5: an unfair lock held across the park.
@inline(never) func lockAcrossPark() -> UInt64 {
    let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    lock.initialize(to: os_unfair_lock())
    os_unfair_lock_lock(lock)
    let moved = parkUntilMoved(200_000)
    os_unfair_lock_unlock(lock)
    lock.deallocate()
    return moved | 2
}

/// 6: two jobs on one thread: the first parks holding the lock, the second
/// takes it.
@inline(never) func lockContended(_ role: UInt64) -> UInt64 {
    if role == 0 {
        os_unfair_lock_lock(sharedLock)
        setFlag(2, 1)
        for _ in 0..<200 { _ = park(1) }
        os_unfair_lock_unlock(sharedLock)
        return 1
    }
    waitFlag(2)
    os_unfair_lock_lock(sharedLock)
    os_unfair_lock_unlock(sharedLock)
    return 2
}

/// 7: a modify access to a class property open across the park (Swift's
/// runtime keeps open accesses in a list of the thread).
@inline(never) func accessAcrossPark() -> UInt64 {
    let cell = cells[0]
    let moved = holdAccess(&cell.value) { parkUntilMoved(200_000) }
    // Another access, after the first ended on a thread it did not begin on.
    let again = holdAccess(&cell.value) { 2 }
    return moved | again | (cell.value == 2 ? 4 : 0)
}

/// 8: two jobs on one thread, accesses to different objects, begun and
/// ended out of order.
@inline(never) func accessesInterleaved(_ role: UInt64) -> UInt64 {
    let cell = cells[Int(role)]
    if role == 0 {
        let answer = holdAccess(&cell.value) {
            setFlag(2, 1)
            waitFlag(3)
            return 1
        }
        setFlag(4, 1)
        return answer
    }
    waitFlag(2)
    return holdAccess(&cell.value) {
        setFlag(3, 1)
        waitFlag(4)
        return 2
    }
}

/// 9: stopped while parked beneath this frame, the jump point below it:
/// the unwind skips the frame.
@inline(never) func stoppedBeneath() -> UInt64 {
    let probe = Probe(0)
    defer { _ = addFlag(1, 1) }
    setFlag(2, 1)
    _ = park(60_000)
    return probe.slot &+ 1
}

/// 10: stopped inside Roc with the jump point above this frame, as the
/// real host has it: the unwind lands in the C call this frame made.
@inline(never) func stoppedAbove() -> UInt64 {
    let probe = Probe(0)
    defer { _ = addFlag(1, 1) }
    let jump = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 16)
    defer { jump.deallocate() }
    let was = setTarget(jump)
    var out: UInt64 = 0
    setFlag(2, 1)
    let finished = guardedRoc(jump, &out, 0, 60_000)
    _ = setTarget(was)
    return (finished ? 1 : 2) &+ probe.slot
}

@_cdecl("swift_hazard")
public func swiftHazard(_ which: UInt64, _ role: UInt64) -> UInt64 {
    switch which {
    case 0: return throughRoc()
    case 1: return threadIdentity()
    case 2: return tlsAcrossPark(200_000)
    case 3: return poolAcrossPark()
    case 4: return poolsInterleaved(role)
    case 5: return lockAcrossPark()
    case 6: return lockContended(role)
    case 7: return accessAcrossPark()
    case 8: return accessesInterleaved(role)
    case 9: return stoppedBeneath()
    case 10: return stoppedAbove()
    case 11: return deep(40_000)
    case 12: return bigFrame()
    default: return 99
    }
}
