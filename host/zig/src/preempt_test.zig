const zl = @import("zl.zig");
const c = @import("zl_header");
const stops = @import("stop.zig");
const Task = @import("wait.zig").Task;

// What `preempt_test.c` needs beside zl.h.

pub const std_options_debug_io = zl.std_options_debug_io;
pub const std_options_debug_threaded_io = zl.std_options_debug_threaded_io;
pub const std_options = zl.std_options;
pub const panic = zl.panic;

export fn test_slice(task: ?*c.zl_task) void {
    stops.slice(Task.of(task));
}

export fn test_any_processor() void {
    stops.giveWayOnAnyProcessor();
}

export fn test_slices(task: ?*c.zl_task) u32 {
    return Task.of(task).slices.load(.monotonic);
}

export fn test_code(start: [*]const u8, end: [*]const u8) void {
    stops.fixed[0] = .{ .start = @intFromPtr(start), .end = @intFromPtr(end) };
}
