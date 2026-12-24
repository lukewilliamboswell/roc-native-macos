// What the worker runtime asks of the host around a job's wait
// (host/zig/include/zl.h). Each function runs on the job's coroutine, above
// Zig's frames and Roc's, and returns before the coroutine lets its thread go.
// Only `zl_host_woke`, `zl_host_past` and what records the turns run on any thread,
// under Zig's lock.

import HostCore
import HostObserve
import RocABI

/// What a hosted function answers when its caller may not wait.
private let wrongContext: UInt8 = 254
/// What it answers when the handle went away in a message.
private let closed: UInt8 = 48
/// What it answers when a file changed or could not be read.
private let unreadable: UInt8 = 1

/// A call of a hosted function that waits more than once, from its start to its answer.
/// The worker keeps it, and a job that is stopped leaves it there. Only the job's
/// coroutine uses it.
protocol WaitingCall: AnyObject {
    /// The event to wait for, or nil once there is an answer.
    func next(in context: UnsafeMutablePointer<WorkerContext>) -> OpaquePointer?
    /// How long that wait can last from now.
    var milliseconds: UInt64 { get }
    func answer(in context: UnsafeMutablePointer<WorkerContext>) -> RocList
}

/// The worker runtime asks for this between the waits of a call (host/zig/src/call.zig).
/// It returns before the coroutine lets its thread go.
@_cdecl("zl_host_call_next")
public func callNext(_ milliseconds: UnsafeMutablePointer<UInt64>?) -> OpaquePointer? {
    guard let context = WorkerContext.task(), let call = context.pointee.thread.call else { return nil }
    guard let event = call.next(in: context) else { return nil }
    milliseconds?.pointee = call.milliseconds
    return event
}

@_cdecl("zl_host_call_answer")
public func callAnswer() -> RocList {
    guard let context = WorkerContext.task(), let call = context.pointee.thread.call else {
        return WorkerContext.answer([wrongContext])
    }
    context.pointee.thread.call = nil
    return call.answer(in: context)
}

@_cdecl("zl_host_parked")
public func workerParked(_ context: UnsafeMutableRawPointer?, _ kind: UInt8) {
    context?.assumingMemoryBound(to: WorkerContext.self).pointee.thread.parked(UInt32(kind))
}

@_cdecl("zl_host_resumed")
public func workerResumed(_ context: UnsafeMutableRawPointer?, _ kind: UInt8) {
    context?.assumingMemoryBound(to: WorkerContext.self).pointee.thread.resumed()
}

@_cdecl("zl_host_woke")
public func workerWoke(_ context: UnsafeMutableRawPointer?, _ turn: UInt64) {
    context?.assumingMemoryBound(to: WorkerContext.self).pointee.thread.woke(turn: turn)
}

@_cdecl("zl_host_past")
public func workerPast(_ context: UnsafeMutableRawPointer?, _ turn: UInt64) {
    context?.assumingMemoryBound(to: WorkerContext.self).pointee.thread.past(turn: turn)
}

@_cdecl("zl_host_records_turns")
public func workerRecordsTurns() -> UInt8 { Observe.current?.recordsSteps == true ? 1 : 0 }

/// By `ZL_TURN_*`, each with how many numbers it has.
private let turnSteps: [(String, Int)] = [("enter", 3), ("leave", 1), ("over", 1), ("gave", 1), ("lend", 1), ("stop", 1), ("first", 3), ("given", 2), ("asked", 1), ("dealt", 0)]

@_cdecl("zl_host_turn")
public func workerTurn(_ step: UInt8, _ task: UInt64, _ place: UInt64, _ age: UInt64) {
    let (name, count) = turnSteps[Int(step)]
    Observe.transition("worker_turns", "turns", name, [task, place, age].prefix(count).map(Int64.init))
}

@_cdecl("zl_host_turns")
public func workerTurns(_ values: UnsafePointer<Int64>?, _ count: UInt64) {
    Observe.snapshot("worker_turns", "turns", Array(UnsafeBufferPointer(start: values, count: Int(count))))
}

/// Only a task's job may wait here. A preparation may not, nor may the page. The
/// resource of `token` stays open during the wait. 0 names no handle.
@_cdecl("zl_host_wait_begins")
public func workerWaitBegins(_ token: UInt64) -> UInt8 {
    guard let context = WorkerContext.current, context.pointee.inCall, context.pointee.mayWait else { return wrongContext }
    context.checkStop()
    if token == 0 {
        context.pointee.thread.table.closeDropped()
    } else {
        guard context.pin(token, as: HandleKind.of(token)) != nil else { return closed }
    }
    return 0
}

/// A job that was stopped while it waited unwinds from here.
@_cdecl("zl_host_wait_ended")
public func workerWaitEnded(_ token: UInt64, _ milliseconds: UInt64) {
    guard let context = WorkerContext.current else { return }
    context.checkStop()
    context.pointee.system.time?.waited(milliseconds)
    guard token != 0, let kind = HandleKind.of(token) else { return }
    context.pointee.thread.table.unpin(token, as: kind)
}

/// The event of the stored-file operation that the running job asked for.
@_cdecl("zl_host_stored_event")
public func workerStoredEvent() -> OpaquePointer? {
    WorkerContext.current?.pointee.thread.files.storedEvent
}

/// The update stays Roc's while it has to wait. This never waits itself.
@_cdecl("zl_host_stream_offer")
public func streamOffered(_ update: RocList, _ room: UnsafeMutablePointer<OpaquePointer?>?) -> UInt8 {
    guard let context = WorkerContext.task() else {
        update.releaseBytes()
        return wrongContext
    }
    _ = WorkerContext.job("Worker.stream")
    let (answer, event) = context.pointee.thread.offer(
        UnsafeRawBufferPointer(start: update.elements, count: update.length), at: context.pointee.system.time)
    room?.pointee = event
    if event == nil { update.releaseBytes() }
    return answer
}

/// The event of the next piece that the running job reads. The one that has come is
/// done, and the job says so if its digest reports.
@_cdecl("zl_host_read_next")
public func workerReadNext() -> OpaquePointer? {
    guard let context = WorkerContext.current else { return nil }
    let event = context.pointee.thread.files.nextPiece()
    if let report = context.pointee.thread.files.digestReport { _ = context.pointee.thread.report(report, at: context.pointee.system.time) }
    return event
}

@_cdecl("zl_host_read_ended")
public func workerReadEnded() -> UInt8 {
    guard let context = WorkerContext.current else { return wrongContext }
    if context.pointee.thread.files.isCopied() { return context.pointee.thread.files.isUnreadable ? unreadable : 0 }
    context.fault(.executor, "executor: the host could not copy a file into a builder")
}

// Swift checks each exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkWaitSignatures() {
    zl_host_parked(nil, 0)
    zl_host_resumed(nil, 0)
    zl_host_woke(nil, 0)
    zl_host_past(nil, 0)
    _ = zl_host_records_turns()
    zl_host_turn(0, 0, 0, 0)
    zl_host_turns(nil, 0)
    _ = zl_host_wait_begins(0)
    zl_host_wait_ended(0, 0)
    _ = zl_host_stored_event()
    _ = zl_host_stream_offer(RocList(), nil)
    _ = zl_host_read_next()
    _ = zl_host_read_ended()
    _ = zl_host_call_next(nil)
    _ = zl_host_call_answer()
}
