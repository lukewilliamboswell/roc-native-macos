//! Bench 2, wake latency under load: how long from the harness opening a
//! job's gate to the job running again. Single wakes on an idle pool, then
//! beside spinning CPU jobs, then one probe during a herd.
//!
//!   BENCH_WAKES     wakes measured in each phase (200)
//!   BENCH_SPINNERS  spinning jobs beside the probe (cores - 1)
//!   BENCH_N         the herd's size (10000 for coroutines, 1000 for threads)
//!   BENCH_SPIN_MS   how long a spinner computes before it yields once
//!                   (0: it never yields, and only a stop ends it)
//!
//! The probe and the herd are Roc (kinds 15 and 13); a spinner is Roc
//! (kind 9, or kind 5 when BENCH_SPIN_MS makes it yield).
const std = @import("std");
const core = @import("../core.zig");

fn measure(probe: *core.Job, wakes: u64, samples: *core.Samples, starved_after_ms: u64) u64 {
    var starved: u64 = 0;
    var i: u64 = 0;
    while (i < wakes) : (i += 1) {
        // The probe is parked at its gate again.
        const parks = probe.parks;
        _ = parks;
        var waited: u64 = 0;
        while (probe.running_on.load(.acquire) != 0 and waited < 5_000_000) : (waited += 100) _ = core.usleep(100);
        _ = core.usleep(500);
        const before = probe.woke_ns;
        probe.fire_ns = core.spike_now_ns();
        core.trace(.wake, probe.index, .gate, 0);
        probe.own.open();
        const until = probe.fire_ns + starved_after_ms * 1_000_000;
        while (probe.woke_ns == before and core.spike_now_ns() < until) _ = core.usleep(20);
        if (probe.woke_ns == before) {
            // Nothing ran it in time: it is starved behind the spinners.
            starved += 1;
            while (probe.woke_ns == before) _ = core.usleep(1000);
        }
        samples.add(probe.woke_ns - probe.fire_ns);
    }
    return starved;
}

