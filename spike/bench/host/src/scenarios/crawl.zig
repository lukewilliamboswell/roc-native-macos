//! Bench 1, waiting at scale (the crawl). N jobs each allocate a few hundred
//! KiB, free it and wait. Phases: ramp, hold, herd (all wake at once), then
//! cancel-all of a second batch.
//!
//!   BENCH_N        waiting jobs (1000)
//!   BENCH_WAIT     sleep: a timer; socket: a loopback connection that
//!                  receives a line at the herd
//!   BENCH_ENGINE   coro, or thread: the baseline, a waiter that blocks its
//!                  thread (`block` in run.sh)
//!   BENCH_HOLD_MS  how long they wait before the herd (2000)
//!   BENCH_NOFILE   the open-file limit to ask for (0: leave it as it is)
//!
//! The job body is Roc (jobs/main.roc, kinds 12 and 14).
const std = @import("std");
const core = @import("../core.zig");

/// One listener takes the whole ramp, and its backlog is short
/// (kern.ipc.somaxconn, 128): keep no more than 64 connections ahead of it.
fn pace(submitted: u64) void {
    const until = core.spike_now_ns() + 2_000_000_000;
    while (core.Server.count.load(.monotonic) + core.finished.load(.monotonic) + 64 < submitted and core.spike_now_ns() < until) _ = core.usleep(50);
}

