const c = @import("zl_header");
const wait = @import("wait.zig");

// The host begins a call and keeps it for the job, so no Swift frame is on the stack
// during a wait, and a job that is stopped leaves the call to its host.

pub fn finish() c.RocList {
    var ms: u64 = 0;
    while (c.zl_host_call_next(&ms)) |event| {
        // The host sees by itself whether the time is over.
        _ = wait.peerWait(event, ms);
        // This does not return to a job that was stopped.
        c.zl_host_wait_ended(0, 0);
    }
    return c.zl_host_call_answer();
}
