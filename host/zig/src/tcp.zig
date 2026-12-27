const std = @import("std");
const c = @import("zl_header");
const call = @import("call.zig");

// The hosted functions of `TcpHost` that wait.

/// `TcpHost.connect!`
pub fn connect(request: c.RocList) callconv(.c) c.RocList {
    c.zl_host_tcp_connect(request);
    return call.finish();
}

/// `TcpHost.read!`
pub fn read(token: u64, max: u64) callconv(.c) c.RocList {
    c.zl_host_tcp_read(token, max);
    return call.finish();
}

/// `TcpHost.write!`
pub fn write(token: u64, bytes: c.RocList) callconv(.c) c.RocList {
    c.zl_host_tcp_write(token, bytes);
    return call.finish();
}

/// `TcpHost.line!`
pub fn line(token: u64) callconv(.c) c.RocList {
    c.zl_host_tcp_line(token);
    return call.finish();
}

/// `zl_find`
pub fn find(text: [*c]const u8, count: u64, byte: u8) callconv(.c) u64 {
    return std.mem.indexOfScalar(u8, text[0..@intCast(count)], byte) orelse count;
}