pub fn run() void {
    const n = core.envNumber("BENCH_N", 1000);
    const hold = core.envNumber("BENCH_HOLD_MS", 2000);
    const socket = core.envIs("BENCH_WAIT", "socket");
    const want_files = core.envNumber("BENCH_NOFILE", 0);
    const files_before_raise = core.spike_nofile(0);
    const files = if (want_files > 0) core.spike_nofile(want_files) else files_before_raise;
    core.init(n);

    var result = core.Result.begin("crawl");
    result.text("wait", if (socket) "socket" else "sleep");
    result.int("n", n);

    if (socket) {
        core.Server.start(2 * n, false);
    }

    const jobs = core.allocSlice(core.Job, n);
    const open_before = core.spike_open_files();
    _ = core.usleep(50_000);
    const footprint_before = core.spike_footprint();
    const virtual_before = core.spike_virtual();
    core.Heartbeat.reset();

    // Ramp.
    const t0 = core.spike_now_ns();
    core.herd_at_ns = t0 + hold * 1_000_000;
    var submitted: u64 = 0;
    for (jobs, 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = if (socket) 14 else 12, .arg = core.herd_sleep };
        if (!core.submit(job)) break;
        submitted += 1;
        if (socket) pace(submitted);
    }
    const all_parked = core.waitParked(submitted, 60_000);
    var ramp_ns = core.spike_now_ns() - t0;
    if (socket) {
        // A socket job parks twice: in its connect, then in its read. It is
        // waiting once the server has accepted it.
        const until = core.spike_now_ns() + 60_000_000_000;
        while (core.Server.count.load(.monotonic) + core.finished.load(.monotonic) < submitted and core.spike_now_ns() < until) _ = core.usleep(500);
        _ = core.usleep(20_000);
        ramp_ns = core.spike_now_ns() - t0;
    }
    const waiting = core.parked.load(.monotonic);

    // Hold.
    const footprint_held = core.spike_footprint();
    const virtual_held = core.spike_virtual();
    var stack_used: u64 = 0;
    var stack_committed: u64 = 0;
    for (jobs[0..submitted]) |*job| {
        stack_used = @max(stack_used, job.stack_used);
        stack_committed = @max(stack_committed, job.stack_committed);
    }

    // Herd.
    var fire = core.herd_at_ns;
    if (socket) {
        core.spike_sleep_until_ns(core.herd_at_ns);
        fire = core.spike_now_ns();
        core.Server.sendAll("go\n");
    }
    const herd_done = core.waitFinished(submitted, 120_000);
    var latency = core.Samples.init(submitted);
    var done: u64 = 0;
    var faulted: u64 = 0;
    var moved: u64 = 0;
    for (jobs[0..submitted]) |*job| {
        if (job.outcome == .done) {
            done += 1;
            latency.add(job.woke_ns -| fire);
        }
        if (job.outcome == .faulted) faulted += 1;
        if (job.migrations > 0) moved += 1;
    }
    latency.sort();
    if (herd_done) for (jobs[0..submitted]) |*job| core.join(job);
    if (socket) core.Server.closeAll();
    const tick = core.Heartbeat.stats();

    // A second batch, cancelled while it waits.
    var cancel_all_ns: u64 = 0;
    var cancel_call_ns: u64 = 0;
    var stopped: u64 = 0;
    if (herd_done and core.envNumber("BENCH_CANCEL", 1) != 0) {
        core.resetCounts();
        core.herd_at_ns = core.spike_now_ns() + 600_000_000_000;
        var second: u64 = 0;
        for (jobs[0..submitted], 0..) |*job, i| {
            job.* = .{ .index = @intCast(i), .kind = if (socket) 14 else 12, .arg = core.herd_sleep };
            if (!core.submit(job)) break;
            second += 1;
            if (socket) pace(second);
        }
        _ = core.waitParked(second, 60_000);
        if (socket) {
            const until = core.spike_now_ns() + 60_000_000_000;
            while (core.Server.count.load(.monotonic) + core.finished.load(.monotonic) < second and core.spike_now_ns() < until) _ = core.usleep(500);
            _ = core.usleep(20_000);
        }
        const t_cancel = core.spike_now_ns();
        for (jobs[0..second]) |*job| core.stop(job);
        cancel_call_ns = core.spike_now_ns() - t_cancel;
        if (core.waitFinished(second, 120_000)) {
            var last: u64 = t_cancel;
            for (jobs[0..second]) |*job| {
                core.join(job);
                last = @max(last, job.finish_ns);
                if (job.outcome == .stopped) stopped += 1;
            }
            cancel_all_ns = last - t_cancel;
        }
        if (socket) core.Server.closeAll();
    }
    _ = core.usleep(100_000);

    var limit_name: [64]u8 = undefined;
    const limit: []const u8 = if (submitted < n)
        (if (core.engine == .thread) "threads" else "spawn")
    else if (faulted > 0)
        (if (core.last_connect_error.load(.monotonic) < 0) "connect" else if (std.mem.eql(u8, core.connectError(&limit_name), "ProcessFdQuotaExceeded")) "open_files" else if (std.mem.eql(u8, core.connectError(&limit_name), "AddressUnavailable")) "ephemeral_ports" else "connect")
    else if (!all_parked or !herd_done)
        "timeout"
    else
        "none";
    result.int("submitted", submitted);
    result.int("refused", n - submitted + faulted);
    result.int("waiting", waiting);
    result.text("limit", limit);
    result.float("ramp_ms", core.toMs(ramp_ns));
    result.float("kib_per_waiter", core.kib(footprint_held -| footprint_before) / @as(f64, @floatFromInt(@max(waiting, 1))));
    result.float("footprint_mib", core.kib(footprint_held) / 1024.0);
    result.float("virtual_gib", core.kib(virtual_held -| virtual_before) / (1024.0 * 1024.0));
    result.int("stack_used_bytes", stack_used);
    result.int("stack_committed_kib", stack_committed / 1024);
    result.float("herd_p50_ms", core.toMs(latency.at(50)));
    result.float("herd_p95_ms", core.toMs(latency.at(95)));
    result.float("herd_all_ms", core.toMs(latency.max()));
    result.int("woke", done);
    result.int("moved_thread", moved);
    result.float("cancel_call_ms", core.toMs(cancel_call_ns));
    result.float("cancel_all_ms", core.toMs(cancel_all_ns));
    result.int("stopped", stopped);
    result.int("nofile_was", files_before_raise);
    result.int("nofile", files);
    result.int("connect_failures", core.connect_failures.load(.monotonic));
    var name: [64]u8 = undefined;
    result.text("connect_error", core.connectError(&name));
    result.int("fds_left", core.spike_open_files() -| open_before);
    result.float("footprint_end_mib", core.kib(core.spike_footprint()) / 1024.0);
    result.int("herd_tick_p95_us", tick[1]);
    result.int("herd_tick_worst_us", tick[2]);
    result.end();
}
