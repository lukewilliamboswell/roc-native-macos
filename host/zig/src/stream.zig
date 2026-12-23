const c = @import("zl_header");
const wait = @import("wait.zig");

/// `StreamHost.emit!`. The host takes the update, or names an event that is set
/// once it has room. The wait has no Swift frame on the stack.
pub fn emit(update: c.RocList) callconv(.c) u8 {
    while (true) {
        var room: ?*c.zl_event = null;
        const answer = c.zl_host_stream_offer(update, &room);
        if (room == null) return answer;
        _ = wait.eventWait(room, c.ZL_NO_DEADLINE);
        // This does not return to a job that was stopped.
        c.zl_host_wait_ended(0, 0);
    }
}
