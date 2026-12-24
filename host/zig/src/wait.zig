const std = @import("std");
const coro = @import("coro");
const Signal = coro.Signal;
const c = @import("zl_header");
const runtime = @import("runtime.zig");
const stops = @import("stop.zig");
const timers = @import("timers.zig");
const preempt = @import("preempt.zig");
const turns = @import("turns.zig");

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
    /// The end of the stack, how often the task gave way at the end of a slice,
    /// and where Roc's code was then.
    lowest: usize = 0,
    slices: std.atomic.Value(u32) = .init(0),
    /// How often it was asked again because it had not given way.
    refusals: std.atomic.Value(u32) = .init(0),
    registers: preempt.Registers = .{},
    /// The owner, the coroutine, and each event that it waits for.
    references: std.atomic.Value(u32) = .init(2),
    /// The task has its turn, or was stopped.
    signal: Signal = .{},
    has_turn: std.atomic.Value(bool) = .init(false),
    stopped: std.atomic.Value(bool) = .init(false),
    timer: timers.Entry = .{ .due_to = .wake },
    /// What a recording calls it.
    number: u64 = 0,
    // The rest is under the timers' lock too.
    turn: turns.Turn = .{},
    /// The number of its run. One begins with each order and at the end of each wait.
    run: u64 = 0,
    /// What puts it in line once it has let its thread go.
    next: ?Next = null,
    slice: timers.Entry = .{ .due_to = .slice },
    /// Armed while it is to give way, and how often it was asked.
    nudge: timers.Entry = .{ .due_to = .nudge },
    nudges: u8 = 0,
    /// It holds what others wait for, and so gives way only after that.
    keeps: bool = false,
    /// Its last wait was for what no clock ends, such as a disk or a peer.
    was_outside: bool = false,
    /// Armed while the task is stopped and on a thread.
    pursuit: timers.Entry = .{ .due_to = .interrupt },
    /// It needs no signal any more, because its job has unwound.
    landed: bool = false,
    over: bool = false,
    to_send: ?*Task = null,
    is_to_send: bool = false,

    pub const Next = struct { place: u64, age: u64, run: u64, woke: bool = false };

    pub fn of(task: ?*c.zl_task) *Task {
        return @ptrCast(@alignCast(task orelse @panic("the worker runtime needs a task")));
    }

    pub fn stop(task: *Task) void {
        task.stopped.store(true, .seq_cst);
        timers.stopped(task);
        task.signal.raise();
    }

    /// Wait for a turn. It needs none once it is stopped.
    pub fn awaitTurn(task: *Task) void {
        while (true) {
            // Clear the signal before looking, so one that comes after the look
            // ends the wait below. A signal left over from before costs one more look.
            task.signal.clear();
            if (task.has_turn.load(.acquire) or task.stopped.load(.acquire)) return;
            task.signal.wait();
        }
    }

    /// The task runs here from now, until `offThread`.
    pub fn onThread(task: *Task) void {
        // In one order with `stop` and the timer thread: either this sees the
        // stop, or `stop` and the timer thread see the thread.
        const thread = stops.thisThread();
        _ = thread.run.fetchAdd(1, .release);
        task.thread.store(thread, .seq_cst);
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

    /// False when a set came first. It stays, and the wait finds it.
    fn attach(event: *Event, task: *Task) bool {
        task.retain();
        const seen = event.state.cmpxchgStrong(idle, @intFromPtr(task), .acq_rel, .acquire) orelse return true;
        task.release();
        if (seen != set) @panic("two tasks wait for one event");
        return false;
    }

    /// After a set, the setter takes the reference.
    fn detach(event: *Event, task: *Task) void {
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
    const previous = timers.set(&Event.of(event).state, Event.set);
    if (previous <= Event.set) return;
    const task: *Task = @ptrFromInt(previous);
    task.release();
}

pub fn eventWait(event: ?*c.zl_event, deadline_ms: u64) callconv(.c) u8 {
    return wait("zl_event_wait requires a worker coroutine", .{ .event = Event.of(event), .ms = deadline_ms });
}

/// For a piece of a file, whose event always comes.
pub fn readWait(event: ?*c.zl_event) u8 {
    return wait("a read requires a worker coroutine", .{ .event = Event.of(event), .ms = c.ZL_NO_DEADLINE, .on = .file });
}

/// For the answer about a stored file.
pub fn storedWait(event: ?*c.zl_event) void {
    _ = wait("a stored file requires a worker coroutine", .{ .event = Event.of(event), .ms = c.ZL_NO_DEADLINE, .on = .stored });
}

/// For what a peer outside the app does. The deadline is on the Mac's own time,
/// as the peer is, also while the app's clock is held.
pub fn peerWait(event: ?*c.zl_event, ms: u64) u8 {
    return wait("a wait for a peer requires a worker coroutine", .{ .event = Event.of(event), .ms = ms, .on = .peer });
}

pub fn sleep(ms: u64) callconv(.c) u8 {
    return wait("zl_sleep requires a worker coroutine", .{ .ms = ms });
}

pub fn lookAgain(ms: u64, tries: u64) callconv(.c) u8 {
    return wait("zl_look_again requires a worker coroutine", .{ .ms = @max(ms, 1), .tries = tries });
}

const Wait = struct {
    event: ?*Event = null,
    ms: u64,
    /// Set for a wait between two looks for the same thing.
    tries: ?u64 = null,
    on: enum { app, stored, file, peer } = .app,

    fn kind(what: Wait) u8 {
        switch (what.on) {
            .file => return c.ZL_PARK_READ,
            .peer => return c.ZL_PARK_PEER,
            .app, .stored => {},
        }
        if (what.tries) |tries| return if (tries == 0) c.ZL_PARK_WAIT else c.ZL_PARK_LOOK;
        return if (what.event == null and what.ms == 0) c.ZL_PARK_YIELD else c.ZL_PARK_WAIT;
    }
};

fn wait(comptime misuse: []const u8, what: Wait) u8 {
    const task = runtime.running() orelse @panic(misuse);
    if (task.stopped.load(.acquire)) return c.ZL_WAIT_STOPPED;
    // Without an event to wait for, or once it is set, only its turn is missing.
    var attached = false;
    var at_once = what.event == null and what.ms == 0 and what.tries == null;
    if (what.event) |e| {
        if (e.take()) return c.ZL_WAIT_DONE;
        if (what.ms == 0) return c.ZL_WAIT_DEADLINE;
        attached = e.attach(task);
        at_once = !attached;
    }

    // The timer first: once the host has the job as parked, its clock can move.
    const kind = what.kind();
    if (kind != c.ZL_PARK_YIELD) {
        if (what.tries) |tries| {
            timers.armLook(task, what.ms, tries);
        } else if (what.ms != c.ZL_NO_DEADLINE) {
            if (what.on == .peer) timers.armPeer(task, what.ms) else timers.arm(task, what.ms);
        }
    }
    c.zl_host_parked(task.context, kind);
    task.was_outside = what.on != .app;
    task.offThread();
    timers.leave(task, if (at_once) .waited else .waits);
    task.awaitTurn();
    const cause: u8 = if (task.stopped.load(.acquire))
        c.ZL_WAIT_STOPPED
    else if (what.event) |e|
        (if (e.take()) c.ZL_WAIT_DONE else c.ZL_WAIT_DEADLINE)
    else
        c.ZL_WAIT_DONE;
    task.onThread();
    // The event first: a set that comes later finds no task to put in line.
    if (attached) what.event.?.detach(task);
    timers.disarm(task);
    if (what.tries != null) timers.looks(task);
    c.zl_host_resumed(task.context, kind);
    return cause;
}
