#!/usr/bin/env python3
"""Turn the benches' `result` lines into a table: one section a bench, one
column a config, one row a key, each cell the median over the repeats and,
in brackets, the p95 (with five repeats, the largest).

    table.py results.txt machine.txt table.md [REPORT.md]

With REPORT.md, the table also replaces what is between its
`<!-- bench-table:begin -->` and `<!-- bench-table:end -->` lines.
"""
import sys
from collections import OrderedDict

# The keys shown for each bench, in order; a line's other keys stay in
# results.txt.
SHOWN = {
    "crawl": "submitted waiting limit ramp_ms kib_per_waiter footprint_mib virtual_gib stack_used_bytes herd_p50_ms herd_p95_ms herd_all_ms moved_thread cancel_all_ms stopped nofile connect_failures connect_error fds_left herd_tick_worst_us live_resources leaked_allocs",
    "wake": "idle_p50_us idle_p95_us loaded_p50_us loaded_p95_us loaded_worst_us probes starved_probes starved_wakes spinners_stopped_ms signal_unwinds loaded_tick_p95_us loaded_tick_worst_us herd_size herd_probe_us herd_all_ms tick_idle_p95_us slice_ms tick_us preempted_signal preempted_slice preempt_moved_thread restored_by_second_signal refused_in_host refused_pc refused_not_wanted watcher_cpu_ms",
    "park": "yield_round_trip_ns yield_moved_thread swap_ns swaps_per_s swap_moved_thread slice_ms",
    "alloc": "find_by_thread_ns find_coroutine_ns find_task_local_ns alloc_free_pair_ns realloc_ns roc_box_pair_ns roc_list_ms roc_list_items_per_s slice_ms",
    "handles": "mint_drop_per_s timer_close_avg_ns timer_close_worst_ns held_ok dropped_on_other_thread socket_ok socket_close_avg_us socket_close_worst_us generation_refused generation_ok early_drop_refused box_to_host_ok box_to_host_refused cap past_cap_faulted at_cap_done minted released fds_left live_resources leaked_allocs",
    "stop": "n handles_held live_after_parked_stop parked_p50_us parked_p95_us parked_all_ms allocating_p50_us allocating_worst_us spinning_p50_us spinning_worst_us signal_unwinds jobs_after_signal_ok outside_released_while_parked outside_all_ms footprint_delta_mib fds_left live_resources leaked_allocs",
    "startend": "n cold_jobs_per_s warm_jobs_per_s job_body_p50_us",
    "stack": "n parked reserve_kib stack_used_bytes bytes_per_frame stack_committed_kib kib_per_job virtual_gib status exit said",
    "stream": "updates_per_s queue_bound queue_deepest sender_parks footprint_growth_kib",
    "crossing": "status",
    "mixed": "seconds waiters waiter_wakes waiter_worst_late_ms cpu_jobs_done short_jobs short_unfinished short_p50_us short_p95_us short_worst_ms footprint_growth_mib mixed_tick_p95_us mixed_tick_worst_us live_resources leaked_allocs slice_ms tick_us preempted_signal preempted_slice preempt_moved_thread restored_by_second_signal refused_in_host refused_pc refused_not_wanted watcher_cpu_ms",
    # run-preempt.sh's sections.
    "mixedlong": "seconds waiters waiter_wakes waiter_worst_late_ms cpu_jobs_done short_jobs short_unfinished short_p50_us short_p95_us short_worst_ms footprint_growth_mib mixed_tick_p95_us mixed_tick_worst_us live_resources leaked_allocs slice_ms tick_us preempted_signal preempted_slice preempt_moved_thread restored_by_second_signal refused_in_host refused_pc refused_not_wanted watcher_cpu_ms",
    "preempt": "jobs work_ms storm_us numbers_wrong numbers_fewest_preempts numbers_preempts numbers_moved_thread numbers_refused canary_wrong canary_fewest_preempts canary_moved_thread churn_wrong churn_signals churn_refused_in_host churn_refused_pc churn_preempted_signal churn_preempted_at_alloc switch_jobs switch_wrong switch_signals switch_refused_no_job switch_refused_in_host stop_jobs stop_handles_held stop_asked_while_away stop_unwound_at_resume stop_wrong stop_live_after cpu_jobs cpu_msteps_per_s_unpreempted cpu_msteps_per_s cpu_lost_pct cpu_wrong cpu_preempts cost_jobs cost_preempts cost_wrong preempt_cost_ns handler_yield_ns signal_round_trip_ns watcher_ticks_per_s_busy watcher_cpu_us_per_s_busy watcher_ticks_per_s_idle watcher_cpu_us_per_s_idle watcher_ticks_per_s_waiters watcher_cpu_us_per_s_waiters waiters_preempted preempt_moved_thread restored_by_second_signal preempt_state_changed live_resources leaked_allocs status exit",
    "edge": "edge_gap_bytes commit_kib edge_signal_returned status exit",
}
TITLES = {
    "crawl": "1 Waiting at scale", "wake": "2 Wake latency under load (3: the heartbeat's tick_ keys)",
    "park": "4 Park and resume", "alloc": "5 The allocation path", "handles": "6 Typed-heap churn",
    "stop": "7 Stop", "startend": "8 Job start and end", "stack": "9 Stack",
    "stream": "10 Streaming and backpressure", "crossing": "11 Crossing (stub)", "mixed": "12 Mixed",
    "mixedlong": "12 Mixed, with CPU jobs of 2 s each (BENCH_SPIN_MS=2000)", "preempt": "13 Preemption: the hard cases and what it costs",
    "edge": "14 A signal at the edge of a stack (BENCH=preempt BENCH_CASE=edge)",
}


