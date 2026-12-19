//! Bench 7, stop. How long from asking a job to stop to its being gone:
//! a parked job (which holds four timers and a list), a running job that
//! allocates, and a job that never yields, which only a signal reaches.
//! Then the hard order: another thread releases a parked job's handles
//! while its wait is in flight, and only then stops it. Afterwards memory,
//! open descriptors and live resources are back where they began.
//!
//!   BENCH_N      parked jobs (10000 for coroutines, 1000 for threads)
//!   BENCH_BUSY   running jobs in the two running phases (cores - 1)
//!
//! Every body is Roc (kinds 10, 21 and 9).
const std = @import("std");
const core = @import("../core.zig");

fn stopAll(jobs: []core.Job, signal: bool, out: *core.Samples) u64 {
    const t = core.spike_now_ns();
    for (jobs) |*job| {
        job.fire_ns = core.spike_now_ns();
        core.stop(job);
    }
    var rounds: u64 = 0;
    while (core.finished.load(.monotonic) < jobs.len and rounds < 100_000) : (rounds += 1) {
        if (signal) for (jobs) |*job| {
            _ = core.signalStop(job);
        };
        _ = core.usleep(200);
    }
    var last: u64 = t;
    for (jobs) |*job| {
        if (job.finish_ns == 0) continue;
        core.join(job);
        out.add(job.finish_ns -| job.fire_ns);
        last = @max(last, job.finish_ns);
    }
    out.sort();
    return last - t;
}

fn us(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e3;
}

pub fn run() void {
    const cores = core.spike_cores();
    const thread_engine = core.envIs("BENCH_ENGINE", "thread");
    const n = core.envNumber("BENCH_N", if (thread_engine) 1000 else 10_000);
    const busy = core.envNumber("BENCH_BUSY", cores - 1);
    core.init(n + busy);
    var result = core.Result.begin("stop");
    result.int("n", n);
    result.int("busy", busy);
    const jobs = core.allocSlice(core.Job, n + busy);
    _ = core.usleep(50_000);
    const footprint_before = core.spike_footprint();
    const open_before = core.spike_open_files();

    // Parked.
    core.resetCounts();
    for (jobs[0..n], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 10, .arg = 600_000 };
        _ = core.submit(job);
    }
    _ = core.waitParked(n, 60_000);
    const held = core.live_resources.load(.monotonic);
    if (core.envNumber("BENCH_DEBUG", 0) != 0) core.say("parked {} finished {} first outcome {s} result {} parks {}", .{ core.parked.load(.monotonic), core.finished.load(.monotonic), @tagName(jobs[0].outcome), jobs[0].result, jobs[0].parks });
    var parked = core.Samples.init(n);
    const parked_all = stopAll(jobs[0..n], false, &parked);
    const after_parked = core.live_resources.load(.monotonic);

    // Running, allocating: the stop is seen at the next allocation.
    core.resetCounts();
    for (jobs[0..busy], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 21, .arg = i };
        _ = core.submit(job);
    }
    _ = core.usleep(100_000);
    var running = core.Samples.init(busy);
    _ = stopAll(jobs[0..busy], false, &running);

    // Never yielding: only the signal reaches it.
    core.resetCounts();
    for (jobs[0..busy], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 9, .arg = std.math.maxInt(u64) };
        _ = core.submit(job);
    }
    _ = core.usleep(100_000);
    var spinning = core.Samples.init(busy);
    _ = stopAll(jobs[0..busy], true, &spinning);
    const unwinds = core.signal_unwinds.load(.monotonic);
    // The threads that took the signal still run jobs.
    core.resetCounts();
    for (jobs[0..busy], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 20, .arg = i };
        _ = core.submit(job);
    }
    const after_signal_ok = core.waitFinished(busy, 10_000);
    if (after_signal_ok) for (jobs[0..busy]) |*job| core.join(job);

    // Released from outside while parked, then stopped.
    core.resetCounts();
    const outside = @min(n, 1000);
    for (jobs[0..outside], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 10, .arg = 600_000 };
        _ = core.submit(job);
    }
    _ = core.waitParked(outside, 60_000);
    const while_before = core.released_while_parked.load(.monotonic);
    for (jobs[0..outside]) |*job| _ = core.retireAll(job);
    const live_between = core.live_resources.load(.monotonic);
    var outside_times = core.Samples.init(outside);
    _ = stopAll(jobs[0..outside], false, &outside_times);
    const while_parked = core.released_while_parked.load(.monotonic) - while_before;

    _ = core.usleep(200_000);
    result.int("handles_held", @intCast(held));
    result.int("live_after_parked_stop", @intCast(after_parked));
    result.float("parked_p50_us", us(parked.at(50)));
    result.float("parked_p95_us", us(parked.at(95)));
    result.float("parked_all_ms", core.toMs(parked_all));
    result.float("allocating_p50_us", us(running.at(50)));
    result.float("allocating_worst_us", us(running.max()));
    result.float("spinning_p50_us", us(spinning.at(50)));
    result.float("spinning_worst_us", us(spinning.max()));
    result.int("spinning_stopped", spinning.len);
    result.int("signal_unwinds", unwinds);
    result.int("jobs_after_signal_ok", @intFromBool(after_signal_ok));
    result.int("outside_released_while_parked", while_parked);
    result.int("outside_live_before_stop", @intCast(live_between));
    result.float("outside_all_ms", core.toMs(outside_times.max()));
    result.float("footprint_delta_mib", (core.kib(core.spike_footprint()) - core.kib(footprint_before)) / 1024.0);
    result.int("fds_left", core.spike_open_files() -| open_before);
    result.end();
}
