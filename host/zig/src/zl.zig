//! SPIKE (spike/REPORT.md, stage C): the host's Zig layer. It owns a zio
//! runtime whose executors run worker instances as stackful coroutines,
//! and gives the Swift host the few waits a coroutine may make: a sleep
//! and an event. Swift calls these by symbol (host/Workers.swift).
//!
//! The AppKit main thread is no executor: it spawns, sets events and
//! cancels from outside, as zio allows of a foreign thread.
const std = @import("std");
const zio = @import("zio");
const options = @import("build_options");

pub const zio_options: zio.Options = .{
    .scheduling = if (options.pinned) .pinned else .work_stealing,
};

var runtime: ?*zio.Runtime = null;
var parked: std.atomic.Value(u64) = .init(0);
var parked_peak: std.atomic.Value(u64) = .init(0);
var live: std.atomic.Value(u64) = .init(0);
var live_peak: std.atomic.Value(u64) = .init(0);
var spawned: std.atomic.Value(u64) = .init(0);
var resumed_elsewhere: std.atomic.Value(u64) = .init(0);

const Entry = *const fn (?*anyopaque) callconv(.c) void;

const Task = struct {
    handle: zio.JoinHandle(void),
    entry: Entry,
    context: ?*anyopaque,
};

extern fn pthread_threadid_np(thread: ?*anyopaque, id: *u64) c_int;

fn tid() u64 {
    var id: u64 = 0;
    _ = pthread_threadid_np(null, &id);
    return id;
}

/// Start the runtime with `executors` threads, each coroutine with
/// `reserve_kib` of stack reserved. 1 when it started.
export fn zl_start(executors: u32, reserve_kib: u64) callconv(.c) u8 {
    if (runtime != null) return 1;
    runtime = zio.Runtime.init(std.heap.c_allocator, .{
        .executors = .exact(@intCast(@max(executors, 1))),
        .enable_main_executor = false,
        .stack_pool = .{ .maximum_size = reserve_kib * 1024, .committed_size = 256 * 1024 },
    }) catch return 0;
    return 1;
}

export fn zl_pinned() callconv(.c) u8 {
    return @intFromBool(options.pinned);
}

fn run(task: *Task) void {
    const now = live.fetchAdd(1, .acq_rel) + 1;
    _ = live_peak.fetchMax(now, .acq_rel);
    task.entry(task.context);
    _ = live.fetchSub(1, .acq_rel);
}

/// Run `entry(context)` on a coroutine. Null when zio refuses.
export fn zl_spawn(entry: Entry, context: ?*anyopaque) callconv(.c) ?*Task {
    const rt = runtime orelse return null;
    const task = std.heap.c_allocator.create(Task) catch return null;
    task.* = .{ .handle = undefined, .entry = entry, .context = context };
    task.handle = rt.spawn(run, .{task}) catch {
        std.heap.c_allocator.destroy(task);
        return null;
    };
    _ = spawned.fetchAdd(1, .monotonic);
    return task;
}

/// Ask a coroutine to stop waiting: the wait it is in, or its next one,
/// answers 1. From any thread.
export fn zl_cancel(task: *Task) callconv(.c) void {
    task.handle.requestCancel();
}

/// The owner is done with the handle (the coroutine may still be ending).
export fn zl_drop(task: *Task) callconv(.c) void {
    task.handle.detach();
    std.heap.c_allocator.destroy(task);
}

fn before() u64 {
    const now = parked.fetchAdd(1, .acq_rel) + 1;
    _ = parked_peak.fetchMax(now, .acq_rel);
    return tid();
}

fn after(was: u64) void {
    _ = parked.fetchSub(1, .acq_rel);
    if (tid() != was) _ = resumed_elsewhere.fetchAdd(1, .monotonic);
}

/// Park the calling coroutine for `ms`. 1 when it was cancelled instead.
export fn zl_sleep(ms: u64) callconv(.c) u8 {
    const was = before();
    defer after(was);
    zio.sleep(.fromMilliseconds(@intCast(ms))) catch return 1;
    return 0;
}

export fn zl_event_new() callconv(.c) ?*zio.Event {
    const event = std.heap.c_allocator.create(zio.Event) catch return null;
    event.* = .init;
    return event;
}

export fn zl_event_free(event: *zio.Event) callconv(.c) void {
    std.heap.c_allocator.destroy(event);
}

/// From any thread.
export fn zl_event_set(event: *zio.Event) callconv(.c) void {
    event.set();
}

export fn zl_event_reset(event: *zio.Event) callconv(.c) void {
    event.reset();
}

/// Park the calling coroutine until the event is set. 1 when cancelled.
export fn zl_event_wait(event: *zio.Event) callconv(.c) u8 {
    const was = before();
    defer after(was);
    event.wait() catch return 1;
    return 0;
}

/// 0 coroutines parked now, 1 the most at once, 2 coroutines alive, 3 the
/// most at once, 4 spawned, 5 resumes on another thread than the park.
export fn zl_stat(which: u32) callconv(.c) u64 {
    return switch (which) {
        0 => parked.load(.acquire),
        1 => parked_peak.load(.acquire),
        2 => live.load(.acquire),
        3 => live_peak.load(.acquire),
        4 => spawned.load(.acquire),
        5 => resumed_elsewhere.load(.acquire),
        else => 0,
    };
}
