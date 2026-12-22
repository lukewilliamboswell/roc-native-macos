const std = @import("std");
const coro = @import("coro");
const Signal = coro.Signal;
const c = @import("zl_header");
const runtime = @import("runtime.zig");
const stops = @import("stop.zig");
const timers = @import("timers.zig");

const allocator = std.heap.c_allocator;

/// A worker's coroutine, as its owner and whatever wakes it hold it.
pub const Task = struct {
    step: @typeInfo(c.zl_step).optional.child,
    context: ?*anyopaque,
    /// The jump point of the step's guarded calls (`stop.zig`), if it makes any.
    guard: ?*anyopaque,
    /// The thread that runs the task, or null while none does.
    thread: std.atomic.Value(?*stops.Thread) = .init(null),
    /// How often a stop tried to interrupt it.
    tries: std.atomic.Value(u32) = .init(0),
    /// The timer thread's searches for the code that it runs (`stop.zig`).
    search: stops.Search = .{},
    /// The owner, the coroutine, and each event that it waits for.
    references: std.atomic.Value(u32) = .init(2),
    /// There may be an order for the next step.
    orders: Signal = .{},
    /// Something may have ended the wait. The task looks at what did.
    signal: Signal = .{},
    stopped: std.atomic.Value(bool) = .init(false),
    /// Set by the timer thread, under its lock.
    expired: std.atomic.Value(bool) = .init(false),
    timer: timers.Entry = .{ .due_to = .wake },
    /// Armed while the task is stopped and on a thread.
    pursuit: timers.Entry = .{ .due_to = .interrupt },

    pub fn of(task: ?*c.zl_task) *Task {
        return @ptrCast(@alignCast(task orelse @panic("the worker runtime needs a task")));
    }

    pub fn stop(task: *Task) void {
        task.stopped.store(true, .seq_cst);
        task.signal.raise();
        task.orders.raise();
        // One that waits needs no signal. `onThread` pursues it once it wakes.
        if (task.thread.load(.seq_cst) != null) timers.pursue(task);
    }

    /// The task runs here from now, until `offThread`.
    pub fn onThread(task: *Task) void {
        // In one order with `stop` and the timer thread: either this sees the
        // stop, or `stop` and the timer thread see the thread.
        task.thread.store(stops.thisThread(), .seq_cst);
        if (task.stopped.load(.seq_cst)) timers.pursue(task);
    }

    pub fn offThread(task: *Task) void {
        task.thread.store(null, .release);
    }

    pub fn retain(task: *Task) void {
        _ = task.references.fetchAdd(1, .monotonic);
    }

    pub fn release(task: *Task) void {
        if (task.references.fetchSub(1, .acq_rel) == 1) allocator.destroy(task);
    }
};

/// Idle, set, or the address of the task that waits. The address owns a
/// reference, so a set can signal a task that has stopped waiting meanwhile.
const Event = struct {
    state: std.atomic.Value(usize) = .init(idle),

    const idle = 0;
    const set = 1;

    fn of(event: ?*c.zl_event) *Event {
        return @ptrCast(@alignCast(event orelse @panic("the worker runtime needs an event")));
    }

    /// Whether the event was set. If so, it is clear again.
    fn take(event: *Event) bool {
        return event.state.cmpxchgStrong(set, idle, .acq_rel, .acquire) == null;
    }

    fn attach(event: *Event, task: *Task) void {
        task.retain();
        const seen = event.state.cmpxchgStrong(idle, @intFromPtr(task), .acq_rel, .acquire) orelse return;
        task.release();
        // A set that came first stays, and the wait finds it.
        if (seen != set) @panic("two tasks wait for one event");
    }

    fn detach(event: *Event, task: *Task) void {
        // On failure the setter took the reference.
        if (event.state.cmpxchgStrong(@intFromPtr(task), idle, .acq_rel, .acquire) == null) task.release();
    }
};

pub fn eventNew() callconv(.c) ?*c.zl_event {
    const event = allocator.create(Event) catch @panic("could not allocate an event");
    event.* = .{};
    return @ptrCast(event);
}

pub fn eventFree(event: ?*c.zl_event) callconv(.c) void {
    const freed = Event.of(event);
    if (freed.state.load(.acquire) > Event.set) @panic("freed an event that a task waits for");
    allocator.destroy(freed);
}

pub fn eventSet(event: ?*c.zl_event) callconv(.c) void {
    const previous = Event.of(event).state.swap(Event.set, .acq_rel);
    if (previous <= Event.set) return;
    const task: *Task = @ptrFromInt(previous);
    task.signal.raise();
    task.release();
}

pub fn eventWait(event: ?*c.zl_event, deadline_ms: u64) callconv(.c) u8 {
    return wait("zl_event_wait requires a worker coroutine", Event.of(event), deadline_ms);
}

pub fn sleep(ms: u64) callconv(.c) u8 {
    return wait("zl_sleep requires a worker coroutine", null, ms);
}

fn wait(comptime misuse: []const u8, event: ?*Event, ms: u64) u8 {
    const task = runtime.running() orelse @panic(misuse);
    if (task.stopped.load(.acquire)) return c.ZL_WAIT_STOPPED;
    if (event) |e| {
        if (e.take()) return c.ZL_WAIT_DONE;
        if (ms == 0) return c.ZL_WAIT_DEADLINE;
        e.attach(task);
    }

    const yields = event == null and ms == 0;
    c.zl_host_parked(task.context, @intFromBool(yields));
    task.offThread();
    const cause: u8 = if (yields) yield: {
        coro.yieldBehind();
        break :yield if (task.stopped.load(.acquire)) c.ZL_WAIT_STOPPED else c.ZL_WAIT_DONE;
    } else park(task, event, ms);
    task.onThread();
    c.zl_host_resumed(task.context, @intFromBool(yields));
    return cause;
}

fn park(task: *Task, event: ?*Event, ms: u64) u8 {
    task.expired.store(false, .monotonic);
    if (ms != c.ZL_NO_DEADLINE) timers.arm(task, ms);
    const cause: u8 = while (true) {
        // Clear the signal before looking, so one that comes after the look
        // ends the wait below. A signal left over from an earlier wait costs
        // one more look.
        task.signal.clear();
        if (task.stopped.load(.acquire)) break c.ZL_WAIT_STOPPED;
        if (event) |e| {
            if (e.take()) break c.ZL_WAIT_DONE;
        }
        if (task.expired.load(.acquire)) break if (event == null) c.ZL_WAIT_DONE else c.ZL_WAIT_DEADLINE;
        task.signal.wait();
    };
    if (ms != c.ZL_NO_DEADLINE) timers.disarm(task);
    if (event) |e| e.detach(task);
    return cause;
}
