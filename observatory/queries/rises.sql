-- rises.sql: which turns do more work, or take longer, than they did before?
--
--   sqlite3 -readonly -header -column -cmd "ATTACH 'after.db' AS other" before.db < observatory/queries/rises.sql
--
-- Compares two recordings of the same steps, turn by turn: the third event
-- of one with the third event of the other. Counts of effect answers are
-- summed for each kind of effect, because answers arrive in any order.
-- `compare` runs it after compare.sql. Record both with the same build
-- profile.
--
-- verdict   fails           find the cause, or accept a rise you intended
--           known           a turn that was as slow before. It still needs
--                           a fix. findings.sql judges a freeze.
--           look            worth a look, but nothing fails
--           not comparable  the recordings do not have the same turns, so
--                           no other row is given. what names the reason.
-- change    more work     a count rose by over a tenth, and by enough to
--                         matter: 10 allocations, 1,024 allocated bytes, 64
--                         command bytes or one native operation. Repeated runs of the same code
--                         agree on counts, so look at the change you made.
--           new miss      time was within its target (see findings.sql) and
--                         is now at least twice it.
--           slower        time was over its target and has more than doubled.
--           still slow    at least twice its target before and after, not
--                         a freeze, and at most a quarter longer now.
--           other order   requests were answered in another order. The work of one answer can depend on which
--                         came before it, so all the answers are compared as
--                         one group. It fails when more than half of them and
--                         their sum rise by over a tenth, with the smallest
--                         compared with the smallest and so on, or when the
--                         sum more than doubles. Another order changes the
--                         sum of allocated bytes, so there every one of the
--                         answers must rise.
--           other counters
--                         an update has a counter that the other recording
--                         does not have, or may not have, so it is not
--                         compared. An older recording does not name its
--                         counters. One without a row is then not known.
--           other jobs    a worker task ran another number of jobs, or
--                         prepared its state another number of times, so
--                         that work is not compared.
-- place     a turn as in findings.sql, the answers of one kind of effect, all
--           or most of them, or the jobs of one worker task. A job's preparation is counted apart
--           from its call, and only jobs that ended well are counted.
-- before and after are counts, or milliseconds for a time. For most of the
-- answers they add up those that rose.
--
-- Two recordings of one build with different amounts of data show how its
-- work grows: a count that rises with the data is listed here.

