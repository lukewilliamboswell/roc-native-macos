const std = @import("std");
const builtin = @import("builtin");
const c = @import("zl_header");
const coro = @import("coro");
const runtime = @import("runtime.zig");
const wait = @import("wait.zig");
const jobs = @import("jobs.zig");
const stream = @import("stream.zig");
const tcp = @import("tcp.zig");
const cmd = @import("cmd.zig");
const folder = @import("folder.zig");
const crash = @import("crash.zig");
const timers = @import("timers.zig");
const stop = @import("stop.zig");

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
    checkExport("zl_report_signals", crash.install);
    checkExport("zl_recorded", crash.setRecorded);
    checkExport("zl_start", runtime.start);
    checkExport("zl_spawn", runtime.spawn);
    checkExport("zl_wake", runtime.wake);
    checkExport("zl_place", timers.place);
    checkExport("zl_place_first", timers.placeAhead);
    checkExport("zl_go_first", runtime.goFirst);
    checkExport("zl_keep", runtime.keep);
    checkExport("zl_gives_way", stop.givesWay);
    checkExport("zl_cancel", runtime.cancel);
    checkExport("zl_sleep", wait.sleep);
    checkExport("zl_clock", timers.clock);
    checkExport("zl_hold", timers.hold);
    checkExport("zl_can_skip", timers.canSkip);
    checkExport("zl_skip", timers.skip);
    checkExport("zl_mark", timers.mark);
    checkExport("zl_settled", timers.settled);
    checkExport("zl_look_again", wait.lookAgain);
    checkExport("zl_event_new", wait.eventNew);
    checkExport("zl_event_free", wait.eventFree);
    checkExport("zl_event_set", wait.eventSet);
    checkExport("zl_event_wait", wait.eventWait);
    checkExport("roc_wait_sleep", jobs.sleep);
    checkExport("roc_stream_emit", stream.emit);
    checkExport("roc_wait_look_again", jobs.lookAgain);
    checkExport("roc_wait_stored", jobs.stored);
    checkExport("roc_wait_read", jobs.read);
    checkExport("roc_wait_tcp_connect", tcp.connect);
    checkExport("roc_wait_tcp_read", tcp.read);
    checkExport("roc_wait_tcp_write", tcp.write);
    checkExport("roc_wait_tcp_line", tcp.line);
    checkExport("roc_wait_cmd_output", cmd.output);
    checkExport("roc_wait_cmd_read", cmd.read);
    checkExport("roc_wait_cmd_line", cmd.line);
    checkExport("roc_wait_cmd_write", cmd.write);
    checkExport("roc_wait_cmd_wait", cmd.wait);
    checkExport("roc_wait_folder_open", folder.open);
    checkExport("roc_wait_folder_entries", folder.entries);
    checkExport("roc_wait_folder_more", folder.more);
    checkExport("zl_find", tcp.find);
    checkExport("zl_drop", runtime.drop);
    checkExport("zl_current", runtime.current);
    checkExport("zl_stop_landed", runtime.stopLanded);
    checkExport("zl_stop_tries", runtime.stopTries);
    checkExport("zl_slices", runtime.slices);
    checkExport("zl_yield", runtime.yield);
    checkExport("zl_stat", runtime.stat);
    checkExport("zl_max_threads", runtime.maxThreads);

    @export(&coro.Signal.raise, .{ .name = "zl_signal_raise" });
    @export(&coro.Signal.clear, .{ .name = "zl_signal_clear" });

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
