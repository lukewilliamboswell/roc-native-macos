//! Preemption (spike/REPORT.md, "Preemption"). A job that computes without
//! calling the host is made to give up its thread at the end of a slice,
//! and later resumes and finishes with the right answer. The hard cases,
//! then what it costs.
//!
//!   BENCH_SLICE_MS   the slice the throughput phase runs at (required for
//!                    coroutines; the thread baseline has no preemption)
//!   BENCH_STORM_US   the slice of the correctness phases (50)
//!   BENCH_WORK_MS    how long each job of a phase computes (2000)
//!   BENCH_JOBS       jobs in each correctness phase (executors + 2)
//!   BENCH_COST_JOBS  spinning jobs in the cost phase (1; 2 with one
//!                    executor makes every preemption a switch to the other)
//!   BENCH_CASE=edge  only: one signal with the stack pointer BENCH_GAP
//!                    bytes above the stack's lowest committed byte, or
//!                    above the mark BENCH_EDGE_KIB below the stack's top
//!   BENCH_CASE=small only numbers, canary, churn and stop: a run short
//!                    enough for its BENCH_TRACE log to be validated whole
//!
//! Phases, each against the answer the same job gives unpreempted:
//!   numbers  F64 and Dec arithmetic (Roc, kind 27)
//!   canary   every vector register, 23 general registers and the red zone
//!            (assembly, canary.S; the one body that is not Roc)
//!   churn    an allocation a step (Roc, kind 11), with a signal to every
//!            executor every tick: most land in the allocator and are refused
//!   switch   jobs that yield or sleep all the time (Roc, kinds 5 and 0),
//!            signals landing in context switches and on idle executors
//!   stop     spinning jobs holding timers and a list (Roc, kind 28),
//!            stopped while they are preempted
//!   cost     spinning jobs (Roc, kind 9): throughput at the slice, and the
//!            cost of one preemption at the storm's rate
const std = @import("std");
const core = @import("../core.zig");

const Counts = struct {
    signal: u64,
    slice: u64,
    moved: u64,
    no_job: u64,
    not_wanted: u64,
    in_host: u64,
    pc: u64,
    sent: u64,
    stopped: u64,

    fn now() Counts {
        return .{
            .signal = core.preempted_signal.load(.monotonic),
            .slice = core.preempted_slice.load(.monotonic),
            .moved = core.preempt_moved.load(.monotonic),
            .no_job = core.refused_idle.load(.monotonic),
            .not_wanted = core.refused_want.load(.monotonic),
            .in_host = core.refused_host.load(.monotonic),
            .pc = core.refused_pc.load(.monotonic),
            .sent = core.signals_sent.load(.monotonic),
            .stopped = core.stopped_preempted.load(.monotonic),
        };
    }

    fn since(self: Counts, before: Counts) Counts {
        return .{
            .signal = self.signal - before.signal,
            .slice = self.slice - before.slice,
            .moved = self.moved - before.moved,
            .no_job = self.no_job - before.no_job,
            .not_wanted = self.not_wanted - before.not_wanted,
            .in_host = self.in_host - before.in_host,
            .pc = self.pc - before.pc,
            .sent = self.sent - before.sent,
            .stopped = self.stopped - before.stopped,
        };
    }
};

/// Run `count` jobs of one kind at once and wait for them. Returns the wall
/// time from the first submit to the last finish.
fn runAll(jobs: []core.Job, count: usize, kind: u64, arg: u64) u64 {
    core.resetCounts();
    const t = core.spike_now_ns();
    for (jobs[0..count], 0..) |*job, i| {
        job.* = .{ .index = @intCast(i), .kind = kind, .arg = arg };
        _ = core.submit(job);
    }
    _ = core.waitFinished(count, 600_000);
    var last = t;
    for (jobs[0..count]) |*job| {
        core.join(job);
        last = @max(last, job.finish_ns);
    }
    return last - t;
}

fn wrong(jobs: []core.Job, count: usize, expected: u64) u64 {
    var bad: u64 = 0;
    for (jobs[0..count]) |*job| {
        if (job.outcome != .done or job.result != expected) bad += 1;
    }
    return bad;
}

fn fewestPreempts(jobs: []core.Job, count: usize) u64 {
    var fewest: u64 = std.math.maxInt(u64);
    for (jobs[0..count]) |*job| fewest = @min(fewest, @as(u64, job.preempts_signal) + job.preempts_slice);
    return fewest;
}

