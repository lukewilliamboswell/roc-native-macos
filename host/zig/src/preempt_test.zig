const zl = @import("zl.zig");
const c = @import("zl_header");
const stops = @import("stop.zig");
const timers = @import("timers.zig");
const Task = @import("wait.zig").Task;

// What `preempt_test.c` needs beside zl.h.

pub const std_options_debug_io = zl.std_options_debug_io;
pub const std_options_debug_threaded_io = zl.std_options_debug_threaded_io;
pub const std_options = zl.std_options;
pub const panic = zl.panic;

/// End the slice of the task now, and take it for the youngest. So it is asked to give
/// way by the rule that always holds, as soon as `limit` others are past their slice.
export fn test_slice(handle: ?*c.zl_task) void {
    const task = Task.of(handle);
    if (!stops.gives_way) return;
    timers.mutex.lock();
    defer timers.mutex.unlock();
    if (task.turn.at != .first and task.turn.at != .past or task.turn.asked) return;
    timers.turns.over(&task.turn);
    task.turn.age = timers.place();
    timers.deal(.another);
}

export fn test_any_processor() void {
    stops.giveWayOnAnyProcessor();
    timers.turns.slices = stops.gives_way;
}

export fn test_slices(task: ?*c.zl_task) u32 {
    return Task.of(task).slices.load(.monotonic);
}

export fn test_code(start: [*]const u8, end: [*]const u8) void {
    stops.fixed[0] = .{ .start = @intFromPtr(start), .end = @intFromPtr(end) };
}
