#!/usr/bin/env bash
# Check the model of a waiting worker job, and the bench host against it.
#
#   spike/models/check.sh
#
# 1. worker_wait.qnt: type-check, its witness tests, and `allInvariants` in
#    random simulations.
# 2. The logs: run the benches of spike/bench with BENCH_TRACE, both engines,
#    into traces/, and validate each log twice: by trace_to_run.py's own
#    state machine, and by `quint test` on the run it writes (generated/),
#    in chunks joined at seams.
# 3. Teeth: logs with one line changed must be rejected, by the script and
#    by Quint, at the same line.
#
#   QUINT_FULL=1   also give Quint the full-size handles logs (minutes each);
#                  without it they are checked by the script only
#   SAMPLES=5000 STEPS=80   the simulation's size
#   BUILD=1        rebuild the bench first (it is built anyway when missing)
#   TEETH_ONLY=1   only part 3, on the logs traces/ holds now (a minute)
#
# A log in traces/ that this script does not record itself is kept and
# validated with the others: traces/synthetic-preempt.log, written by hand.
# traces/preempt-coro.log is recorded here (BENCH=preempt BENCH_CASE=small).
#
# Needs node and npm, and for the benches zig and roc on PATH. Quint's
# simulator runs a native evaluator it keeps in ~/.quint (it downloads it on
# first use); nothing here needs Java.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
bench="$here/../bench"
cd "$here"

failed=0
fail() {
	echo "FAILED: $*"
	failed=1
}

if [[ ! -x node_modules/.bin/quint ]]; then
	npm install --no-audit --no-fund @informalsystems/quint@0.35.0 >/dev/null || { echo "cannot install Quint"; exit 1; }
fi
quint="$here/node_modules/.bin/quint"
echo "quint $("$quint" --version)"

if [[ -z ${TEETH_ONLY:-} ]]; then # parts 1 and 2, to the matching fi

# ---------------------------------------------------------------- the model

echo
echo "== the model"
"$quint" typecheck worker_wait.qnt >/dev/null && echo "typecheck: ok" || fail "typecheck"
tests="$("$quint" test worker_wait.qnt 2>&1)"
echo "$tests" | grep -E "passing|failed" | sed 's/^ */tests: /'
grep -q "failed" <<<"$tests" && { echo "$tests" | tail -40; fail "the model's tests"; }
grep -q "passing" <<<"$tests" || fail "the model's tests did not run"
sim="$("$quint" run worker_wait.qnt --invariant=allInvariants --max-samples="${SAMPLES:-5000}" --max-steps="${STEPS:-80}" 2>&1)"
echo "$sim" | grep -E "^\[(ok|violation|warning|error)" | sed 's/^/simulation: /'
grep -q "^\[ok\] No violation found" <<<"$sim" || { echo "$sim" | tail -60; fail "the simulation"; }

# ---------------------------------------------------------------- the logs

echo
echo "== the logs"
if [[ -n ${BUILD:-} || ! -x $bench/bench-ws || ! -x $bench/bench-pinned ]]; then
	"$bench/build.sh" || { echo "cannot build the bench"; exit 1; }
fi
mkdir -p traces generated
find generated -name '*.qnt' -delete

# record <name> <binary> <VAR=value>...: one bench, its log in traces/.
record() {
	local name="$1" binary="$2"
	shift 2
	local result
	rm -f "traces/$name.log"
	result="$(cd "$bench" && env "$@" BENCH_TRACE="$here/traces/$name.log" perl -e 'alarm shift; exec @ARGV' 120 "./$binary" 2>&1 | grep '^result ')"
	if [[ -z $result || ! -s traces/$name.log ]]; then
		fail "bench $name wrote no result or no log"
		return
	fi
	echo "$result" | grep -Eq ' live_resources=0 leaked_allocs=0$' || fail "bench $name left resources or allocations: $result"
}

