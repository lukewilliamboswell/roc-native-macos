const std = @import("std");
const coro = @import("coro");
const c = @import("zl_header");
const Task = @import("wait.zig").Task;
const timers = @import("timers.zig");
const stop = @import("stop.zig");

const allocator = std.heap.c_allocator;

var start_claimed = std.atomic.Value(bool).init(false);
var active = std.atomic.Value(?*coro.Runtime).init(null);
var stack_bytes_each: usize = 0;
var task_key: coro.TaskLocal(*Task) = .{};

var yields = std.atomic.Value(u64).init(0);
var migrations = std.atomic.Value(u64).init(0);
var spawned = std.atomic.Value(u64).init(0);
var completed = std.atomic.Value(u64).init(0);

pub fn maxThreads() callconv(.c) u32 {
    return coro.max_executors;
}

/// The threads for `limit` jobs past their slice, for as many in long calls of the
/// host, one for first slices, and one that is given to nobody.
fn executorsFor(limit: u32) u32 {
    return 2 *| limit +| 2;
}

pub fn start(limit: u32, stack_bytes: u64) callconv(.c) u8 {
    const executors = executorsFor(limit);
    if (limit == 0 or executors > coro.max_executors) return 0;

    var options: coro.RuntimeOptions = .{
        .executors = .exact(@intCast(executors)),
        .enable_main_executor = false,
    };
    if (stack_bytes != 0) {
        // Leave room for rounding, a guard page per stack, and the slab header.
        const page = std.heap.pageSize();
        const maximum = (std.math.maxInt(usize) - page) / options.stack_pool.slab_slots - 2 * page;
        if (stack_bytes > maximum) return 0;
        options.stack_pool.maximum_size = @intCast(stack_bytes);
        options.stack_pool.committed_size = @intCast(stack_bytes);
    }

    // The winner owns startup. Only publish a fully initialized runtime.
    // A failed initialization releases the claim so a later call can retry.
    if (start_claimed.cmpxchgStrong(false, true, .acq_rel, .monotonic) != null) return 0;
    stack_bytes_each = options.stack_pool.maximum_size;
    const instance = coro.Runtime.init(allocator, options) catch {
        start_claimed.store(false, .release);
        return 0;
    };
    stop.init();
    timers.begin(limit, stop.gives_way);
    active.store(instance, .release);
    return 1;
}

pub fn spawn(step: c.zl_step, context: ?*anyopaque, guard: ?*anyopaque) callconv(.c) ?*c.zl_task {
    const instance = active.load(.acquire) orelse @panic("zl_spawn called before the worker runtime started");
    // zio may yield the spawning task for backpressure on a busy executor.
    if (running() != null) @panic("zl_spawn cannot run inside a worker coroutine");
    const task = allocator.create(Task) catch return null;
    task.* = .{ .step = step orelse @panic("zl_spawn requires a step function"), .context = context, .guard = guard, .number = spawned.fetchAdd(1, .monotonic) + 1 };
    var handle = instance.spawn(run, .{task}) catch {
        allocator.destroy(task);
        return null;
    };
    // zio keeps the coroutine until its own cleanup has finished. The task's
    // two references are its owner's and the coroutine's.
    handle.detach();
    return @ptrCast(task);
}

fn run(task: *Task) void {
    var binding: @TypeOf(task_key).Node = .unset;
    task_key.set(&binding, task);
    task.lowest = @frameAddress() - stack_bytes_each;
    while (true) {
        // Whoever wakes the task has posted its order first.
        task.awaitTurn();
        task.onThread();
        const goes_on = task.step(task.context) != 0;
        task.was_outside = false;
        task.offThread();
        if (!goes_on) break;
        timers.leave(task, .waits);
    }
    timers.ended(task);
    task_key.clear(&binding);
    _ = completed.fetchAdd(1, .acq_rel);
    task.release();
}

pub fn running() ?*Task {
    return task_key.get();
}

pub fn wake(task: ?*c.zl_task, place: u64, order: u64) callconv(.c) void {
    timers.order(Task.of(task), place, order);
}

pub fn goFirst(task: ?*c.zl_task) callconv(.c) void {
    timers.goFirst(Task.of(task));
}

pub fn keep(on: u8) callconv(.c) void {
    timers.keep(running() orelse @panic("zl_keep requires a worker coroutine"), on != 0);
}

pub fn cancel(task: ?*c.zl_task) callconv(.c) void {
    Task.of(task).stop();
}

pub fn drop(task: ?*c.zl_task) callconv(.c) void {
    Task.of(task).release();
}

pub fn stopLanded() callconv(.c) void {
    const task = running() orelse return;
    timers.landed(task);
}

pub fn stopTries() callconv(.c) u32 {
    const task = running() orelse return 0;
    return task.tries.load(.monotonic);
}

pub fn slices(refusals: [*c]u32) callconv(.c) u32 {
    const task = running();
    if (refusals != null) refusals.* = if (task) |one| one.refusals.swap(0, .monotonic) else 0;
    return if (task) |one| one.slices.swap(0, .monotonic) else 0;
}

pub fn current() callconv(.c) ?*anyopaque {
    return if (running()) |task| task.context else null;
}

pub fn yield() callconv(.c) void {
    if (running() == null) @panic("zl_yield requires a worker coroutine");
    const before = std.c.pthread_self();
    const task = running().?;
    task.offThread();
    timers.leave(task, .yields);
    task.awaitTurn();
    task.onThread();
    if (std.c.pthread_self() != before) _ = migrations.fetchAdd(1, .monotonic);
    _ = yields.fetchAdd(1, .monotonic);
}

pub fn stat(which: u32) callconv(.c) u64 {
    return switch (which) {
        c.ZL_STAT_YIELDS => yields.load(.monotonic),
        c.ZL_STAT_MIGRATIONS => migrations.load(.monotonic),
        c.ZL_STAT_COMPLETED => completed.load(.acquire),
        c.ZL_STAT_SIGNALS => @atomicLoad(u64, &stop.signals, .acquire),
        else => 0,
    };
}