WITH
wanted (family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('sync_work'), ('alloc_totals'), ('worker_jobs')),
statuses AS (
    SELECT w.family, m.status, m.omitted_events, 'before' AS side FROM wanted AS w LEFT JOIN main.measurement_status AS m USING (family)
    UNION ALL
    SELECT w.family, m.status, m.omitted_events, 'after' FROM wanted AS w LEFT JOIN other.measurement_status AS m USING (family)
),
evidence AS (
    SELECT
        CASE
            WHEN SUM(status IS NULL OR status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(status = 'partial') > 0 THEN 'partial: ' || SUM(omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        COALESCE(group_concat(CASE WHEN status IS NOT 'complete' THEN side || ' ' || family || '=' || COALESCE(status, 'no status row') END, '; '), 'every family is complete') AS evidence_reason
    FROM statuses
),
turned (side, id, kind, place, total, engine, rest, allocs, alloc_bytes, bytes, tick_id, start_ns, end_ns, answers) AS MATERIALIZED (
    SELECT 'a', t.id, t.kind, t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id),
        MAX(t.end_ns - t.start_ns - CASE WHEN k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0), t.engine_ns,
        CASE ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id)
            WHEN 1 THEN k.end_ns - k.start_ns - k.suspended_ns - MAX(t.end_ns - t.start_ns) OVER (PARTITION BY t.tick_id) END,
        t.alloc_calls, t.alloc_bytes, t.command_bytes, t.tick_id, t.start_ns, t.end_ns,
        CASE t.kind WHEN 'effect-answer' THEN 'effect-answers of kind ' || COALESCE(e.kind, 'unknown') END
    FROM main.turns AS t JOIN main.ticks AS k ON k.id = t.tick_id
    LEFT JOIN (SELECT turn_id, MIN(kind) AS kind FROM main.effects WHERE event = 'delivered' GROUP BY turn_id) AS e ON e.turn_id = t.id
    UNION ALL
    SELECT 'b', t.id, t.kind, t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id),
        MAX(t.end_ns - t.start_ns - CASE WHEN k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0), t.engine_ns,
        CASE ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id)
            WHEN 1 THEN k.end_ns - k.start_ns - k.suspended_ns - MAX(t.end_ns - t.start_ns) OVER (PARTITION BY t.tick_id) END,
        t.alloc_calls, t.alloc_bytes, t.command_bytes, t.tick_id, t.start_ns, t.end_ns,
        CASE t.kind WHEN 'effect-answer' THEN 'effect-answers of kind ' || COALESCE(e.kind, 'unknown') END
    FROM other.turns AS t JOIN other.ticks AS k ON k.id = t.tick_id
    LEFT JOIN (SELECT turn_id, MIN(kind) AS kind FROM other.effects WHERE event = 'delivered' GROUP BY turn_id) AS e ON e.turn_id = t.id
),
-- An update belongs to the last turn of its tick that started before it.
-- One pass in time order finds that turn even in a tick of many thousands.
timeline (side, tick_id, start_ns, end_ns, is_sync, id, place, turn_end, opens, changed) AS (
    SELECT side, tick_id, start_ns, end_ns, 0, id, place, end_ns, 0, 0 FROM turned
    UNION ALL
    SELECT 'a', tick_id, start_ns, end_ns, 1, id, NULL, 0, MIN(id) OVER (PARTITION BY window_id) = id, changed FROM main.syncs WHERE tick_id IS NOT NULL
    UNION ALL
    SELECT 'b', tick_id, start_ns, end_ns, 1, id, NULL, 0, MIN(id) OVER (PARTITION BY window_id) = id, changed FROM other.syncs WHERE tick_id IS NOT NULL
),
grouped AS (
    SELECT *, SUM(is_sync = 0) OVER (PARTITION BY side, tick_id ORDER BY start_ns, is_sync, id) AS turn FROM timeline
),
owned AS (
    SELECT *, MAX(place) OVER (PARTITION BY side, tick_id, turn) AS turn_place,
        MAX(turn_end) OVER (PARTITION BY side, tick_id, turn) AS until
    FROM grouped
),
updates (side, place, sync_id, changed, opens) AS MATERIALIZED (
    SELECT side, turn_place, id, changed, opens FROM owned WHERE is_sync = 1 AND turn_place IS NOT NULL AND end_ns <= until
),
kinds AS (
    SELECT kind, SUM(side = 'a') AS a, SUM(side = 'b') AS b FROM turned GROUP BY kind
),
unlike (reason) AS (
    SELECT kind || ' turns: ' || a || ' before, ' || b || ' after' FROM kinds WHERE a <> b
),
-- An answer belongs to the last request with its id, because the host uses an
-- id again. A request is known in both recordings by its place among those
-- that were answered.
arrivals AS (
    SELECT (SELECT group_concat(request || ' ' || kind) FROM (
            SELECT DENSE_RANK() OVER (ORDER BY (SELECT MAX(r.id) FROM main.effects AS r WHERE r.effect_id = e.effect_id AND r.event = 'requested' AND r.id < e.id)) AS request, kind
            FROM main.effects AS e WHERE event = 'delivered' ORDER BY turn_id, id))
        IS NOT (SELECT group_concat(request || ' ' || kind) FROM (
            SELECT DENSE_RANK() OVER (ORDER BY (SELECT MAX(r.id) FROM other.effects AS r WHERE r.effect_id = e.effect_id AND r.event = 'requested' AND r.id < e.id)) AS request, kind
            FROM other.effects AS e WHERE event = 'delivered' ORDER BY turn_id, id)) AS differ
),
-- The counters that both recordings have. A recording names its counters in
-- metadata, so one it names and has no row for is zero. For a recording that
-- names none, only a counter with a row is sure to be recorded.
lists (side, names) AS (
    SELECT 'before', (SELECT ',' || value || ',' FROM main.metadata WHERE key = 'work_counters')
    UNION ALL SELECT 'after', (SELECT ',' || value || ',' FROM other.metadata WHERE key = 'work_counters')
),
seen (side, op) AS (
    SELECT DISTINCT 'before', op FROM main.sync_work
    UNION ALL SELECT DISTINCT 'after', op FROM other.sync_work
),
gaps (op, gap) AS (
    SELECT o.op, CASE WHEN l.names IS NULL THEN 'not known ' ELSE 'not recorded ' END || l.side
    FROM (SELECT DISTINCT op FROM seen) AS o CROSS JOIN lists AS l
    WHERE CASE WHEN l.names IS NULL THEN NOT EXISTS (SELECT 1 FROM seen AS s WHERE s.side = l.side AND s.op = o.op)
        ELSE instr(l.names, ',' || o.op || ',') = 0 END
),
operations (side, place, what, value, floor) AS (
    SELECT side, place, 'allocations', allocs, 10 FROM turned
    UNION ALL SELECT side, place, 'allocated-bytes', alloc_bytes, 1024 FROM turned
    UNION ALL SELECT side, place, 'command-bytes', bytes, 64 FROM turned
    UNION ALL SELECT side, place, 'changed nodes', changed, 1 FROM updates
    UNION ALL SELECT u.side, u.place, w.op, w.count, 1 FROM updates AS u JOIN main.sync_work AS w ON w.sync_id = u.sync_id
        WHERE u.side = 'a' AND w.op NOT IN ('command-bytes', 'roc-turn') AND w.op NOT IN (SELECT op FROM gaps)
    UNION ALL SELECT u.side, u.place, w.op, w.count, 1 FROM updates AS u JOIN other.sync_work AS w ON w.sync_id = u.sync_id
        WHERE u.side = 'b' AND w.op NOT IN ('command-bytes', 'roc-turn') AND w.op NOT IN (SELECT op FROM gaps)
),
-- Effects finish in any order, so the answers of one kind are counted
-- together. Another order moves work from one answer to another, and one
-- answer's work can depend on those before it, so then all are one group.
counts (place, what, floor, room, a, b) AS (
    SELECT CASE WHEN t.answers IS NOT NULL AND (SELECT differ FROM arrivals) THEN 'all effect-answers' ELSE COALESCE(t.answers, o.place) END AS shown,
        o.what, o.floor, CASE WHEN t.answers IS NOT NULL AND (SELECT differ FROM arrivals) THEN 20 ELSE 11 END,
        SUM(CASE o.side WHEN 'a' THEN o.value ELSE 0 END), SUM(CASE o.side WHEN 'b' THEN o.value ELSE 0 END)
    FROM operations AS o JOIN turned AS t ON t.place = o.place AND t.side = o.side GROUP BY shown, o.what, o.floor
),
answer_counts AS (
    SELECT t.side, w.what, w.floor, COALESCE(SUM(o.value), 0) AS value
    FROM turned AS t
    JOIN (SELECT DISTINCT what, floor FROM operations) AS w
    LEFT JOIN operations AS o ON o.side = t.side AND o.place = t.place AND o.what = w.what
    WHERE t.answers IS NOT NULL AND (SELECT differ FROM arrivals)
    GROUP BY t.side, t.place, w.what, w.floor
),
-- Work that every answer gained raises each of them in any order, so compare
-- the smallest answer with the smallest, the next with the next, and so on.
-- Another order alone moves work between answers. It raises only a few of
-- them, or it raises most while the sum stays or falls.
-- Bytes differ: what an answer copies depends on those before it, so another
-- order changes their sum too. Only a rise of every answer is then work.
ranked (what, floor, a, b, answers, a_sum, b_sum) AS (
    SELECT what, floor, MAX(CASE side WHEN 'a' THEN value END), MAX(CASE side WHEN 'b' THEN value END),
        COUNT(*) OVER (PARTITION BY what),
        SUM(MAX(CASE side WHEN 'a' THEN value END)) OVER (PARTITION BY what), SUM(MAX(CASE side WHEN 'b' THEN value END)) OVER (PARTITION BY what)
    FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY side, what ORDER BY value) AS nth FROM answer_counts)
    GROUP BY what, floor, nth
),
most (what, floor, a, b) AS (
    SELECT what, floor, SUM(a), SUM(b) FROM ranked WHERE (b * 10 > a * 11 OR what = 'allocated-bytes') AND b - a >= floor AND b_sum * 10 > a_sum * 11
    GROUP BY what, floor, answers HAVING CASE what WHEN 'allocated-bytes' THEN COUNT(*) = answers ELSE COUNT(*) * 2 > answers END
),
-- Jobs run beside each other, so those of one task are counted together.
jobs (task, what, floor, a_jobs, b_jobs, a, b) AS (
    SELECT task, what, CASE WHEN what LIKE '%bytes' THEN 1024 ELSE 10 END, SUM(side = 'a' AND ran), SUM(side = 'b' AND ran), SUM(CASE side WHEN 'a' THEN calls ELSE 0 END), SUM(CASE side WHEN 'b' THEN calls ELSE 0 END)
    FROM (
        SELECT 'a' AS side, task, 'allocations' AS what, 1 AS ran, alloc_calls AS calls FROM main.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'b', task, 'allocations', 1, alloc_calls FROM other.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'a', task, 'allocated-bytes', 1, alloc_bytes FROM main.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'b', task, 'allocated-bytes', 1, alloc_bytes FROM other.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'a', task, 'preparation allocations', prepare_alloc_calls > 0, prepare_alloc_calls FROM main.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'b', task, 'preparation allocations', prepare_alloc_calls > 0, prepare_alloc_calls FROM other.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'a', task, 'preparation allocated-bytes', prepare_alloc_calls > 0, prepare_alloc_bytes FROM main.worker_jobs WHERE outcome = 'ok'
        UNION ALL SELECT 'b', task, 'preparation allocated-bytes', prepare_alloc_calls > 0, prepare_alloc_bytes FROM other.worker_jobs WHERE outcome = 'ok'
    ) GROUP BY task, what
),
openings AS (
    SELECT DISTINCT place FROM updates WHERE side = 'b' AND opens
),
pairs AS MATERIALIZED (
    SELECT place, MAX(CASE side WHEN 'b' THEN id END) AS b_id,
        SUM(CASE side WHEN 'a' THEN total ELSE 0 END) AS a_total, SUM(CASE side WHEN 'b' THEN total ELSE 0 END) AS b_total,
        SUM(CASE side WHEN 'a' THEN engine ELSE 0 END) AS a_engine, SUM(CASE side WHEN 'b' THEN engine ELSE 0 END) AS b_engine,
        MAX(CASE side WHEN 'a' THEN rest END) AS a_rest, MAX(CASE side WHEN 'b' THEN rest END) AS b_rest,
        MAX(kind = 'mount' OR (place IN openings)) AS opens
    FROM turned GROUP BY place HAVING COUNT(*) = 2
),
-- A mount or a turn that opens a window has 100 ms, another turn 16 ms with
-- 10 ms of it for the engine. The rest of a turn's tick has 100 ms.
times (place, turn_id, what, a, b, target) AS (
    SELECT place, b_id, CASE WHEN opens THEN 'mount or window' ELSE 'whole turn' END, a_total, b_total, CASE WHEN opens THEN 100000000 ELSE 16000000 END FROM pairs
    UNION ALL
    SELECT place, b_id, 'engine and Roc', a_engine, b_engine, 10000000 FROM pairs WHERE NOT opens
    UNION ALL
    SELECT place, b_id, 'main thread', a_rest, b_rest, 100000000 FROM pairs WHERE a_rest IS NOT NULL AND b_rest IS NOT NULL
),
report (verdict, change, place, turn_id, what, before, after, rank, ratio) AS (
    SELECT 'not comparable', NULL, NULL, NULL, reason, NULL, NULL, 0, NULL FROM unlike
    UNION ALL
    SELECT 'fails', 'more work', c.place, p.b_id, c.what, c.a, c.b, 1, 1.0 * c.b / MAX(c.a, c.floor)
    FROM counts AS c LEFT JOIN pairs AS p ON p.place = c.place
    WHERE c.b * 10 > CASE c.room WHEN 20 THEN MAX(c.a, c.floor) ELSE c.a END * c.room AND c.b - c.a >= c.floor AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', 'more work', 'most effect-answers', NULL, what, a, b, 1, 1.0 * b / MAX(a, floor)
    FROM most WHERE NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', 'more work', 'jobs of ' || task, NULL, what, a, b, 1, 1.0 * b / MAX(a, floor)
    FROM jobs WHERE a_jobs = b_jobs AND b * 10 > a * 11 AND b - a >= floor AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'look', 'other jobs', 'jobs of ' || task, NULL, what || ', by number of jobs', a_jobs, b_jobs, 4, NULL
    FROM jobs WHERE a_jobs <> b_jobs AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'fails', CASE WHEN a <= target THEN 'new miss' ELSE 'slower' END, place, turn_id, what, ROUND(a / 1000000.0, 1), ROUND(b / 1000000.0, 1), 2, 1.0 * b / MAX(a, 1)
    FROM times WHERE b >= 2 * target AND (a <= target OR b > 2 * a) AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'known', 'still slow', place, turn_id, what, ROUND(a / 1000000.0, 1), ROUND(b / 1000000.0, 1), 3, 1.0 * b / a
    FROM times WHERE a >= 2 * target AND b >= 2 * target AND b <= 10 * target AND b * 4 <= a * 5 AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'look', 'other order', 'all effect-answers', NULL, 'compared as one group', NULL, NULL, 4, NULL
    FROM arrivals WHERE differ AND NOT EXISTS (SELECT 1 FROM unlike)
    UNION ALL
    SELECT 'look', 'other counters', 'every update', NULL, what, NULL, NULL, 4, NULL
    FROM (SELECT group_concat(what, ', ') AS what FROM (SELECT op || ' (' || gap || ')' AS what FROM gaps WHERE op NOT IN ('command-bytes', 'roc-turn') ORDER BY op))
    WHERE what IS NOT NULL AND NOT EXISTS (SELECT 1 FROM unlike)
)
SELECT e.evidence_status, e.evidence_reason, r.verdict, r.change, r.place, r.turn_id, r.what, r.before, r.after
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.rank, r.ratio DESC, r.turn_id, r.what;