for engine in coro thread; do
	env_engine=()
	[[ $engine == thread ]] && env_engine=(BENCH_ENGINE=thread)
	record "crawl-$engine" bench-ws ${env_engine[@]+"${env_engine[@]}"} BENCH=crawl BENCH_N=200 BENCH_HOLD_MS=300
	record "crawl-socket-$engine" bench-ws ${env_engine[@]+"${env_engine[@]}"} BENCH=crawl BENCH_N=200 BENCH_HOLD_MS=300 BENCH_WAIT=socket
	record "wake-$engine" bench-ws ${env_engine[@]+"${env_engine[@]}"} BENCH=wake BENCH_WAKES=20 BENCH_N=200
	record "stop-$engine" bench-ws ${env_engine[@]+"${env_engine[@]}"} BENCH=stop BENCH_N=200
	# Bench 6 twice: a small one for Quint, and at the size asked for.
	record "handles-small-$engine" bench-ws ${env_engine[@]+"${env_engine[@]}"} BENCH=handles BENCH_N=40 BENCH_ROUNDS=20
	record "handles-$engine" bench-ws ${env_engine[@]+"${env_engine[@]}"} BENCH=handles BENCH_N=200 BENCH_ROUNDS=2000
done
record wake-pinned bench-pinned BENCH=wake BENCH_WAKES=20 BENCH_N=200
# A preempted run: four jobs on two executors made to give up their thread
# every 200 us, by the signal and at allocations, then six spinning jobs
# that hold timers, stopped while they are off their thread.
record preempt-coro bench-ws BENCH=preempt BENCH_CASE=small BENCH_EXECUTORS=2 BENCH_JOBS=4 BENCH_SLICE_MS=10 BENCH_STORM_US=200 BENCH_WORK_MS=20 BENCH_COMMIT_KIB=8192

summary=()
for log in traces/*.log; do
	name="$(basename "$log" .log)"
	module="generated/trace_${name//-/_}.qnt"
	lines="$(wc -l <"$log" | tr -d ' ')"
	if [[ ($name == handles-coro || $name == handles-thread) && -z ${QUINT_FULL:-} ]]; then
		# Too long for Quint in a routine run: the script's machine only.
		out="$(python3 trace_to_run.py "$log" --quiescent --stats 2>&1)"
		code=$?
		echo "$out"
		if [[ $code == 0 ]]; then
			summary+=("$name|$lines|accepted|not run (script only)")
		else
			fail "$name: the script rejects the log"
			summary+=("$name|$lines|REJECTED|not run")
		fi
		# A log of megabytes is not kept.
		rm -f "$log"
		continue
	fi
	out="$(python3 trace_to_run.py "$log" --quiescent --stats --out "$module" --chunk auto --quint "$quint" 2>&1)"
	code=$?
	echo "$out"
	script_says="accepted"
	grep -q "^REJECTED" <<<"$out" && script_says="REJECTED"
	if grep -q "quint: traceTest passed in .* (the whole log)" <<<"$out"; then
		quint_says="$(echo "$out" | sed -n 's/.*quint: traceTest passed in \(.*\) chunks, .*(\([0-9.]* s\))$/whole log, \1 chunks, \2/p')"
	else
		quint_says="$(echo "$out" | sed -n 's/^  quint: \(.*\)$/\1/p')"
		[[ -n $quint_says ]] || quint_says="NOT RUN"
		code=1
	fi
	[[ $code == 0 ]] || fail "$name"
	summary+=("$name|$lines|$script_says|$quint_says")
	# The full-size handles logs are megabytes: not kept. Any other log stays.
	[[ $name == handles-coro || $name == handles-thread ]] && rm -f "$log"
done

fi # TEETH_ONLY

# ---------------------------------------------------------------- teeth

echo
echo "== teeth: a changed log is rejected, by the script and by Quint, at one line"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/worker-wait.XXXXXX")"
renumber() { awk '{ $1 = NR - 1; print }'; }

# mutate <name> <log> <awk program that drops, repeats or changes a line>
mutate() {
	local name="$1" log="traces/$2.log" program="$3"
	if [[ ! -s $log ]]; then
		fail "mutation $name: no log $log"
		return
	fi
	awk "$program" "$log" | renumber >"$scratch/$name.log"
	if cmp -s <(renumber <"$log") "$scratch/$name.log"; then
		fail "mutation $name changed nothing"
		return
	fi
	local out script_line quint_line
	out="$(python3 trace_to_run.py "$scratch/$name.log" --quiescent --out "generated/mutation_$name.qnt" --chunk auto --force --quint "$quint" 2>&1)"
	script_line="$(echo "$out" | sed -n 's/^REJECTED .* line \([0-9]*\): .*/\1/p' | head -1)"
	quint_line="$(echo "$out" | sed -n 's/^  QUINT REJECTED line \([0-9]*\): .*/\1/p' | head -1)"
	if [[ -n $script_line && $script_line == "$quint_line" ]]; then
		echo "ok $name: both reject line $script_line: $(echo "$out" | sed -n 's/^  reason: //p' | head -1)"
	else
		echo "$out"
		fail "mutation $name: the script rejects line '${script_line:-none}', Quint line '${quint_line:-none}'"
	fi
	rm -f generated/mutation_"$name"*.qnt
}

