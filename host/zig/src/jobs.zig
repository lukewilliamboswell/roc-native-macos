const c = @import("zl_header");
const wait = @import("wait.zig");

// The hosted functions that wait. While one waits, the stack holds Roc's
// frames and Zig's. The host refuses a call from outside a job's task, and
// unwinds the job when it was stopped, in functions that return first.

/// `WaitHost.sleep!`
pub fn sleep(ms: u64) callconv(.c) u8 {
    const refusal = c.zl_host_wait_begins(0);
    if (refusal != 0) return refusal;
    _ = wait.sleep(ms);
    c.zl_host_wait_ended(0, ms);
    return 0;
}

/// `WaitHost.look_again!`
pub fn lookAgain(ms: u64, tries: u64) callconv(.c) u8 {
    const refusal = c.zl_host_wait_begins(0);
    if (refusal != 0) return refusal;
    _ = wait.lookAgain(ms, tries);
    c.zl_host_wait_ended(0, 0);
    return 0;
}

/// `WaitHost.stored!`
pub fn stored() callconv(.c) u8 {
    const refusal = c.zl_host_wait_begins(0);
    if (refusal != 0) return refusal;
    _ = wait.eventWait(c.zl_host_stored_event(), c.ZL_NO_DEADLINE);
    c.zl_host_wait_ended(0, 0);
    return 0;
}

/// `WaitHost.read!`. A preparation may wait here too, because its job reads a
/// file under the same rules.
pub fn read() callconv(.c) u8 {
    while (c.zl_host_read_next()) |event| {
        _ = wait.readWait(event);
        c.zl_host_wait_ended(0, 0);
    }
    return c.zl_host_read_ended();
}
