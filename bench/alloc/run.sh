#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
smoke=false
case ${1:-} in
	--smoke) smoke=true ;;
	"") ;;
	*) echo "Usage: $0 [--smoke]" >&2; exit 2 ;;
esac

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

if [[ -z ${NO_BUILD:-} ]]; then
	read -r -a flags <<<"$(roc-stable "$root/scripts/build_flags.roc" -- speed)"
	(cd "$here" && "${ROC:-roc}" build src/main.roc "${flags[@]}" --output="$here/alloc")
fi

run() {
	local detail=$1 iterations=$2 rate=$3 wire spec db stats
	local workers calls per_second rows gaps estimated live observed_rate exact_workers
	db="$scratch/$detail.db"
	if $smoke; then
		spec="$(cat "$here/tests/specs/shards.scm")"
	else
		spec="(test \"allocation churn\" (setup (worker-pool 8) (local-storage \"alloc-iterations\" \"$iterations\")) (steps (await-work) (expect-workers :started 8 :answered 8)))"
	fi
	wire="$(roc-stable "$root/scripts/lower_spec.roc" -- "$spec")"
	ROC_HOST_OBSERVE="$detail,to=$db" perl -e 'alarm shift; exec @ARGV' "${TIMEOUT:-60}" \
		"${BIN:-$here/alloc}" --spec "$here" <<<"$wire"

	stats="$(sqlite3 -batch -bail -readonly -init /dev/null "$db" <<SQL
WITH jobs AS (
    SELECT j.id, j.thread_id, j.started_ns, j.ended_ns, a.allocs, a.reallocs, a.frees,
           a.allocated_bytes - a.released_bytes AS net_bytes
    FROM worker_jobs AS j
    JOIN alloc_totals AS a ON a.thread_id = j.thread_id AND a.turn_id = j.id
    WHERE j.task = 'bench/alloc/churn' AND j.outcome = 'ok'
)
SELECT COUNT(DISTINCT CASE WHEN allocs >= $iterations AND frees >= $iterations THEN thread_id END),
       COALESCE(SUM(allocs + reallocs + frees), 0),
       COALESCE(CAST(1e9 * SUM(allocs + reallocs + frees) /
                     NULLIF(MAX(ended_ns) - MIN(started_ns), 0) AS INTEGER), 0),
       (SELECT COUNT(*) FROM allocations),
       (SELECT COUNT(*) FROM gaps),
       (SELECT COALESCE(SUM(a.weight * a.bytes - a.prior_weight * COALESCE(a.prior_bytes, 0)), 0)
        FROM jobs AS j JOIN allocations AS a ON a.thread_id = j.thread_id AND a.turn_id = j.id),
       COALESCE(SUM(net_bytes), 0),
       COALESCE((SELECT value FROM metadata WHERE key = 'alloc_sample_rate'), 'missing'),
       (SELECT COUNT(DISTINCT j.thread_id) FROM jobs AS j WHERE j.allocs + j.reallocs + j.frees =
           (SELECT COUNT(*) FROM allocations AS a WHERE a.thread_id = j.thread_id AND a.turn_id = j.id))
FROM jobs;
SQL
)"
	IFS='|' read -r workers calls per_second rows gaps estimated live observed_rate exact_workers <<<"$stats"
	printf '== %s: %s workers, %s allocator calls, %s calls/s, %s rows written\n' \
		"$detail" "$workers" "$calls" "$per_second" "$rows"
	printf '   %s gaps, worker-job net heap %s bytes estimated / %s bytes from alloc_totals\n' "$gaps" "$estimated" "$live"

	if $smoke && [[ $workers != 8 || $observed_rate != "$rate" || $rows == 0 ]]; then
		echo "bench/alloc --smoke: $detail did not record allocation churn on all eight workers at rate $rate" >&2
		return 1
	fi
	if $smoke && [[ $detail == full ]]; then
		if [[ $gaps != 0 ]]; then
			echo "bench/alloc --smoke: the default sample recorded $gaps gaps" >&2
			return 1
		fi
		if ! awk -v estimate="$estimated" -v live="$live" \
			'BEGIN { exit !(live > 0 && estimate >= 0.9 * live && estimate <= 1.1 * live) }'; then
			echo "bench/alloc --smoke: the default sample's live estimate is outside 10% of alloc_totals" >&2
			return 1
		fi
	fi
	if $smoke && [[ $detail == full,lossless,sample=1 && $exact_workers != 8 ]]; then
		echo "bench/alloc --smoke: the lossless capture omitted allocator calls on a worker" >&2
		return 1
	fi
}

unset ROC_STORAGE_SUITE
if $smoke; then
	run full 4000 64
	run full,sample=1 4000 1
	run full,lossless,sample=1 4000 1
else
	run full 100000 64
	run full,sample=1 8000 1
	run full,lossless,sample=1 8000 1
fi
