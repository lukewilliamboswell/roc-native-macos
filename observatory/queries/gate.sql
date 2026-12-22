-- The check gate reads these two fields with sqlite3 -tabs. A healthy
-- recording returns no rows. Time and
-- rises are judged by findings.sql and rises.sql, which need the last two
-- families as well.
WITH
required(family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('findings'), ('logs'), ('sync_work'), ('alloc_totals'), ('spec_rules')),
-- A worker fault produces both a log and a terminal job row. Judge it
-- once through the job, which the spec must expect in expect-jobs.
-- An unrelated page crash, a second crash or a failed expect always fails.
logged_fault AS (
    SELECT min(l.id) AS id
    FROM logs AS l
    JOIN threads AS t ON t.id = l.thread_id AND t.role = 'worker'
    JOIN worker_jobs AS j ON j.id = l.turn_id AND j.thread_id = l.thread_id
    WHERE l.kind = 'crashed' AND j.outcome IN ('lost-crash', 'lost-memory', 'failed')
    GROUP BY j.id
)
SELECT 'quick_check' AS rule, 'integrity check failed' AS detail
WHERE (SELECT count(*) = 1 AND min(quick_check) = 'ok' FROM pragma_quick_check) IS NOT 1
UNION ALL
SELECT 'foreign_key_check', 'broken reference'
WHERE EXISTS (SELECT 1 FROM pragma_foreign_key_check)
UNION ALL
SELECT 'final_state', 'expected complete'
WHERE (SELECT value FROM metadata WHERE key = 'final_state') IS NOT 'complete'
UNION ALL
SELECT 'clean_shutdown', 'expected 1'
WHERE (SELECT value FROM metadata WHERE key = 'clean_shutdown') IS NOT '1'
UNION ALL
SELECT 'pressure', 'expected wait'
WHERE (SELECT value FROM metadata WHERE key = 'pressure') IS NOT 'wait'
UNION ALL
SELECT 'recorder_health', 'missing health row, writer failure, output limit or omitted events'
WHERE NOT EXISTS (
    SELECT 1 FROM recorder_health
    WHERE id = 1 AND writer_failed = 0 AND output_limited = 0 AND omitted_events = 0
)
UNION ALL
SELECT 'gaps', 'lost events' WHERE EXISTS (SELECT 1 FROM gaps)
UNION ALL
SELECT 'family', r.family || ' is ' || coalesce(m.status, 'missing')
FROM required AS r LEFT JOIN measurement_status AS m USING (family)
WHERE m.status IS NOT 'complete'
UNION ALL
SELECT 'partial', family FROM measurement_status
WHERE status = 'partial' AND family NOT IN (SELECT family FROM required)
UNION ALL
SELECT 'mount_turn', 'missing mount' WHERE NOT EXISTS (SELECT 1 FROM turns WHERE kind = 'mount')
UNION ALL
SELECT 'mount_sync', 'missing mount' WHERE NOT EXISTS (SELECT 1 FROM syncs WHERE is_mount = 1)
UNION ALL
SELECT 'logs', kind FROM logs
WHERE kind IN ('crashed', 'expect_failed') AND id NOT IN (SELECT id FROM logged_fault)
UNION ALL
SELECT 'per-node', 'sync ' || sync_id || ' ' || op || ' ' || value || ' exceeds ' || per_node
FROM findings WHERE kind = 'per-node'
UNION ALL
-- expect-jobs names every outcome but ok, with its number of jobs.
SELECT 'worker', outcome || ': ' || SUM(jobs) || ' jobs, and the spec expects ' || SUM(expected)
FROM (
    SELECT outcome, 1 AS jobs, 0 AS expected FROM worker_jobs WHERE outcome <> 'ok'
    UNION ALL SELECT measure, 0, CAST(most AS INTEGER) FROM spec_rules WHERE rule = 'jobs'
) GROUP BY outcome HAVING SUM(jobs) <> SUM(expected);
