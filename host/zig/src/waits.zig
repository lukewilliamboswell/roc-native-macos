const std = @import("std");
const c = @import("roc_header");
const Table = @import("waits_table.zig").Table;

// The root of an object that every app links. It must not refer to the worker runtime,
// or the linker would take that too.

pub const std_options_debug_io = std.Io.failing;
pub const std_options_debug_threaded_io = null;
pub const panic = std.debug.no_panic;

/// Set before Roc runs, and never again.
var table: ?*const Table = null;

export fn waits_install(new: *const Table) void {
    table = new;
}

fn runtime(comptime name: []const u8) @FieldType(Table, name) {
    return @field(table orelse missing(name), name);
}

fn missing(comptime name: []const u8) noreturn {
    const text = "`" ++ name ++ "` needs Grants.workers in the app's grants";
    c.roc_crashed(text, text.len);
    @trap();
}

comptime {
    for (@typeInfo(Table).@"struct".field_names) |name| {
        if (@TypeOf(@field(@This(), name)) != @TypeOf(@field(c, name))) {
            @compileError("roc_swift_abi.h and Zig disagree on the signature of " ++ name);
        }
    }
}

export fn roc_wait_sleep(arg0: u64) u8 {
    return runtime("roc_wait_sleep")(arg0);
}
export fn roc_stream_emit(arg0: c.RocList) u8 {
    return runtime("roc_stream_emit")(arg0);
}
export fn roc_wait_look_again(arg0: u64, arg1: u64) u8 {
    return runtime("roc_wait_look_again")(arg0, arg1);
}
export fn roc_wait_stored() u8 {
    return runtime("roc_wait_stored")();
}
export fn roc_wait_read() u8 {
    return runtime("roc_wait_read")();
}
export fn roc_wait_tcp_connect(arg0: c.RocList) c.RocList {
    return runtime("roc_wait_tcp_connect")(arg0);
}
export fn roc_wait_tcp_read(arg0: u64, arg1: u64) c.RocList {
    return runtime("roc_wait_tcp_read")(arg0, arg1);
}
export fn roc_wait_tcp_write(arg0: u64, arg1: c.RocList) c.RocList {
    return runtime("roc_wait_tcp_write")(arg0, arg1);
}
export fn roc_wait_tcp_line(arg0: u64) c.RocList {
    return runtime("roc_wait_tcp_line")(arg0);
}
export fn roc_wait_cmd_output(arg0: c.RocList) c.RocList {
    return runtime("roc_wait_cmd_output")(arg0);
}
export fn roc_wait_cmd_read(arg0: u64, arg1: u8) c.RocList {
    return runtime("roc_wait_cmd_read")(arg0, arg1);
}
export fn roc_wait_cmd_line(arg0: u64) c.RocList {
    return runtime("roc_wait_cmd_line")(arg0);
}
export fn roc_wait_cmd_write(arg0: u64, arg1: c.RocList) c.RocList {
    return runtime("roc_wait_cmd_write")(arg0, arg1);
}
export fn roc_wait_cmd_wait(arg0: u64) c.RocList {
    return runtime("roc_wait_cmd_wait")(arg0);
}
export fn roc_wait_folder_open(arg0: u64, arg1: c.RocList) c.RocList {
    return runtime("roc_wait_folder_open")(arg0, arg1);
}
export fn roc_wait_folder_entries(arg0: u64, arg1: u8) c.RocList {
    return runtime("roc_wait_folder_entries")(arg0, arg1);
}
export fn roc_wait_folder_more(arg0: u64, arg1: u64) c.RocList {
    return runtime("roc_wait_folder_more")(arg0, arg1);
}
