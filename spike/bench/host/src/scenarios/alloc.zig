//! Bench 5, the allocation path. What `roc_alloc`, `roc_realloc` and
//! `roc_dealloc` cost a call, and what finding the job costs them: through
//! the thread (the key, set when a job starts and after every resume) or
//! through the coroutine (zio's task-local).
//!
//!   BENCH_LOOKUP   0 the thread's key, 1 the coroutine
//!   BENCH_ROUNDS   calls timed (5000000)
//!   BENCH_ITEMS    the list a Roc job builds and drops (200000)
//!
//! Two bodies are Zig (kinds 1000 and 1001: the lookups and the symbols
//! alone, where Roc would only add its own cost); two are Roc (kind 11, a
//! box allocated and dropped per step, and kind 17, a list of strings).
const std = @import("std");
const core = @import("../core.zig");

fn once(job: *core.Job, kind: u64, arg: u64) f64 {
    core.resetCounts();
    job.* = .{ .index = 0, .kind = kind, .arg = arg };
    _ = core.submit(job);
    _ = core.waitFinished(1, 600_000);
    core.join(job);
    return @as(f64, @floatFromInt(job.finish_ns - job.start_ns));
}

pub fn run() void {
    const rounds = core.envNumber("BENCH_ROUNDS", 5_000_000);
    const items = core.envNumber("BENCH_ITEMS", 200_000);
    core.init(1);
    var result = core.Result.begin("alloc");
    result.text("lookup", if (core.lookup_mode == 1) "coroutine" else "thread");
    var job: core.Job = .{};

    _ = once(&job, 1000, rounds);
    _ = once(&job, 1001, rounds);
    const churn_ns = once(&job, 11, rounds);
    const churn_allocations = job.allocations;
    const list_ns = once(&job, 17, items);
    const list_allocations = job.allocations;

    result.float("find_by_thread_ns", core.lookup_ns[0]);
    result.float("find_coroutine_ns", core.lookup_ns[1]);
    result.float("find_task_local_ns", core.lookup_ns[2]);
    result.float("alloc_free_pair_ns", core.symbol_ns[0]);
    result.float("realloc_ns", core.symbol_ns[1]);
    result.float("roc_box_pair_ns", churn_ns / @as(f64, @floatFromInt(@max(churn_allocations, 1))));
    result.int("roc_box_allocations", churn_allocations);
    result.float("roc_list_ms", list_ns / 1e6);
    result.float("roc_list_items_per_s", @as(f64, @floatFromInt(items)) / (list_ns / 1e9));
    result.int("roc_list_allocations", list_allocations);
    core.preemptKeys(&result);
    result.end();
}
