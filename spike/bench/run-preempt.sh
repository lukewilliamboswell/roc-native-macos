#!/usr/bin/env bash
# The preemption benches (spike/REPORT.md, "Preemption"): bench 2 (wake) and
# bench 12 (mixed) again with a slice of 1, 5 and 10 ms beside the same runs
# unpreempted and on threads, the preempt scenario's hard cases and costs,
# and a signal at the committed edge of a stack.
#
#   spike/bench/run-preempt.sh                # everything, BENCH_REPEAT times (3)
#   spike/bench/run-preempt.sh wake edge      # just these
#   NO_BUILD=1 spike/bench/run-preempt.sh
#
# Lines go to results/preempt.txt and the table to results/preempt-table.md;
# run.sh's results and table are left alone. A preempted run commits each
# coroutine's whole 8 MiB stack up front (BENCH_COMMIT_KIB=8192): the signal
# frame is pushed on the job's own stack, and the kernel ends the process if
# it lands on memory the stack has not grown into yet (the edge rows).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
timeout="${TIMEOUT:-600}"
repeat="${BENCH_REPEAT:-3}"
only=("$@")
[[ -n ${NO_BUILD:-} ]] || "$here/build.sh" >/dev/null || exit 1
out="$here/results/preempt.txt"
if [[ ${#only[@]} -eq 0 || ! -f $out ]]; then
	: >"$out"
else
	for name in "${only[@]}"; do
		grep -v " bench=$name " "$out" >"$out.keep" || true
		mv "$out.keep" "$out"
	done
fi
{
	echo "machine=$(sysctl -n hw.model) chip=$(sysctl -n machdep.cpu.brand_string | tr ' ' '_')"
	echo "macos=$(sw_vers -productVersion)($(sw_vers -buildVersion)) cores=$(sysctl -n hw.ncpu) performance_cores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null) memory_gib=$(($(sysctl -n hw.memsize) >> 30))"
	echo "repeat=$repeat date=$(date -u +%Y-%m-%dT%H:%MZ)"
} >"$here/results/preempt-machine.txt"

wanted() {
	[[ ${#only[@]} -eq 0 ]] && return 0
	for name in "${only[@]}"; do [[ $name == "$1" ]] && return 0; done
	return 1
}

# run <section> <bench> <label> <binary> <times> [VAR=value ...]
# <section> is the name the lines are tabled under.
run() {
	local section="$1" bench="$2" label="$3" binary="$4" times="$5"
	shift 5
	wanted "$section" || return 0
	for ((i = 1; i <= times; i++)); do
		local line status
		env BENCH="$bench" "$@" perl -e 'alarm shift; exec @ARGV' "$timeout" "$here/$binary" >"$here/results/last-stdout.txt" 2>"$here/results/last-stderr.txt"
		status=$?
		line="$(grep '^result ' "$here/results/last-stdout.txt" | tail -1)"
		if [[ -z $line ]]; then
			# 132 is SIGILL, 133 SIGTRAP, 134 SIGABRT, 138 SIGBUS, 139 SIGSEGV, 142 the timeout.
			line="result bench=$section status=failed exit=$status said=$(head -1 "$here/results/last-stderr.txt" | tr ' ' '_')"
		fi
		line="${line/ bench=$bench / bench=$section }"
		echo "config=$label ${line#result }" >>"$out"
		printf '%-8s %-40s %d/%d\n' "$section" "$label" "$i" "$times" >&2
	done
}

ws=bench-ws
pinned=bench-pinned
thread="BENCH_ENGINE=thread"
full="BENCH_COMMIT_KIB=8192"

# Bench 2 again: wake latency with every executor running a job that never
# calls the host.
run wake wake "coro-ws unpreempted" $ws "$repeat"
run wake wake "coro-ws executors=8 unpreempted" $ws "$repeat" BENCH_EXECUTORS=8
run wake wake "coro-ws slice=10ms" $ws "$repeat" $full BENCH_SLICE_MS=10
run wake wake "coro-ws slice=5ms" $ws "$repeat" $full BENCH_SLICE_MS=5
run wake wake "coro-ws slice=1ms" $ws "$repeat" $full BENCH_SLICE_MS=1
run wake wake "coro-pinned slice=10ms" $pinned "$repeat" $full BENCH_SLICE_MS=10
run wake wake "coro-ws slice=10ms flag only" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_PREEMPT=1
run wake wake "coro-ws slice=10ms zio's yield" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_PREEMPT_YIELD=0
run wake wake "coro-ws slice=10ms yield through loop" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_PREEMPT_YIELD=1
run wake wake "thread" $ws "$repeat" $thread

# Bench 12 again, as it was (CPU jobs of 20 ms each, replaced as they end).
run mixed mixed "coro-ws unpreempted" $ws "$repeat"
run mixed mixed "coro-ws slice=10ms" $ws "$repeat" $full BENCH_SLICE_MS=10
run mixed mixed "coro-ws slice=5ms" $ws "$repeat" $full BENCH_SLICE_MS=5
run mixed mixed "coro-ws slice=1ms" $ws "$repeat" $full BENCH_SLICE_MS=1
run mixed mixed "thread" $ws "$repeat" $thread

# Bench 12 with CPU jobs that compute for 2 s each: every executor is held
# for the whole run unless something takes it away.
long="BENCH_SPIN_MS=2000"
run mixedlong mixed "coro-ws unpreempted" $ws "$repeat" $long
run mixedlong mixed "coro-ws executors=8 unpreempted" $ws "$repeat" $long BENCH_EXECUTORS=8
run mixedlong mixed "coro-ws slice=10ms" $ws "$repeat" $full $long BENCH_SLICE_MS=10
run mixedlong mixed "coro-ws slice=5ms" $ws "$repeat" $full $long BENCH_SLICE_MS=5
run mixedlong mixed "coro-ws slice=1ms" $ws "$repeat" $full $long BENCH_SLICE_MS=1
run mixedlong mixed "coro-pinned slice=10ms" $pinned "$repeat" $full $long BENCH_SLICE_MS=10
run mixedlong mixed "thread" $ws "$repeat" $long $thread

# The hard cases and the costs.
run preempt preempt "coro-ws slice=10ms" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_WORK_MS=5000
run preempt preempt "coro-ws slice=5ms" $ws "$repeat" $full BENCH_SLICE_MS=5
run preempt preempt "coro-ws slice=1ms" $ws "$repeat" $full BENCH_SLICE_MS=1
run preempt preempt "coro-pinned slice=10ms" $pinned "$repeat" $full BENCH_SLICE_MS=10 BENCH_WORK_MS=5000
run preempt preempt "coro-ws slice=10ms, woken from another thread" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_PREEMPT_YIELD=2
run preempt preempt "coro-ws 1 executor, 1 job" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_EXECUTORS=1 BENCH_JOBS=1
run preempt preempt "coro-ws 1 executor, 2 jobs" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_EXECUTORS=1 BENCH_JOBS=2 BENCH_COST_JOBS=2
run preempt preempt "coro-ws slice=10ms flag only" $ws "$repeat" $full BENCH_SLICE_MS=10 BENCH_PREEMPT=1
run preempt preempt "thread" $ws "$repeat" $thread

# What the hooks cost the paths every job takes: the allocation path with
# the flag check, and a park and resume with the executor's slot kept.
run alloc alloc "coro-ws unpreempted" $ws 5
run alloc alloc "coro-ws slice=10ms" $ws 5 $full BENCH_SLICE_MS=10
run park park "coro-ws unpreempted" $ws 5
run park park "coro-ws slice=10ms" $ws 5 $full BENCH_SLICE_MS=10

# A signal with the stack pointer close above memory the stack has not
# grown into, and the same place on a stack committed whole.
for gap in 256 1024 1200 4096; do
	run edge preempt "grown by fault, gap=$gap" $ws 1 BENCH_CASE=edge BENCH_SLICE_MS=10 BENCH_GAP=$gap
done
run edge preempt "committed whole, same place, gap=256" $ws 1 $full BENCH_CASE=edge BENCH_SLICE_MS=10 BENCH_GAP=256 BENCH_EDGE_KIB=256
run edge preempt "committed whole, gap=256 above the reservation's end" $ws 1 $full BENCH_CASE=edge BENCH_SLICE_MS=10 BENCH_GAP=256

python3 "$here/results/table.py" "$out" "$here/results/preempt-machine.txt" "$here/results/preempt-table.md"
echo "wrote $here/results/preempt-table.md" >&2
