//! Bench 9, stack. A Roc job recurses to a depth and parks at the bottom;
//! N of them at once show what a job of that depth costs while it waits.
//! A depth past the reservation ends the process: run.sh raises the depth
//! until that happens and records how it ended.
//!
//!   BENCH_DEPTH         frames (1000)
//!   BENCH_N             jobs parked at that depth at once (100)
//!   BENCH_RESERVE_KIB   a coroutine's reservation (8192)
//!   BENCH_COMMIT_KIB    what is usable before the first growth (256)
//!
//! The body is Roc (kind 25: recurse, then wait at the gate).
const std = @import("std");
const core = @import("../core.zig");

pub fn run() void {
    const depth = core.envNumber("BENCH_DEPTH", 1000);
    const n = core.envNumber("BENCH_N", 100);
    core.init(n);
    var result = core.Result.begin("stack");
    const jobs = core.allocSlice(core.Job, n);
    var shared: core.Gate = .{};
    shared.init();
    _ = core.usleep(50_000);
    const footprint_before = core.spike_footprint();
    const virtual_before = core.spike_virtual();
    var submitted: u64 = 0;
    for (jobs, 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 25, .arg = depth, .gate = &shared };
        if (!core.submit(job)) break;
        submitted += 1;
    }
    const parked = core.waitParked(submitted, 120_000);
    const footprint = core.spike_footprint();
    const virtual = core.spike_virtual();
    var used: u64 = 0;
    var committed: u64 = 0;
    for (jobs[0..submitted]) |*job| {
        used = @max(used, job.stack_used);
        committed = @max(committed, job.stack_committed);
    }
    shared.open();
    _ = core.waitFinished(submitted, 120_000);
    for (jobs[0..submitted]) |*job| core.join(job);

    result.int("depth", depth);
    result.int("n", submitted);
    result.int("parked", @intFromBool(parked));
    result.int("reserve_kib", if (core.engine == .coro) core.stack_reserve / 1024 else core.thread_stack / 1024);
    result.int("stack_used_bytes", used);
    result.float("bytes_per_frame", @as(f64, @floatFromInt(used)) / @as(f64, @floatFromInt(@max(depth, 1))));
    result.int("stack_committed_kib", committed / 1024);
    result.float("kib_per_job", core.kib(footprint -| footprint_before) / @as(f64, @floatFromInt(@max(submitted, 1))));
    result.float("virtual_gib", core.kib(virtual -| virtual_before) / (1024.0 * 1024.0));
    result.int("answer", jobs[0].result);
    result.end();
}
