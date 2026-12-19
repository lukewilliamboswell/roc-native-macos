const std = @import("std");
const zio = @import("zio");
const c = @import("zl_header");

const allocator = std.heap.c_allocator;
const Handle = zio.JoinHandle(void);
const Entry = @typeInfo(c.zl_entry).optional.child;

var start_claimed = std.atomic.Value(bool).init(false);
var active = std.atomic.Value(?*zio.Runtime).init(null);
var context_key: zio.TaskLocal(?*anyopaque) = .{};

var yields = std.atomic.Value(u64).init(0);
var migrations = std.atomic.Value(u64).init(0);
var completed = std.atomic.Value(u64).init(0);

pub fn start(executors: u32, stack_bytes: u64) callconv(.c) u8 {
    if (executors == 0 or executors > zio.max_executors) return 0;

    var options: zio.RuntimeOptions = .{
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
    const instance = zio.Runtime.init(allocator, options) catch {
        start_claimed.store(false, .release);
        return 0;
    };
    active.store(instance, .release);
    return 1;
}

pub fn spawn(entry: c.zl_entry, context: ?*anyopaque) callconv(.c) ?*c.zl_task {
    const instance = active.load(.acquire) orelse @panic("zl_spawn called before the worker runtime started");
    // zio may yield the spawning task for backpressure on a busy executor.
    // Inspect the binding itself, because a task can have a null payload.
    if (context_key.get() != null) @panic("zl_spawn cannot run inside a worker coroutine");
    const callback = entry orelse @panic("zl_spawn requires an entry function");
    const handle = allocator.create(Handle) catch @panic("could not allocate a worker task handle");
    handle.* = instance.spawn(run, .{ callback, context }) catch @panic("could not allocate a worker task and its stack");
    return @ptrCast(handle);
}

fn run(entry: Entry, context: ?*anyopaque) void {
    var binding: @TypeOf(context_key).Node = .unset;
    context_key.set(&binding, context);
    entry(context);
    context_key.clear(&binding);
    _ = completed.fetchAdd(1, .acq_rel);
}

pub fn drop(task: ?*c.zl_task) callconv(.c) void {
    const handle: *Handle = @ptrCast(@alignCast(task orelse @panic("zl_drop requires a task handle")));
    // zio retains the task until scheduler cleanup has finished, even when
    // the entry callback returned just before the caller released the handle.
    handle.detach();
    allocator.destroy(handle);
}

pub fn current() callconv(.c) ?*anyopaque {
    return context_key.get() orelse null;
}

pub fn yield() callconv(.c) void {
    if (context_key.get() == null) @panic("zl_yield requires a worker coroutine");
    const before = std.c.pthread_self();
    zio.yieldBehind();
    if (std.c.pthread_self() != before) _ = migrations.fetchAdd(1, .monotonic);
    _ = yields.fetchAdd(1, .monotonic);
}

pub fn stat(which: u32) callconv(.c) u64 {
    return switch (which) {
        c.ZL_STAT_YIELDS => yields.load(.monotonic),
        c.ZL_STAT_MIGRATIONS => migrations.load(.monotonic),
        c.ZL_STAT_COMPLETED => completed.load(.acquire),
        else => 0,
    };
}
