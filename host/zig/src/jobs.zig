const c = @import("zl_header");
const wait = @import("wait.zig");

// The hosted functions that wait. While one waits, the stack holds Roc's
// frames and Zig's. The host refuses a call from outside a job's task, and
// unwinds the job when it was stopped, in functions that return first.

/// `WaitHost.sleep!`
pub fn sleep(ms: u64) callconv(.c) u8 {
    const refusal = c.zl_host_wait_begins();
    if (refusal != 0) return refusal;
    _ = wait.sleep(ms);
    c.zl_host_wait_ended();
    return 0;
}
