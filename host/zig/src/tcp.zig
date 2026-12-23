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
