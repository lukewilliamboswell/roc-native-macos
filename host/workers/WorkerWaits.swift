// What the worker runtime asks of the host around a job's wait
// (host/zig/include/zl.h). Each function runs on the job's coroutine, above
// Zig's frames and Roc's, and returns before the coroutine lets its thread go.

import HostCore
import RocABI

/// What a hosted function answers when its caller may not wait.
private let wrongContext: UInt8 = 254
/// What it answers when the handle went away in a message.
private let closed: UInt8 = 48

@_cdecl("zl_host_parked")
public func workerParked(_ context: UnsafeMutableRawPointer?, _ kind: UInt8) {
    context?.assumingMemoryBound(to: WorkerContext.self).pointee.thread.parked(UInt32(kind))
}

@_cdecl("zl_host_resumed")
public func workerResumed(_ context: UnsafeMutableRawPointer?, _ kind: UInt8) {
    context?.assumingMemoryBound(to: WorkerContext.self).pointee.thread.resumed(UInt32(kind))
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

/// The event of the next piece that the running job reads.
@_cdecl("zl_host_read_next")
public func workerReadNext() -> OpaquePointer? {
    WorkerContext.current?.pointee.thread.files.nextPiece()
}

@_cdecl("zl_host_read_ended")
public func workerReadEnded() -> UInt8 {
    guard let context = WorkerContext.current else { return wrongContext }
    if context.pointee.thread.files.isCopied() { return 0 }
    context.fault(.executor, "executor: the host could not copy a file into a builder")
}

// Swift checks each exported function's C type against its declaration in
// zl.h when this file also uses that declaration. Never call this function.
private func checkWaitSignatures() {
    zl_host_parked(nil, 0)
    zl_host_resumed(nil, 0)
    _ = zl_host_wait_begins(0)
    zl_host_wait_ended(0, 0)
    _ = zl_host_stored_event()
    _ = zl_host_stream_offer(RocList(), nil)
    _ = zl_host_read_next()
    _ = zl_host_read_ended()
}
