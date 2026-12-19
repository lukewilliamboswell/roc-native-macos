#!/usr/bin/env bash
# Run the worker benches (spike/bench/README is the head of each scenario in
# host/src/scenarios/) and turn their `result` lines into a table.
#
#   spike/bench/run.sh              # every bench, each config BENCH_REPEAT times (5)
#   spike/bench/run.sh crawl stop   # just these benches
#   spike/bench/run.sh --smoke      # every bench once, small, to prove it still runs
#   NO_BUILD=1 spike/bench/run.sh   # reuse bench-ws and bench-pinned
#   BENCH_REPEAT=3 spike/bench/run.sh stack   # rerun one bench; the others' lines stay
#
# Each config is one process: `BENCH=<name> <env> ./bench-ws`, killed after
# TIMEOUT seconds (300). Its one `result` line is kept, with the config's
# label, in results/results.txt; results/table.py makes results/table.md
# (median and p95 over the repeats) and puts it in ../REPORT.md between the
# bench-table markers. The benches report and never gate: a run that fails
# or is killed is a row that says so.
#
# Engines: `coro` is a job on a zio coroutine (bench-ws with work stealing,
# bench-pinned without); `thread` is today's design, one thread per job
# with a 64 MiB stack and a waiter that blocks it (the baseline).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
timeout="${TIMEOUT:-300}"
repeat="${BENCH_REPEAT:-5}"
smoke=""
if [[ ${1:-} == --smoke ]]; then
	smoke=1
	repeat=1
	shift
