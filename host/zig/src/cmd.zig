const c = @import("zl_header");
const call = @import("call.zig");

// The hosted functions of `CmdHost` that wait.

/// `CmdHost.output!`
pub fn output(request: c.RocList) callconv(.c) c.RocList {
    c.zl_host_cmd_output(request);
    return call.finish();
}