pub fn run() void {
    const cores = core.spike_cores();
    const wakes = core.envNumber("BENCH_WAKES", 200);
    const spinners = core.envNumber("BENCH_SPINNERS", cores - 1);
    const thread_engine = core.envIs("BENCH_ENGINE", "thread");
    const herd = core.envNumber("BENCH_N", if (thread_engine) 1000 else 10000);
    core.init(herd + spinners + 80);
    var result = core.Result.begin("wake");
    result.int("wakes", wakes);
    result.int("spinners", spinners);
    result.int("herd", herd);

    const jobs = core.allocSlice(core.Job, herd + spinners + 80);

    // Idle pool: one probe, woken `wakes` times.
    var idle = core.Samples.init(wakes);
    const probe = &jobs[0];
    probe.* = .{ .index = 0, .kind = 15, .arg = wakes };
    _ = core.submit(probe);
    _ = core.waitParked(1, 10_000);
    _ = measure(probe, wakes, &idle, 5_000);
    core.join(probe);
    idle.sort();

    // Beside spinning CPU jobs. The probes park first, one for each
    // executor, so that every executor has a waiter of its own when the
    // spinners arrive: a waiter that can only resume where it parked waits
    // for that executor's spinner.
    core.resetCounts();
    const probes = @max(core.envNumber("BENCH_PROBES", if (core.engine == .coro) core.executors else cores - 1), 1);
    const rounds_each = @max(wakes / probes, 1);
    const first_probe = 1 + spinners;
    for (0..probes) |i| {
        const job = &jobs[first_probe + i];
        job.* = .{ .index = @intCast(first_probe + i), .kind = 15, .arg = rounds_each };
        _ = core.submit(job);
    }
    _ = core.waitParked(probes, 10_000);
    for (0..spinners) |i| {
        const job = &jobs[1 + i];
        job.* = .{ .index = @intCast(1 + i), .kind = 9, .arg = std.math.maxInt(u64) };
        _ = core.submit(job);
    }
    _ = core.usleep(100_000);
    const spinning = core.started.load(.monotonic) -| probes;
    core.Heartbeat.reset();
    var loaded = core.Samples.init(rounds_each * probes);
    var starved: u64 = 0;
    var starved_probes: u64 = 0;
    const live = core.allocSlice(bool, probes);
    @memset(live, true);
    for (0..rounds_each) |_| {
        _ = core.usleep(1000);
        for (0..probes) |i| {
            if (!live[i]) continue;
            const job = &jobs[first_probe + i];
            const before = job.woke_ns;
            job.fire_ns = core.spike_now_ns();
            core.trace(.wake, job.index, .gate, 0);
            job.own.open();
            const until = job.fire_ns + 500_000_000;
            while (job.woke_ns == before and core.spike_now_ns() < until) _ = core.usleep(20);
            if (job.woke_ns == before) {
                // Nothing ran it in half a second: it is starved behind a spinner.
                starved += rounds_each;
                starved_probes += 1;
                live[i] = false;
            } else {
                loaded.add(job.woke_ns - job.fire_ns);
            }
        }
    }
    loaded.sort();
    const tick_loaded = core.Heartbeat.stats();
    // Stop the spinners: they never yield, so only the signal reaches them.
    const t_stop = core.spike_now_ns();
    for (0..spinners) |i| core.stop(&jobs[1 + i]);
    var rounds: u64 = 0;
    while (rounds < 20_000) : (rounds += 1) {
        var left: u64 = 0;
        for (0..spinners) |i| {
            if (jobs[1 + i].finish_ns == 0) left += 1;
            _ = core.signalStop(&jobs[1 + i]);
        }
        if (left == 0) break;
        _ = core.usleep(500);
    }
    const spinners_stopped_ns = core.spike_now_ns() - t_stop;
    // The starved probes can run now: let every probe finish its rounds.
    while (core.finished.load(.monotonic) < probes + spinners) {
        for (0..probes) |i| {
            const job = &jobs[first_probe + i];
            if (job.finish_ns == 0 and job.running_on.load(.acquire) == 0) {
                core.trace(.wake, job.index, .gate, 0);
                job.own.open();
            }
        }
        _ = core.usleep(300);
    }
    for (0..spinners + probes) |i| core.join(&jobs[1 + i]);

    // During a herd: `herd` jobs at one gate, the probe at its own, both
    // opened together.
    core.resetCounts();
    var shared: core.Gate = .{};
    shared.init();
    const base = 1 + spinners + probes;
    var submitted: u64 = 0;
    for (0..herd) |i| {
        const job = &jobs[base + i];
        job.* = .{ .index = @intCast(base + i), .kind = 13, .gate = &shared };
        if (!core.submit(job)) break;
        submitted += 1;
    }
    const third = &jobs[base + herd];
    third.* = .{ .index = @intCast(base + herd), .kind = 15, .arg = 1 };
    _ = core.submit(third);
    _ = core.waitParked(submitted + 1, 60_000);
    _ = core.usleep(20_000);
    // For the model: the shared gate is a wake of each job of the herd.
    if (core.tracing) {
        for (0..submitted) |i| core.trace(.wake, jobs[base + i].index, .gate, 0);
        core.trace(.wake, third.index, .gate, 0);
    }
    const fire = core.spike_now_ns();
    third.fire_ns = fire;
    shared.open();
    third.own.open();
    _ = core.waitFinished(submitted + 1, 60_000);
    var herd_latency = core.Samples.init(submitted);
    for (0..submitted) |i| herd_latency.add(jobs[base + i].woke_ns -| fire);
    herd_latency.sort();
    for (0..submitted) |i| core.join(&jobs[base + i]);
    core.join(third);

    result.float("idle_p50_us", @as(f64, @floatFromInt(idle.at(50))) / 1e3);
    result.float("idle_p95_us", @as(f64, @floatFromInt(idle.at(95))) / 1e3);
    result.float("loaded_p50_us", @as(f64, @floatFromInt(loaded.at(50))) / 1e3);
    result.float("loaded_p95_us", @as(f64, @floatFromInt(loaded.at(95))) / 1e3);
    result.float("loaded_worst_us", @as(f64, @floatFromInt(loaded.max())) / 1e3);
    result.int("probes", probes);
    result.int("spinning", spinning);
    result.int("starved_probes", starved_probes);
    result.int("starved_wakes", starved);
    result.float("spinners_stopped_ms", core.toMs(spinners_stopped_ns));
    result.int("signal_unwinds", core.signal_unwinds.load(.monotonic));
    result.int("loaded_tick_p95_us", tick_loaded[1]);
    result.int("loaded_tick_worst_us", tick_loaded[2]);
    result.float("herd_probe_us", @as(f64, @floatFromInt(third.woke_ns -| fire)) / 1e3);
    result.float("herd_p95_ms", core.toMs(herd_latency.at(95)));
    result.float("herd_all_ms", core.toMs(herd_latency.max()));
    result.int("herd_size", submitted);
    core.preemptKeys(&result);
    result.end();
}