fn perSecond(amount: u64, ns: u64) f64 {
    return @as(f64, @floatFromInt(amount)) / (@as(f64, @floatFromInt(@max(ns, 1))) / 1e9);
}

pub fn run() void {
    const thread_engine = core.envIs("BENCH_ENGINE", "thread");
    const storm_us = core.envNumber("BENCH_STORM_US", 50);
    const work_ms = core.envNumber("BENCH_WORK_MS", 2000);
    const cost_jobs = core.envNumber("BENCH_COST_JOBS", 1);
    const max_jobs = 1300;
    core.init(max_jobs);
    const jobs = core.allocSlice(core.Job, max_jobs);
    const on = core.preempting;
    if (!thread_engine and !on) core.die("BENCH=preempt needs BENCH_SLICE_MS on coroutines", .{});
    const slice_us = core.slice_ns / 1000;
    const small = core.envIs("BENCH_CASE", "small");
    const count = @min(core.envNumber("BENCH_JOBS", if (thread_engine) core.spike_cores() + 1 else core.executors + 2), 200);
    var result = core.Result.begin("preempt");

    if (core.envIs("BENCH_CASE", "edge")) {
        // One signal with the stack pointer just above the committed edge.
        const gap = core.envNumber("BENCH_GAP", 256);
        _ = runAll(jobs, 1, 1003, gap);
        result.int("edge_gap_bytes", gap);
        result.int("edge_signal_returned", @intFromBool(jobs[0].result != 0));
        result.int("commit_kib", core.stack_commit / 1024);
        result.int("refused_pc", core.refused_pc.load(.monotonic));
        result.end();
        return;
    }

    // Unpreempted: how fast each body runs, and the answers.
    core.preempt_paused.store(true, .release);
    var t = runAll(jobs, 1, 27, 2_000_000);
    const number_steps = 2_000_000 * work_ms * 1_000_000 / @max(t, 1);
    _ = runAll(jobs, 1, 27, number_steps);
    const numbers_answer = jobs[0].result;
    t = runAll(jobs, 1, 1002, 2_000_000);
    const canary_steps = 2_000_000 * (work_ms / 2) * 1_000_000 / @max(t, 1);
    t = runAll(jobs, 1, 11, 2_000_000);
    const churn_steps = 2_000_000 * (work_ms / 2) * 1_000_000 / @max(t, 1);
    _ = runAll(jobs, 1, 11, churn_steps);
    const churn_answer = jobs[0].result;
    t = runAll(jobs, 1, 9, 50_000_000);
    const spin_steps = 50_000_000 * work_ms * 1_000_000 / @max(t, 1);
    _ = runAll(jobs, 1, 9, spin_steps);
    const spin_answer = jobs[0].result;

    result.int("jobs", count);
    result.int("work_ms", work_ms);
    result.int("storm_us", if (on) storm_us else 0);

    if (on) {
        // numbers: F64 and Dec, preempted thousands of times each.
        core.setSlice(storm_us);
        core.preempt_paused.store(false, .release);
        var before = Counts.now();
        _ = runAll(jobs, count, 27, number_steps);
        var d = Counts.now().since(before);
        result.int("numbers_wrong", wrong(jobs, count, numbers_answer));
        result.int("numbers_fewest_preempts", fewestPreempts(jobs, count));
        result.int("numbers_preempts", d.signal + d.slice);
        result.int("numbers_moved_thread", d.moved);
        result.int("numbers_refused", d.no_job + d.not_wanted + d.in_host + d.pc);

        // canary: every register and the red zone.
        before = Counts.now();
        _ = runAll(jobs, count, 1002, canary_steps);
        d = Counts.now().since(before);
        result.int("canary_wrong", wrong(jobs, count, 0));
        result.int("canary_fewest_preempts", fewestPreempts(jobs, count));
        result.int("canary_moved_thread", d.moved);

        // churn: a signal to every executor every tick, most of them landing
        // in the allocator.
        core.blind = true;
        before = Counts.now();
        _ = runAll(jobs, count, 11, churn_steps);
        d = Counts.now().since(before);
        result.int("churn_wrong", wrong(jobs, count, churn_answer));
        result.int("churn_signals", d.sent);
        result.int("churn_refused_in_host", d.in_host);
        result.int("churn_refused_pc", d.pc);
        result.int("churn_preempted_signal", d.signal);
        result.int("churn_preempted_at_alloc", d.slice);

        // switch: signals while executors switch contexts and while they are
        // idle in the event loop.
        before = Counts.now();
        core.resetCounts();
        const yielders = if (small) 0 else @min(4 * core.executors, 100);
        const sleepers: usize = if (small) 0 else 1000;
        for (jobs[0..yielders], 0..) |*job, i| {
            job.* = .{ .index = @intCast(i), .kind = 5, .arg = 300_000 };
            _ = core.submit(job);
        }
        for (jobs[yielders .. yielders + sleepers], 0..) |*job, i| {
            job.* = .{ .index = @intCast(yielders + i), .kind = 0, .arg = 20 + i % 400 };
            _ = core.submit(job);
        }
        const switch_done = core.waitFinished(yielders + sleepers, 120_000);
        var switch_bad: u64 = 0;
        for (jobs[0 .. yielders + sleepers]) |*job| {
            if (switch_done) core.join(job);
            if (job.outcome != .done) switch_bad += 1;
        }
        // Idle: nothing runs, the signals go on.
        _ = core.usleep(if (small) 20_000 else 300_000);
        d = Counts.now().since(before);
        core.blind = false;
        result.int("switch_jobs", yielders + sleepers);
        result.int("switch_wrong", switch_bad);
        result.int("switch_signals", d.sent);
        result.int("switch_refused_no_job", d.no_job);
        result.int("switch_refused_in_host", d.in_host);

        // stop: spinning jobs that hold timers and a list, stopped while
        // they are off their thread.
        before = Counts.now();
        core.resetCounts();
        const spinners = 3 * core.executors;
        for (jobs[0..spinners], 0..) |*job, i| {
            job.* = .{ .index = @intCast(i), .kind = 28, .arg = std.math.maxInt(u64) };
            _ = core.submit(job);
        }
        _ = core.usleep(300_000);
        const held = core.live_resources.load(.monotonic);
        var caught_away: u64 = 0;
        for (jobs[0..spinners]) |*job| {
            var waited: u64 = 0;
            while (!job.preempted.load(.acquire) and waited < 20_000) : (waited += 20) _ = core.usleep(20);
            if (job.preempted.load(.acquire)) caught_away += 1;
            core.stop(job);
        }
        var rounds: u64 = 0;
        while (core.finished.load(.monotonic) < spinners and rounds < 50_000) : (rounds += 1) {
            for (jobs[0..spinners]) |*job| _ = core.signalStop(job);
            _ = core.usleep(200);
        }
        var stop_bad: u64 = 0;
        for (jobs[0..spinners]) |*job| {
            if (job.finish_ns == 0) {
                stop_bad += 1;
                continue;
            }
            core.join(job);
            if (job.outcome != .stopped) stop_bad += 1;
        }
        d = Counts.now().since(before);
        result.int("stop_jobs", spinners);
        result.int("stop_handles_held", @intCast(held));
        result.int("stop_asked_while_away", caught_away);
        result.int("stop_unwound_at_resume", d.stopped);
        result.int("stop_wrong", stop_bad);
        result.int("stop_live_after", @intCast(core.live_resources.load(.monotonic)));
    }

    if (small and on) {
        // Jobs that wait on a timer between stretches of computing, so the
        // log has operations on handles beside the preemptions.
        core.setSlice(storm_us);
        const before = Counts.now();
        _ = runAll(jobs, count, 29, 8);
        const d = Counts.now().since(before);
        var bad: u64 = 0;
        for (jobs[0..count]) |*job| bad += @intFromBool(job.outcome != .done);
        result.int("use_jobs", count);
        result.int("use_wrong", bad);
        result.int("use_preempts", d.signal + d.slice);
    }
    if (small) {
        core.preemptKeys(&result);
        result.end();
        return;
    }

    // cost: one executor's worth of spinning jobs each, unpreempted and at
    // the slice.
    core.preempt_paused.store(true, .release);
    const fill = if (thread_engine) core.spike_cores() - 1 else core.executors;
    const free = runAll(jobs, fill, 9, spin_steps);
    const free_rate = perSecond(fill * spin_steps, free);
    result.int("cpu_jobs", fill);
    result.float("cpu_msteps_per_s_unpreempted", free_rate / 1e6);
    if (on) {
        core.setSlice(slice_us);
        core.preempt_paused.store(false, .release);
        var before = Counts.now();
        const ticks_before = core.watcher_ticks.load(.monotonic);
        const cpu_before = core.watcher_cpu_ns.load(.acquire);
        const sliced = runAll(jobs, fill, 9, spin_steps);
        var d = Counts.now().since(before);
        const sliced_rate = perSecond(fill * spin_steps, sliced);
        result.float("cpu_msteps_per_s", sliced_rate / 1e6);
        result.float("cpu_lost_pct", (1.0 - sliced_rate / free_rate) * 100.0);
        result.int("cpu_wrong", wrong(jobs, fill, spin_answer));
        result.int("cpu_preempts", d.signal + d.slice);
        result.float("watcher_ticks_per_s_busy", perSecond(core.watcher_ticks.load(.monotonic) - ticks_before, sliced));
        result.float("watcher_cpu_us_per_s_busy", perSecond(core.watcher_cpu_ns.load(.acquire) - cpu_before, sliced) / 1e3);

        // One preemption: the same jobs at the storm's rate against the
        // same jobs left alone, by the time lost.
        core.preempt_paused.store(true, .release);
        const alone = runAll(jobs, cost_jobs, 9, spin_steps);
        core.setSlice(storm_us);
        core.preempt_paused.store(false, .release);
        before = Counts.now();
        const handler_ns0 = core.handler_ns.load(.monotonic);
        const handler_count0 = core.handler_count.load(.monotonic);
        const stormed = runAll(jobs, cost_jobs, 9, spin_steps);
        d = Counts.now().since(before);
        result.int("cost_jobs", cost_jobs);
        result.int("cost_preempts", d.signal + d.slice);
        result.int("cost_wrong", wrong(jobs, cost_jobs, spin_answer));
        result.float("preempt_cost_ns", if (d.signal + d.slice == 0) 0 else (@as(f64, @floatFromInt(stormed)) - @as(f64, @floatFromInt(alone))) / @as(f64, @floatFromInt(d.signal + d.slice)));
        const handler_count = core.handler_count.load(.monotonic) - handler_count0;
        result.float("handler_yield_ns", if (handler_count == 0) 0 else @as(f64, @floatFromInt(core.handler_ns.load(.monotonic) - handler_ns0)) / @as(f64, @floatFromInt(handler_count)));
        core.preempt_paused.store(true, .release);
        result.float("signal_round_trip_ns", core.spike_signal_round_trip(20_000));
        core.preempt_paused.store(false, .release);
        core.setSlice(slice_us);

        // Nothing to preempt: the watcher for a second with no job at all,
        // and for a second of jobs that never hold a thread for a slice.
        _ = core.usleep(100_000);
        var ticks0 = core.watcher_ticks.load(.monotonic);
        var cpu0 = core.watcher_cpu_ns.load(.acquire);
        _ = core.usleep(1_000_000);
        result.int("watcher_ticks_per_s_idle", core.watcher_ticks.load(.monotonic) - ticks0);
        result.float("watcher_cpu_us_per_s_idle", @as(f64, @floatFromInt(core.watcher_cpu_ns.load(.acquire) - cpu0)) / 1e3);
        // 200 sleepers waking every millisecond for a second.
        before = Counts.now();
        core.resetCounts();
        for (jobs[0..200], 0..) |*job, i| {
            job.* = .{ .index = @intCast(i), .kind = 24, .arg = 1 };
            _ = core.submit(job);
        }
        _ = core.usleep(100_000);
        ticks0 = core.watcher_ticks.load(.monotonic);
        cpu0 = core.watcher_cpu_ns.load(.acquire);
        _ = core.usleep(1_000_000);
        const ticks1 = core.watcher_ticks.load(.monotonic);
        const cpu1 = core.watcher_cpu_ns.load(.acquire);
        d = Counts.now().since(before);
        for (jobs[0..200]) |*job| core.stop(job);
        _ = core.waitFinished(200, 10_000);
        for (jobs[0..200]) |*job| core.join(job);
        result.int("watcher_ticks_per_s_waiters", ticks1 - ticks0);
        result.float("watcher_cpu_us_per_s_waiters", @as(f64, @floatFromInt(cpu1 - cpu0)) / 1e3);
        result.int("waiters_preempted", d.signal + d.slice);
    }
    core.preemptKeys(&result);
    result.end();
}