fi
only=("$@")
[[ -n ${NO_BUILD:-} ]] || "$here/build.sh" >/dev/null || exit 1
out="$here/results/results.txt"
[[ -n $smoke ]] && out="$here/results/smoke.txt"
if [[ ${#only[@]} -eq 0 || ! -f $out ]]; then
	: >"$out"
else
	# Just some benches: the others' lines stay.
	for name in "${only[@]}"; do
		grep -v " bench=$name " "$out" >"$out.keep" || true
		mv "$out.keep" "$out"
	done
fi
{
	echo "machine=$(sysctl -n hw.model) chip=$(sysctl -n machdep.cpu.brand_string | tr ' ' '_')"
	echo "macos=$(sw_vers -productVersion)($(sw_vers -buildVersion)) cores=$(sysctl -n hw.ncpu) performance_cores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null) memory_gib=$(($(sysctl -n hw.memsize) >> 30))"
	echo "repeat=$repeat open_files_soft=$(ulimit -n) threads_per_task=$(sysctl -n kern.num_taskthreads) date=$(date -u +%Y-%m-%dT%H:%MZ)"
} >"$here/results/machine.txt"

wanted() {
	[[ ${#only[@]} -eq 0 ]] && return 0
	for name in "${only[@]}"; do [[ $name == "$1" ]] && return 0; done
	return 1
}

# run <bench> <label> <binary> [VAR=value ...]
run() {
	local bench="$1" label="$2" binary="$3"
	shift 3
	wanted "$bench" || return 0
	for ((i = 1; i <= repeat; i++)); do
		local line status
		env BENCH="$bench" "$@" perl -e 'alarm shift; exec @ARGV' "$timeout" "$here/$binary" >"$here/results/last-stdout.txt" 2>"$here/results/last-stderr.txt"
		status=$?
		line="$(grep '^result ' "$here/results/last-stdout.txt" | tail -1)"
		if [[ -z $line ]]; then
			# 134 is SIGABRT, 138 SIGBUS, 139 SIGSEGV, 142 the timeout.
			line="result bench=$bench status=failed exit=$status said=$(head -1 "$here/results/last-stderr.txt" | tr ' ' '_')"
		fi
		echo "config=$label ${line#result }" >>"$out"
		printf '%-8s %-28s %d/%d\n' "$bench" "$label" "$i" "$repeat" >&2
	done
}

ws=bench-ws
pinned=bench-pinned
if [[ -n $smoke ]]; then
	for engine in coro thread; do
		e="BENCH_ENGINE=$engine"
		run crawl "$engine" $ws $e BENCH_N=200 BENCH_HOLD_MS=300
		run crawl "$engine-socket" $ws $e BENCH_N=200 BENCH_HOLD_MS=300 BENCH_WAIT=socket
		run wake "$engine" $ws $e BENCH_WAKES=20 BENCH_N=200
		run park "$engine" $ws $e BENCH_ROUNDS=20000
		run alloc "$engine" $ws $e BENCH_ROUNDS=200000 BENCH_ITEMS=20000
		run handles "$engine" $ws $e BENCH_N=200 BENCH_ROUNDS=20000
		run stop "$engine" $ws $e BENCH_N=200
		run startend "$engine" $ws $e BENCH_N=1000
		run stack "$engine" $ws $e BENCH_N=10 BENCH_DEPTH=1000
		run stream "$engine" $ws $e BENCH_UPDATES=20000
		run mixed "$engine" $ws $e BENCH_SECONDS=2 BENCH_N=500
	done
	run crossing stub $ws
else
	thread="BENCH_ENGINE=thread"
	# 1 Waiting at scale.
	for n in 1000 10000; do
		run crawl "coro-ws n=$n" $ws BENCH_N=$n BENCH_HOLD_MS=1000
		run crawl "coro-pinned n=$n" $pinned BENCH_N=$n BENCH_HOLD_MS=1000
		run crawl "thread n=$n" $ws $thread BENCH_N=$n BENCH_HOLD_MS=1000
	done
	run crawl "coro-ws n=100000" $ws BENCH_N=100000 BENCH_HOLD_MS=2000
	run crawl "coro-ws socket n=1000" $ws BENCH_N=1000 BENCH_WAIT=socket BENCH_HOLD_MS=1000
	run crawl "thread socket n=1000" $ws $thread BENCH_N=1000 BENCH_WAIT=socket BENCH_HOLD_MS=1000
	run crawl "coro-ws socket n=7000" $ws BENCH_N=7000 BENCH_WAIT=socket BENCH_HOLD_MS=2000
	run crawl "coro-ws socket nofile=256" $ws BENCH_N=1000 BENCH_WAIT=socket BENCH_NOFILE=256 BENCH_HOLD_MS=1000
	# 2 Wake latency under load (and 3, the heartbeat, in every line).
	run wake "coro-ws executors=7" $ws
	run wake "coro-ws executors=8" $ws BENCH_EXECUTORS=8
	run wake "coro-ws executors=14" $ws BENCH_EXECUTORS=14
	run wake "coro-pinned executors=14" $pinned BENCH_EXECUTORS=14
	run wake "thread" $ws $thread
	# 4 Park and resume.
	run park "coro-ws" $ws
	run park "coro-pinned" $pinned
	run park "thread" $ws $thread
	# 5 The allocation path.
	run alloc "coro-ws by-thread" $ws
	run alloc "coro-ws by-coroutine" $ws BENCH_LOOKUP=1
	run alloc "thread" $ws $thread
	# 6 Typed-heap churn.
	run handles "coro-ws" $ws
	run handles "coro-pinned" $pinned
	run handles "thread" $ws $thread
	# 7 Stop.
	run stop "coro-ws" $ws
	run stop "coro-pinned" $pinned
	run stop "thread" $ws $thread
	# 8 Job start and end.
	run startend "coro-ws" $ws
	run startend "thread" $ws $thread
	# 9 Stack.
	for depth in 1000 100000 400000; do
		run stack "coro-ws depth=$depth" $ws BENCH_DEPTH=$depth BENCH_N=20
		run stack "thread depth=$depth" $ws $thread BENCH_DEPTH=$depth BENCH_N=20
	done
	run stack "coro-ws depth=600000 (past 8 MiB)" $ws BENCH_DEPTH=600000 BENCH_N=1
	run stack "thread depth=5000000 (past 64 MiB)" $ws $thread BENCH_DEPTH=5000000 BENCH_N=1
	run stack "coro-ws 10000 x 64 MiB reserved" $ws BENCH_DEPTH=10 BENCH_N=10000 BENCH_RESERVE_KIB=65536
	# 10 Streaming and backpressure.
	run stream "coro-ws" $ws
	run stream "thread" $ws $thread
	# 11 Crossing: a stub.
	run crossing "stub" $ws
	# 12 Mixed.
	run mixed "coro-ws executors=7" $ws
	run mixed "coro-ws executors=14" $ws BENCH_EXECUTORS=14
	run mixed "thread" $ws $thread
fi
python3 "$here/results/table.py" "$out" "$here/results/machine.txt" "$here/results/$([[ -n $smoke ]] && echo smoke-table.md || echo table.md)" $([[ -n $smoke ]] || echo "$here/../REPORT.md")
