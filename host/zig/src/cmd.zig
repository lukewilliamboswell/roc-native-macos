const c = @import("zl_header");
const call = @import("call.zig");

// The hosted functions of `CmdHost` that wait.

/// `CmdHost.output!`
pub fn output(request: c.RocList) callconv(.c) c.RocList {
    c.zl_host_cmd_output(request);
    return call.finish();
}

/// `CmdHost.read!`
pub fn read(token: u64, stream: u8) callconv(.c) c.RocList {
    c.zl_host_cmd_read(token, stream);
    return call.finish();
}

/// `CmdHost.line!`
pub fn line(token: u64) callconv(.c) c.RocList {
    c.zl_host_cmd_line(token);
    return call.finish();
}

/// `CmdHost.write!`
pub fn write(token: u64, bytes: c.RocList) callconv(.c) c.RocList {
    c.zl_host_cmd_write(token, bytes);
    return call.finish();
}

/// `CmdHost.wait!`
pub fn wait(token: u64) callconv(.c) c.RocList {
    c.zl_host_cmd_wait(token);
    return call.finish();
}