# A wake that was never logged: the resume it led to has no cause.
mutate lost-wake wake-coro '$2 == "wake" && !done { done = 1; next } { print }'
# A resource released twice.
mutate double-release stop-coro '{ print } $2 == "release" && !done { done = 1; print }'
# A step of a job logged by another thread than the one it runs on.
mutate two-threads crawl-coro 'NR == 1 { other = $6 } $2 == "park" && !done { done = 1; $6 = other } { print }'
# A job that says it stopped though nobody asked.
mutate unasked-stop crawl-coro '$2 == "stop_requested" && !done { done = 1; next } { print }'
# A handle used after its release: the use of a token whose slot went back.
mutate use-after-release handles-small-coro '$2 == "release" && !done { done = 1; token = $5; job = $3; thread = $6; print; print NR, "use", job, "timer", token, thread; next } { print }'
# A job that ends with allocations left.
mutate leaked-heap crawl-coro '$2 == "finished" && !done { done = 1; $5 = 3 } { print }'

# Preemption, on the log written by hand and on the bench's when there is one.
for log in synthetic-preempt preempt-coro; do
	if [[ ! -s traces/$log.log ]]; then
		echo "skipped: no traces/$log.log, so no preemption mutations of it"
		continue
	fi
	# A preempted job that is never resumed and goes on all the same.
	mutate "lost-resume-$log" "$log" '$2 == "preempt" { off[$3] = 1 } $2 == "resume" && off[$3] && !done { done = 1; next } { print }'
	# A preempt logged by another thread than the one the job runs on.
	mutate "preempt-thread-$log" "$log" 'NR == 1 { other = $6 } $2 == "preempt" && !done { done = 1; $6 = other } { print }'
	# A preempt in the middle of an operation on a handle.
	mutate "preempt-under-use-$log" "$log" '{ print } $2 == "use" && !done { done = 1; print NR, "preempt", $3, "signal", 0, $6 }'
done
rm -rf "$scratch"

# ---------------------------------------------------------------- summary

echo
echo "== summary"
printf '%-24s %8s  %-9s %s\n' log lines script quint
for row in ${summary[@]+"${summary[@]}"}; do
	IFS='|' read -r name lines script_says quint_says <<<"$row"
	printf '%-24s %8s  %-9s %s\n' "$name" "$lines" "$script_says" "$quint_says"
done
echo
if [[ $failed == 0 ]]; then
	echo "check: ok"
else
	echo "check: FAILED"
fi
exit "$failed"
