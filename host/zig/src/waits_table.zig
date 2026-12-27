const c = @import("roc_header");

/// What the worker runtime does for each hosted function that waits, by the name that
/// Roc calls. `waits.zig` calls it and `zl.zig` fills it in.
pub const Table = extern struct {
    roc_wait_sleep: *const @TypeOf(c.roc_wait_sleep),
    roc_stream_emit: *const @TypeOf(c.roc_stream_emit),
    roc_wait_look_again: *const @TypeOf(c.roc_wait_look_again),
    roc_wait_stored: *const @TypeOf(c.roc_wait_stored),
    roc_wait_read: *const @TypeOf(c.roc_wait_read),
    roc_wait_tcp_connect: *const @TypeOf(c.roc_wait_tcp_connect),
    roc_wait_tcp_read: *const @TypeOf(c.roc_wait_tcp_read),
    roc_wait_tcp_write: *const @TypeOf(c.roc_wait_tcp_write),
    roc_wait_tcp_line: *const @TypeOf(c.roc_wait_tcp_line),
    roc_wait_cmd_output: *const @TypeOf(c.roc_wait_cmd_output),
    roc_wait_cmd_read: *const @TypeOf(c.roc_wait_cmd_read),
    roc_wait_cmd_line: *const @TypeOf(c.roc_wait_cmd_line),
    roc_wait_cmd_write: *const @TypeOf(c.roc_wait_cmd_write),
    roc_wait_cmd_wait: *const @TypeOf(c.roc_wait_cmd_wait),
    roc_wait_folder_open: *const @TypeOf(c.roc_wait_folder_open),
    roc_wait_folder_entries: *const @TypeOf(c.roc_wait_folder_entries),
    roc_wait_folder_more: *const @TypeOf(c.roc_wait_folder_more),
};
