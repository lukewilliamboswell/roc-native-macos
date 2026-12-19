//! The bench host's entry: start the engine, run the scenario BENCH names.
const std = @import("std");
const zio = @import("zio");
const core = @import("core.zig");

pub const zio_options: zio.Options = .{
    .scheduling = if (core.pinned) .pinned else .work_stealing,
};

const scenarios = .{
    .{ "crawl", @import("scenarios/crawl.zig") },
    .{ "wake", @import("scenarios/wake.zig") },
    .{ "park", @import("scenarios/park.zig") },
    .{ "alloc", @import("scenarios/alloc.zig") },
    .{ "handles", @import("scenarios/handles.zig") },
    .{ "stop", @import("scenarios/stop.zig") },
    .{ "startend", @import("scenarios/startend.zig") },
    .{ "stack", @import("scenarios/stack.zig") },
    .{ "stream", @import("scenarios/stream.zig") },
    .{ "crossing", @import("scenarios/crossing.zig") },
    .{ "mixed", @import("scenarios/mixed.zig") },
    .{ "preempt", @import("scenarios/preempt.zig") },
};

export fn main(_: c_int, _: [*][*:0]u8) c_int {
    const name = core.envText("BENCH", "");
    inline for (scenarios) |entry| {
        if (std.mem.eql(u8, name, entry[0])) {
            entry[1].run();
            core.deinit();
            return 0;
        }
    }
    core.say("BENCH names no scenario; one of:", .{});
    inline for (scenarios) |entry| core.say("  {s}", .{entry[0]});
    return 2;
}
