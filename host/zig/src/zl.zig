const std = @import("std");
const builtin = @import("builtin");
const c = @import("zl_header");
const runtime = @import("runtime.zig");

pub const std_options_debug_io = std.Io.failing;
pub const std_options_debug_threaded_io = null;
// The default logger cannot lock stderr with a failing Io. Recoverable zio
// failures go back to the caller, and panics use the host's fatal callback.
pub const std_options: std.Options = .{ .logFn = discardLog };

fn discardLog(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime _: []const u8, _: anytype) void {}

pub const panic = std.debug.FullPanic(hostPanic);

fn hostPanic(message: []const u8, _: ?usize) noreturn {
    c.zl_host_fatal(message.ptr, message.len);
}

comptime {
    checkExport("zl_start", runtime.start);
    checkExport("zl_spawn", runtime.spawn);
    checkExport("zl_drop", runtime.drop);
    checkExport("zl_current", runtime.current);
    checkExport("zl_yield", runtime.yield);
    checkExport("zl_stat", runtime.stat);

    // Keep Zig's Intel stack probes without adding all of compiler-rt.
    if (builtin.cpu.arch == .x86_64 and builtin.os.tag == .macos) {
        @export(&@import("stack_probe.zig").probe, .{
            .name = "__zig_probe_stack",
            .visibility = .hidden,
        });
    }
}

fn checkExport(comptime name: []const u8, comptime function: anytype) void {
    if (@TypeOf(function) != @TypeOf(@field(c, name))) {
        @compileError("zl.h and Zig disagree on the signature of " ++ name);
    }
    @export(&function, .{ .name = name });
}
