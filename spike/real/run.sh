#!/usr/bin/env bash
# Stage C: drive the spike copy of examples/workers (app/src/main.roc)
# against the spike host, with real effects and time.
#
#   spike/real/run.sh coro 5000     # instances on coroutines, open! waits 5000 ms
#   spike/real/run.sh thread 5000   # today's threads, the same wait (the baseline)
#   STEPS='(choose "Lab") ...' spike/real/run.sh coro 0
#
# The platform must be built first (see spike/REPORT.md, stage C), and the
# app: roc build spike/real/app/src/main.roc --output=spike/real/app/workers-spike
# Prints the host's `spike:` lines, the spec's verdict, and the most
# resident memory `ps` saw.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode="${1:-coro}"
wait_ms="${2:-5000}"
pool="${POOL:-3000}"
stable="${ROC_STABLE:-$(ls "$HOME"/.cache/blueprint/v1/trees/sha256/*/roc_nightly-macos_apple_silicon-2026-11-22-3350b1c/roc | head -1)}"
steps="${STEPS:-(choose \"Lab\") (click (button \"Run 24 jobs\")) (wait 2500) (expect-workers :running $pool :queued 0) (choose \"Mandelbrot\") (expect-visible (button \"Draw\")) (choose \"Lab\") (await-work) (expect-workers :answered $pool :lost 0 :running 0)}"
spec="$("$stable" "$root/scripts/lower_spec.roc" -- "(test \"spike\" (setup) (steps $steps))")" || { echo "the steps did not lower"; exit 1; }
log="$here/last-run.log"
# A spec's (worker-pool N) stops at 64, so the pool's limit comes from
# ROC_WORKERS, whose cap of 64 the spike host lifts.
export ROC_WORKERS="$pool" ROC_SPIKE_WAIT_MS="$wait_ms" ROC_SPEC="$spec" ROC_STORAGE_SUITE=dev.roc.spike.workers
[[ $mode == coro ]] && export ROC_SPIKE_CORO=1
perl -e 'alarm shift; exec @ARGV' "${TIMEOUT:-120}" "${BIN:-$here/app/workers-spike}" >"$log" 2>&1 &
pid=$!
: >"$here/last-rss.log"
peak=0
while kill -0 "$pid" 2>/dev/null; do
	rss="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')"
	[[ -n $rss ]] && echo "$SECONDS $((rss / 1024))" >>"$here/last-rss.log"
	[[ -n $rss && $rss -gt $peak ]] && peak=$rss
	threads="$(ps -M -p "$pid" 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')"
	[[ -n $threads && $threads -gt ${most_threads:-0} ]] && most_threads=$threads
	sleep 0.2
done
wait "$pid"
status=$?
grep -E '^spike:|spec|FAIL|PASS|expect|fatal|contract|workers:' "$log" | cut -c1-400 | tail -${LINES_SHOWN:-40}
echo "rss by second (MiB): $(awk '{ if ($1 != last) { printf "%s:%s ", $1, $2; last = $1 } }' "$here/last-rss.log")"
echo "run: mode=$mode wait_ms=$wait_ms pool=$pool exit=$status peak_rss_mib=$((peak / 1024)) most_threads=${most_threads:-0}"