def number(text):
    try:
        return float(text)
    except ValueError:
        return None


def show(value):
    if value == int(value) and abs(value) < 1e15:
        return f"{int(value):,}"
    if abs(value) >= 100:
        return f"{value:,.0f}"
    if abs(value) >= 10:
        return f"{value:.1f}"
    return f"{value:.3g}"


def cell(values):
    numbers = [number(v) for v in values]
    if any(n is None for n in numbers):
        seen = list(OrderedDict.fromkeys(values))
        return " / ".join(seen)
    numbers.sort()
    median = numbers[len(numbers) // 2] if len(numbers) % 2 else (numbers[len(numbers) // 2 - 1] + numbers[len(numbers) // 2]) / 2
    p95 = numbers[min(len(numbers) - 1, int(round(0.95 * (len(numbers) - 1) + 0.4999)))]
    if len(numbers) == 1 or numbers[0] == numbers[-1]:
        return show(median)
    return f"{show(median)} ({show(p95)})"


def main():
    results, machine, out = sys.argv[1], sys.argv[2], sys.argv[3]
    report = sys.argv[4] if len(sys.argv) > 4 else None
    benches = OrderedDict()
    for line in open(results):
        pairs = OrderedDict()
        label = None
        for part in line.split():
            if "=" not in part:
                label = (label or "") and label
                continue
            key, value = part.split("=", 1)
            pairs[key] = value
        # The label may hold spaces: it runs from config= to bench=.
        label = line[len("config="):line.index(" bench=")]
        bench = pairs.get("bench", "?")
        benches.setdefault(bench, OrderedDict()).setdefault(label, []).append(pairs)
    lines = []
    facts = " ".join(open(machine).read().split())
    lines.append(f"Machine and run: `{facts}`.")
    lines.append("")
    lines.append("Each cell is the median over the repeats, with the p95 in brackets when the repeats differ (with five repeats the p95 is the largest). `status=failed` is a run that ended without a result line.")
    for bench, configs in benches.items():
        lines.append("")
        lines.append(f"**{TITLES.get(bench, bench)}** (`BENCH={bench}`)")
        lines.append("")
        labels = list(configs)
        lines.append("| key | " + " | ".join(labels) + " |")
        lines.append("|---|" + "---:|" * len(labels))
        for key in SHOWN.get(bench, "").split():
            row = []
            for label in labels:
                values = [run[key] for run in configs[label] if key in run]
                row.append(cell(values) if values else "")
            if any(row):
                lines.append(f"| {key} | " + " | ".join(row) + " |")
    text = "\n".join(lines) + "\n"
    open(out, "w").write(text)
    if report:
        try:
            body = open(report).read()
        except FileNotFoundError:
            return
        begin, end = "<!-- bench-table:begin -->", "<!-- bench-table:end -->"
        if begin in body and end in body:
            head, rest = body.split(begin, 1)
            _, tail = rest.split(end, 1)
            open(report, "w").write(head + begin + "\n" + text + end + tail)


main()
