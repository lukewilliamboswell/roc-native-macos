//! Bench 10, streaming and backpressure. A job sends updates faster than
//! the page takes them; the page's queue is bounded, so the job parks when
//! the page is behind. The harness's thread plays the page: it takes up to
//! BENCH_TAKE updates every millisecond.
//!
//!   BENCH_UPDATES   updates each job sends (200000)
//!   BENCH_JOBS      jobs sending at once (4)
//!   BENCH_QUEUE     the queue's bound (64)
//!   BENCH_TAKE      updates the page takes each millisecond (500)
//!
//! The body is Roc (kind 22).
const std = @import("std");
const core = @import("../core.zig");

pub fn run() void {
    const updates = core.envNumber("BENCH_UPDATES", 200_000);
    const senders = core.envNumber("BENCH_JOBS", 4);
    const take = core.envNumber("BENCH_TAKE", 500);
    core.init(senders);
    var result = core.Result.begin("stream");
    const jobs = core.allocSlice(core.Job, senders);
    _ = core.usleep(50_000);
    const footprint_before = core.spike_footprint();
    const t = core.spike_now_ns();
    for (jobs, 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = 22, .arg = updates };
        _ = core.submit(job);
    }
    var taken: u64 = 0;
    var footprint_peak: u64 = footprint_before;
    var due = t;
    while (core.finished.load(.monotonic) < senders or core.queue_len.load(.acquire) > 0) {
        due += 1_000_000;
        core.spike_sleep_until_ns(due);
        const len = core.queue_len.load(.acquire);
        const now_taken = @min(len, take);
        if (now_taken > 0) {
            _ = core.queue_len.fetchSub(now_taken, .acq_rel);
            taken += now_taken;
            core.queue_space.open();
        }
        if (taken % 4096 < take) footprint_peak = @max(footprint_peak, core.spike_footprint());
    }
    const took = core.spike_now_ns() - t;
    var parks: u64 = 0;
    for (jobs) |*job| {
        core.join(job);
        parks += job.parks;
    }
    result.int("senders", senders);
    result.int("updates", updates * senders);
    result.int("taken", taken);
    result.float("updates_per_s", @as(f64, @floatFromInt(taken)) / (@as(f64, @floatFromInt(took)) / 1e9));
    result.int("queue_bound", core.queue_cap);
    result.int("queue_deepest", core.queue_max_seen.load(.monotonic));
    result.int("sender_parks", parks);
    result.float("footprint_growth_kib", core.kib(footprint_peak -| footprint_before));
    result.end();
}
