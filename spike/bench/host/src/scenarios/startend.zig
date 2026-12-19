//! Bench 8, job start and end: short jobs a second. On coroutines a job
//! takes a stack from the pool (cold the first wave, warm the second); on
//! the baseline it takes a thread of its own with the 64 MiB stack the host
//! reserves today.
//!
//!   BENCH_N   jobs in a wave (20000 for coroutines, 2000 for threads)
//!
//! The body is Roc (kind 20: format a short string and count its bytes).
const std = @import("std");
const core = @import("../core.zig");

fn wave(jobs: []core.Job) f64 {
    core.resetCounts();
    const t = core.spike_now_ns();
    var submitted: u64 = 0;
    for (jobs, 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 20, .arg = i };
        // The baseline cannot hold every thread at once: let some end.
        while (core.engine == .thread and submitted - core.finished.load(.monotonic) > 512) _ = core.usleep(50);
        if (!core.submit(job)) break;
        submitted += 1;
    }
    _ = core.waitFinished(submitted, 300_000);
    const took = core.spike_now_ns() - t;
    for (jobs[0..submitted]) |*job| core.join(job);
    return @as(f64, @floatFromInt(submitted)) / (@as(f64, @floatFromInt(took)) / 1e9);
}

pub fn run() void {
    const thread_engine = core.envIs("BENCH_ENGINE", "thread");
    const n = core.envNumber("BENCH_N", if (thread_engine) 2000 else 20_000);
    core.init(n);
    var result = core.Result.begin("startend");
    const jobs = core.allocSlice(core.Job, n);
    const cold = wave(jobs);
    const warm = wave(jobs);
    var latency = core.Samples.init(n);
    for (jobs) |*job| latency.add(job.finish_ns -| job.start_ns);
    latency.sort();
    result.int("n", n);
    result.float("cold_jobs_per_s", cold);
    result.float("warm_jobs_per_s", warm);
    result.float("job_body_p50_us", @as(f64, @floatFromInt(latency.at(50))) / 1e3);
    result.end();
}
