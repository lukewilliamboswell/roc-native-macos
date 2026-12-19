//! Bench 4, park and resume cost: the round trip of one suspend and one
//! resume (a job that yields), and ping-pong between two jobs, each waking
//! the other and waiting.
//!
//!   BENCH_ROUNDS   yields, and swaps of each partner (1000000 and 200000;
//!                  a tenth for threads)
//!
//! Both bodies are Roc (kinds 5 and 16).
const std = @import("std");
const core = @import("../core.zig");

pub fn run() void {
    const thread_engine = core.envIs("BENCH_ENGINE", "thread");
    const yields = core.envNumber("BENCH_ROUNDS", if (thread_engine) 100_000 else 1_000_000);
    const swaps = @max(yields / 5, 2);
    core.init(4);
    var result = core.Result.begin("park");
    const jobs = core.allocSlice(core.Job, 4);

    core.resetCounts();
    jobs[0] = .{ .index = 0, .kind = 5, .arg = yields };
    _ = core.submit(&jobs[0]);
    _ = core.waitFinished(1, 600_000);
    core.join(&jobs[0]);
    const yield_ns = jobs[0].finish_ns - jobs[0].start_ns;
    const yield_moves = jobs[0].migrations;

    // Ping-pong: the first opens the second's gate and waits at its own.
    // The second starts at its gate, so the two alternate strictly.
    core.resetCounts();
    jobs[1] = .{ .index = 1, .kind = 16, .arg = swaps, .partner = &jobs[2] };
    jobs[2] = .{ .index = 2, .kind = 23, .arg = swaps - 1, .partner = &jobs[1] };
    _ = core.submit(&jobs[2]);
    _ = core.waitParked(1, 10_000);
    _ = core.submit(&jobs[1]);
    while (jobs[2].finish_ns == 0) _ = core.usleep(200);
    // The second is done: the first's last wait is the harness's to end.
    while (jobs[1].finish_ns == 0) {
        if (jobs[1].running_on.load(.acquire) == 0) jobs[1].own.open();
        _ = core.usleep(200);
    }
    core.join(&jobs[1]);
    core.join(&jobs[2]);
    const swap_ns = jobs[2].finish_ns - jobs[1].start_ns;

    result.int("yields", yields);
    result.float("yield_round_trip_ns", @as(f64, @floatFromInt(yield_ns)) / @as(f64, @floatFromInt(yields)));
    result.int("yield_moved_thread", yield_moves);
    result.int("swaps", swaps);
    result.float("swap_ns", @as(f64, @floatFromInt(swap_ns)) / @as(f64, @floatFromInt(2 * swaps)));
    result.float("swaps_per_s", @as(f64, @floatFromInt(2 * swaps)) / (@as(f64, @floatFromInt(swap_ns)) / 1e9));
    result.int("swap_moved_thread", jobs[1].migrations + jobs[2].migrations);
    core.preemptKeys(&result);
    result.end();
}
