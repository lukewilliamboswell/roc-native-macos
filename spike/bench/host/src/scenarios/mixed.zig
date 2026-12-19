//! Bench 12, mixed. Thousands of waiters that keep waking, CPU jobs that
//! fill the pool, short jobs arriving every millisecond, and the heartbeat,
//! all at once, for long enough to show a leak or a stall.
//!
//!   BENCH_SECONDS   how long (20)
//!   BENCH_N         waiters, each sleeping 50 ms again and again (5000;
//!                   2000 for threads)
//!   BENCH_BUSY      CPU jobs kept running (cores - 1), each BENCH_SPIN_MS
//!                   (20) of computing that never yields
//!
//! Every body is Roc (kinds 24, 9 and 20).
const std = @import("std");
const core = @import("../core.zig");

pub fn run() void {
    const cores = core.spike_cores();
    const thread_engine = core.envIs("BENCH_ENGINE", "thread");
    const seconds = core.envNumber("BENCH_SECONDS", 20);
    const waiters = core.envNumber("BENCH_N", if (thread_engine) 2000 else 5000);
    const busy = core.envNumber("BENCH_BUSY", cores - 1);
    const spin_ms = core.envNumber("BENCH_SPIN_MS", 20);
    const ring = 256;
    core.init(waiters + busy + ring);
    var result = core.Result.begin("mixed");
    const jobs = core.allocSlice(core.Job, waiters + busy + ring);

    // How many steps a CPU job needs for `spin_ms`.
    jobs[0] = .{ .index = 0, .kind = 9, .arg = 20_000_000 };
    _ = core.submit(&jobs[0]);
    _ = core.waitFinished(1, 60_000);
    core.join(&jobs[0]);
    const steps = 20_000_000 * spin_ms * 1_000_000 / @max(jobs[0].finish_ns - jobs[0].start_ns, 1);
    core.resetCounts();

    var submitted: u64 = 0;
    for (jobs[0..waiters], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 24, .arg = 50 };
        if (!core.submit(job)) break;
        submitted += 1;
    }
    _ = core.waitParked(submitted, 60_000);
    const busy_live = core.allocSlice(bool, busy);
    for (0..busy) |i| {
        const job = &jobs[waiters + i];
        job.* = .{ .index = @intCast(waiters + i), .kind = 9, .arg = steps };
        busy_live[i] = core.submit(job);
    }
    _ = core.usleep(200_000);
    core.Heartbeat.reset();

    const t = core.spike_now_ns();
    const end_at = t + seconds * 1_000_000_000;
    var footprint_early: u64 = 0;
    var cpu_done: u64 = 0;
    var short_sent: u64 = 0;
    var short_latency = core.Samples.init(seconds * 1100);
    const in_ring = core.allocSlice(bool, ring);
    var due = t;
    while (core.spike_now_ns() < end_at) {
        due += 1_000_000;
        core.spike_sleep_until_ns(due);
        const now = core.spike_now_ns();
        if (footprint_early == 0 and now - t > (end_at - t) / 4) footprint_early = core.spike_footprint();
        // A finished CPU job is replaced.
        for (0..busy) |i| {
            const job = &jobs[waiters + i];
            if (!busy_live[i] or job.finish_ns == 0) continue;
            core.join(job);
            cpu_done += 1;
            job.* = .{ .index = @intCast(waiters + i), .kind = 9, .arg = steps };
            busy_live[i] = core.submit(job);
        }
        // The finished short jobs are collected, and one more arrives.
        for (0..ring) |k| {
            const job = &jobs[waiters + busy + k];
            if (in_ring[k] and job.finish_ns != 0) {
                core.join(job);
                short_latency.add(job.finish_ns -| job.fire_ns);
                in_ring[k] = false;
            }
        }
        for (0..ring) |k| {
            if (in_ring[k]) continue;
            const job = &jobs[waiters + busy + k];
            job.* = .{ .index = @intCast(waiters + busy + k), .kind = 20, .arg = short_sent };
            job.fire_ns = core.spike_now_ns();
            if (core.submit(job)) {
                in_ring[k] = true;
                short_sent += 1;
            }
            break;
        }
    }
    const footprint_late = core.spike_footprint();
    const tick = core.Heartbeat.stats();
    var short_waiting: u64 = 0;
    for (0..ring) |k| short_waiting += @intFromBool(in_ring[k] and jobs[waiters + busy + k].finish_ns == 0);

    // The end: stop everything, and wait for it to be gone.
    var late: u64 = 0;
    var wakes: u64 = 0;
    for (jobs[0..submitted]) |*job| {
        late = @max(late, job.late_ns);
        wakes += job.parks;
        core.stop(job);
    }
    for (0..busy) |i| {
        if (busy_live[i]) core.stop(&jobs[waiters + i]);
    }
    var rounds: u64 = 0;
    while (rounds < 50_000) : (rounds += 1) {
        var left: u64 = 0;
        for (jobs[0..submitted]) |*job| left += @intFromBool(job.finish_ns == 0);
        for (0..busy) |i| {
            if (!busy_live[i]) continue;
            left += @intFromBool(jobs[waiters + i].finish_ns == 0);
            _ = core.signalStop(&jobs[waiters + i]);
        }
        for (0..ring) |k| left += @intFromBool(in_ring[k] and jobs[waiters + busy + k].finish_ns == 0);
        if (left == 0) break;
        _ = core.usleep(500);
    }
    short_latency.sort();

    result.int("seconds", seconds);
    result.int("waiters", submitted);
    result.int("busy", busy);
    result.int("spin_ms", spin_ms);
    result.int("waiter_wakes", wakes);
    result.float("waiter_worst_late_ms", core.toMs(late));
    result.int("cpu_jobs_done", cpu_done);
    result.int("short_jobs", short_sent);
    result.int("short_unfinished", short_waiting);
    result.float("short_p50_us", @as(f64, @floatFromInt(short_latency.at(50))) / 1e3);
    result.float("short_p95_us", @as(f64, @floatFromInt(short_latency.at(95))) / 1e3);
    result.float("short_worst_ms", core.toMs(short_latency.max()));
    result.float("footprint_quarter_mib", core.kib(footprint_early) / 1024.0);
    result.float("footprint_end_mib", core.kib(footprint_late) / 1024.0);
    result.float("footprint_growth_mib", (core.kib(footprint_late) - core.kib(footprint_early)) / 1024.0);
    result.int("mixed_tick_p95_us", tick[1]);
    result.int("mixed_tick_worst_us", tick[2]);
    core.preemptKeys(&result);
    result.end();
}
