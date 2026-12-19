//! Bench 11, crossing. NOT IMPLEMENTED: a stub that says what it would
//! measure.
//!
//! Answers of 1 KiB to 16 MiB from a job to the page: the time and the
//! copies from the job's `List(U8)` to the page's turn (today: a copy out
//! of the worker's heap into a Swift array, a hop to the main thread, a
//! copy into a Roc list of the page's heap). And a handle moved from the
//! page to a job and back: the page's table slot retired, the job's
//! minted, and the reverse, with the resource behind it never closed.
//!
//! It needs the page's side, which the standalone harness does not have:
//! a second Roc instance with its own heap and table, on the thread that
//! plays the page. The real host has it (stage C), and this bench belongs
//! there, driven by a spec.
const core = @import("../core.zig");

pub fn run() void {
    core.say("result bench=crossing status=stub", .{});
}
