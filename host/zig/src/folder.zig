const c = @import("zl_header");
const call = @import("call.zig");

// The hosted functions of `FolderHost` that wait.

/// `FolderHost.open!`
pub fn open(token: u64, request: c.RocList) callconv(.c) c.RocList {
    c.zl_host_folder_open(token, request);
    return call.finish();
}

/// `FolderHost.entries!`
pub fn entries(token: u64, with_hidden: u8) callconv(.c) c.RocList {
    c.zl_host_folder_entries(token, with_hidden);
    return call.finish();
}

/// `FolderHost.more!`
pub fn more(token: u64, number: u64) callconv(.c) c.RocList {
    c.zl_host_folder_more(token, number);
    return call.finish();
}
