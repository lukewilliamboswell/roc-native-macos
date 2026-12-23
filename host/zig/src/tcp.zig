const std = @import("std");
const c = @import("zl_header");
const wait = @import("wait.zig");

// The hosted functions of `TcpHost` that wait. The host begins a call and keeps
// it for the job, so no Swift frame is on the stack during a wait, and a job
// that is stopped leaves the call to its host.

/// `TcpHost.connect!`
pub fn connect(request: c.RocList) callconv(.c) c.RocList {
    c.zl_host_tcp_connect(request);
    return finish();
}

/// `TcpHost.read!`
pub fn read(token: u64, max: u64) callconv(.c) c.RocList {
    c.zl_host_tcp_read(token, max);
    return finish();
}

/// `TcpHost.write!`
pub fn write(token: u64, bytes: c.RocList) callconv(.c) c.RocList {
    c.zl_host_tcp_write(token, bytes);
    return finish();
}

/// `TcpHost.line!`
pub fn line(token: u64) callconv(.c) c.RocList {
    c.zl_host_tcp_line(token);
    return finish();
}

/// `zl_find`
pub fn find(text: [*c]const u8, count: u64, byte: u8) callconv(.c) u64 {
    return std.mem.indexOfScalar(u8, text[0..@intCast(count)], byte) orelse count;
}

fn finish() c.RocList {
    var ms: u64 = 0;
    while (c.zl_host_tcp_next(&ms)) |event| {
        // The host sees by itself whether the time is over.
        _ = wait.peerWait(event, ms);
        // This does not return to a job that was stopped.
        c.zl_host_wait_ended(0, 0);
    }
    return c.zl_host_tcp_answer();
}
