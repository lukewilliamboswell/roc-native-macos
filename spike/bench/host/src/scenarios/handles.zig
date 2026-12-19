//! Bench 6, typed-heap churn. Handles minted and dropped at rate; the time
//! from Roc's last drop to the host resource being closed; drops that run
//! on another thread than the mint; a token used after its slot was reused
//! (generations); a token whose box was dropped before the call that takes
//! it; and a job past its table's capacity. Live resources must end at 0.
//!
//!   BENCH_JOBS     jobs minting at once (the executor count)
//!   BENCH_ROUNDS   handles each mints and drops (200000)
//!   BENCH_N        jobs in each of the ordering phases (2000)
//!
//! Every body is Roc (kinds 18, 1, 14, 4, 3, 26 and 19).
const std = @import("std");
const core = @import("../core.zig");

fn phase(jobs: []core.Job, n: u64, kind: u64, arg: u64) u64 {
    core.resetCounts();
    const t = core.spike_now_ns();
    var submitted: u64 = 0;
    for (jobs[0..n], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = kind, .arg = arg };
        if (!core.submit(job)) break;
        submitted += 1;
    }
    _ = core.waitFinished(submitted, 300_000);
    for (jobs[0..submitted]) |*job| core.join(job);
    return core.spike_now_ns() - t;
}

fn sum(jobs: []core.Job, n: u64) u64 {
    var total: u64 = 0;
    for (jobs[0..n]) |*job| total += job.result;
    return total;
}

fn count(jobs: []core.Job, n: u64, outcome: core.Outcome) u64 {
    var total: u64 = 0;
    for (jobs[0..n]) |*job| total += @intFromBool(job.outcome == outcome);
    return total;
}

pub fn run() void {
    const cores = core.spike_cores();
    const n = core.envNumber("BENCH_N", 2000);
    const rounds = core.envNumber("BENCH_ROUNDS", 200_000);
    _ = core.spike_nofile(core.envNumber("BENCH_NOFILE", 4 * n + 512));
    core.init(n);
    const minters = @min(core.envNumber("BENCH_JOBS", if (core.engine == .coro) core.executors else cores - 1), n);
    var result = core.Result.begin("handles");
    result.int("n", n);
    const jobs = core.allocSlice(core.Job, n);
    const open_before = core.spike_open_files();

    // Mint and drop at rate.
    const churn_ns = phase(jobs, minters, 18, rounds);
    const churned = core.minted.load(.monotonic);
    const timer_close_ns = core.close_ns_sum.load(.monotonic) / @max(core.close_count.load(.monotonic), 1);
    const timer_close_max = core.close_ns_max.load(.monotonic);

    // A handle held across a wait, so the drop is after a resume.
    const other_before = core.released_other_thread.load(.monotonic);
    _ = phase(jobs, n, 1, 5);
    const held_other = core.released_other_thread.load(.monotonic) - other_before;
    const held_ok = n - sum(jobs, n);

    // Sockets: the drop closes a descriptor.
    core.Server.start(16, true);
    core.close_ns_sum.store(0, .release);
    core.close_ns_max.store(0, .release);
    core.close_count.store(0, .release);
    _ = phase(jobs, n, 14, 0);
    const socket_ok = count(jobs, n, .done);
    const socket_close_ns = core.close_ns_sum.load(.monotonic) / @max(core.close_count.load(.monotonic), 1);
    const socket_close_max = core.close_ns_max.load(.monotonic);
    const sockets_closed = core.sockets_closed.load(.monotonic);

    // A token used after its slot was reused: each job answers 10.
    const stale_before = core.stale_refusals.load(.monotonic);
    _ = phase(jobs, n, 4, 5);
    const generation_refused = core.stale_refusals.load(.monotonic) - stale_before;
    const generation_ok = @intFromBool(sum(jobs, n) == 10 * n);

    // A box dropped before the call that takes its token: each answers 1.
    const early_before = core.stale_refusals.load(.monotonic);
    _ = phase(jobs, n, 3, 5);
    const early_refused = core.stale_refusals.load(.monotonic) - early_before;
    const early_answers = sum(jobs, n);

    // The box itself given to the host: it holds the handle for the wait.
    const await_refused_before = core.stale_refusals.load(.monotonic);
    _ = phase(jobs, n, 26, 5);
    const await_ok = n - sum(jobs, n);
    const await_refused = core.stale_refusals.load(.monotonic) - await_refused_before;

    // One handle more than a job's table holds: the job faults.
    _ = phase(jobs, @min(n, 100), 19, core.slots_per_job + 1);
    const cap_faulted = count(jobs, @min(n, 100), .faulted);
    _ = phase(jobs, @min(n, 100), 19, core.slots_per_job);
    const cap_fits = count(jobs, @min(n, 100), .done);
    _ = core.usleep(50_000);

    result.int("minters", minters);
    result.float("mint_drop_per_s", @as(f64, @floatFromInt(churned)) / (@as(f64, @floatFromInt(churn_ns)) / 1e9));
    result.int("timer_close_avg_ns", timer_close_ns);
    result.int("timer_close_worst_ns", timer_close_max);
    result.int("held_ok", held_ok);
    result.int("dropped_on_other_thread", held_other);
    result.int("socket_ok", socket_ok);
    result.int("sockets_closed", sockets_closed);
    result.float("socket_close_avg_us", @as(f64, @floatFromInt(socket_close_ns)) / 1e3);
    result.float("socket_close_worst_us", @as(f64, @floatFromInt(socket_close_max)) / 1e3);
    result.int("generation_refused", generation_refused);
    result.int("generation_ok", generation_ok);
    result.int("early_drop_refused", early_refused);
    result.int("early_drop_answers", early_answers);
    result.int("box_to_host_ok", await_ok);
    result.int("box_to_host_refused", await_refused);
    result.int("cap", core.slots_per_job);
    result.int("past_cap_faulted", cap_faulted);
    result.int("at_cap_done", cap_fits);
    result.int("minted", core.minted.load(.monotonic));
    result.int("released", core.released.load(.monotonic));
    result.int("fds_left", core.spike_open_files() -| (open_before + 1));
    result.end();
}
