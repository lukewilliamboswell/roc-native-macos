-- findings.sql: what would a person notice as slow, and which updates did
-- more work than their change needed?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/findings.sql
--
-- verdict   fails     a freeze, or native work out of proportion to its
--                     change. Find the cause and fix it.
--           accepted  a freeze within a limit of its spec
--           look      worth a look, but nothing fails
--           unneeded  a limit whose freeze is gone, so remove it
-- finding   freeze  over ten times the target: the app looks stuck
--           miss    over the target: a person may notice the delay
--           work    native operations out of proportion to the change
--           limit   a limit that nothing needs
-- place     The turn, in the order the app ran them: 'event 3' is its third
--           event and 'mount 2' its first reload. Look turn_id up in turns.
-- measured  What took the time, against its target:
--             engine and Roc     10 ms, one turn before the window changes
--             whole turn         16 ms, a frame at 60 Hz with its update
--             mount or window   100 ms, a mount, or a turn opening a window
--             main thread       100 ms, a tick, less a turn listed above
--             outside the app  1000 ms, a run loop pass without its ticks
-- mostly    The part that took longest, and part_ms its time.
--
-- An empty report with complete evidence is a good result. A busy Mac makes
-- every time longer, so record a freeze or a miss again before you act on
-- it. A lost or partial family can hide a finding. Work is judged only in a
-- recording made with the sentry.
--
-- The recording of a spec holds the limits that the spec accepts, in
-- spec_rules. A limit covers one measure of one turn, and nothing outside the
-- app. most is the largest multiple of the target it accepts.

WITH
wanted (family) AS (VALUES ('ticks'), ('turns'), ('syncs'), ('findings'), ('spec_rules')),
evidence AS (
    SELECT
        -- Without the sentry there are no work rows, and times are still known.
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial') AND w.family <> 'findings') > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
limits (place, measure, most) AS (
    SELECT place, measure, most FROM spec_rules WHERE rule = 'limit' AND place NOT LIKE 'growth %'
),
-- A nested run loop suspends the tick that started it.
named AS MATERIALIZED (
    SELECT t.id, t.tick_id, t.kind, t.start_ns, t.end_ns, t.engine_ns, t.apply_ns, t.alloc_calls, t.command_bytes,
        t.kind || ' ' || ROW_NUMBER() OVER (PARTITION BY t.kind ORDER BY t.start_ns, t.id) AS place,
        MAX(t.end_ns - t.start_ns - CASE WHEN k.turns = 1 THEN k.suspended_ns ELSE 0 END, 0) AS total,
        ROW_NUMBER() OVER (PARTITION BY t.tick_id ORDER BY t.start_ns, t.id) AS nth_in_tick,
        ROW_NUMBER() OVER (ORDER BY t.start_ns, t.id) AS nth
    FROM turns AS t JOIN ticks AS k ON k.id = t.tick_id
),
-- An update belongs to the last turn of its tick that started before it.
-- One pass in time order finds that turn even in a tick of many thousands.
timeline (tick_id, start_ns, is_sync, id, nth) AS (
    SELECT tick_id, start_ns, 0, id, nth FROM named
    UNION ALL SELECT tick_id, start_ns, 1, id, NULL FROM syncs
),
owners AS MATERIALIZED (
    SELECT id AS sync_id, is_sync,
        MAX(nth) OVER (PARTITION BY tick_id ORDER BY start_ns, is_sync, id ROWS UNBOUNDED PRECEDING) AS nth
    FROM timeline
),
updates AS MATERIALIZED (
    SELECT o.nth, s.id, s.layout_ns, s.arrange_ns, s.end_ns,
        MIN(s.id) OVER (PARTITION BY s.window_id) = s.id AS opens,
        ROW_NUMBER() OVER (PARTITION BY o.nth ORDER BY s.end_ns - s.start_ns DESC, s.id) AS longest
    FROM owners AS o JOIN syncs AS s ON s.id = o.sync_id WHERE o.is_sync = 1
),
updated AS MATERIALIZED (
    SELECT n.nth, SUM(u.layout_ns) AS layout, SUM(u.arrange_ns) AS arrange, MAX(u.opens) AS opens,
        MIN(CASE u.longest WHEN 1 THEN u.id END) AS sync_id
    FROM updates AS u JOIN named AS n ON n.nth = u.nth WHERE u.end_ns <= n.end_ns GROUP BY n.nth
),
long_turns AS (
    SELECT n.*, COALESCE(u.layout, 0) AS layout, COALESCE(u.arrange, 0) AS arrange, u.sync_id,
        n.kind = 'mount' OR COALESCE(u.opens, 0) AS opens
    FROM named AS n LEFT JOIN updated AS u ON u.nth = n.nth WHERE n.total > 10000000
),
-- One row a turn: the measure furthest over its own target.
judged_turns AS MATERIALIZED (
    SELECT *,
        CASE WHEN opens THEN 'mount or window' WHEN engine_ns * 16 > total * 10 THEN 'engine and Roc' ELSE 'whole turn' END AS measured,
        CASE WHEN opens THEN total WHEN engine_ns * 16 > total * 10 THEN engine_ns ELSE total END AS took,
        CASE WHEN opens THEN 100000000 WHEN engine_ns * 16 > total * 10 THEN 10000000 ELSE 16000000 END AS target
    FROM long_turns
),
parts (id, part, ns) AS (
    SELECT id, 'engine and Roc', engine_ns FROM judged_turns
    UNION ALL SELECT id, 'applying commands', apply_ns FROM judged_turns
    UNION ALL SELECT id, 'layout', layout FROM judged_turns
    UNION ALL SELECT id, 'arranging views', arrange FROM judged_turns
    UNION ALL SELECT id, 'the rest of the turn', total - engine_ns - apply_ns - layout - arrange FROM judged_turns
),
largest AS MATERIALIZED (
    SELECT id, part, ns FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC, part) AS rn FROM parts) WHERE rn = 1
),
-- A slow turn is judged above, so a tick answers only for the rest.
judged_ticks AS MATERIALIZED (
    SELECT tick_id, MAX(total) AS total FROM judged_turns WHERE took > target GROUP BY tick_id
),
long_ticks AS MATERIALIZED (
    SELECT * FROM (
        SELECT k.*, k.end_ns - k.start_ns - k.suspended_ns - COALESCE(j.total, 0) AS took,
            n.place AS first_place, n.id AS first_turn,
            ROW_NUMBER() OVER (PARTITION BY k.kind ORDER BY k.start_ns, k.id) AS nth
        FROM ticks AS k
        LEFT JOIN judged_ticks AS j ON j.tick_id = k.id
        LEFT JOIN named AS n ON n.tick_id = k.id AND n.nth_in_tick = 1
        WHERE k.kind <> 'poll'
    ) WHERE took > 100000000
),
tick_parts (id, part, ns) AS (
    SELECT id, 'engine and Roc', turn_ns FROM long_ticks
    UNION ALL SELECT id, 'applying commands', apply_ns FROM long_ticks
    UNION ALL SELECT id, 'updating windows', sync_ns FROM long_ticks
    UNION ALL SELECT id, 'drawing', paint_ns FROM long_ticks
),
largest_tick AS MATERIALIZED (
    SELECT id, part, ns FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC, part) AS rn FROM tick_parts) WHERE rn = 1
),
-- The longest tick bounds how far back one that overlaps a pass can start.
longest (ns) AS (SELECT MAX(end_ns - start_ns) FROM ticks WHERE kind <> 'poll'),
long_passes AS MATERIALIZED (
    SELECT p.id, p.end_ns, p.end_ns - p.start_ns - COALESCE((
        SELECT SUM(MIN(t.end_ns, p.end_ns) - MAX(t.start_ns, p.start_ns)) FROM ticks AS t
        WHERE t.start_ns < p.end_ns AND t.start_ns >= p.start_ns - (SELECT ns FROM longest) AND t.end_ns > p.start_ns
          AND t.kind <> 'poll' AND t.thread_id = p.thread_id AND t.run_loop_id = p.run_loop_id), 0) AS took
    FROM ticks AS p WHERE p.kind = 'poll' AND p.end_ns - p.start_ns > 1000000000
),
before_passes (pass_id, nth) AS MATERIALIZED (
    SELECT pass_id, MAX(nth) OVER (ORDER BY at_ns, pass_id IS NULL ROWS UNBOUNDED PRECEDING) FROM (
        SELECT NULL AS pass_id, nth, start_ns AS at_ns FROM named
        UNION ALL SELECT id, NULL, end_ns FROM long_passes
    )
),
timed (at_place, place, turn_id, sync_id, measured, took, target, mostly, part_ns, detail) AS MATERIALIZED (
    SELECT j.place, j.place, j.id, j.sync_id, j.measured, j.took, j.target, l.part, l.ns,
        j.alloc_calls || ' allocations, ' || j.command_bytes || ' command bytes'
            || COALESCE((SELECT ', ' || s.changed || ' changed nodes, first '
                || CASE WHEN instr(s.changed_paths, char(10)) > 0 THEN substr(s.changed_paths, 1, instr(s.changed_paths, char(10)) - 1) ELSE s.changed_paths END
                FROM syncs AS s WHERE s.id = j.sync_id), '')
    FROM judged_turns AS j JOIN largest AS l USING (id) WHERE j.took > j.target
    UNION ALL
    SELECT first_place, kind || COALESCE(' tick at ' || first_place, ' tick ' || nth), first_turn, NULL, 'main thread', took, 100000000, l.part, l.ns,
        turns || ' turns, ' || alloc_calls || ' allocations, ' || command_bytes || ' command bytes'
    FROM long_ticks JOIN largest_tick AS l USING (id)
    UNION ALL
    -- No place, so that a limit of the turn before cannot accept it.
    SELECT NULL, 'run loop after ' || COALESCE(n.place, 'the start'), n.id, NULL, 'outside the app', p.took, 1000000000, 'AppKit and system', p.took, 'run loop pass ' || p.id
    FROM long_passes AS p JOIN before_passes AS b ON b.pass_id = p.id LEFT JOIN named AS n ON n.nth = b.nth WHERE p.took > 1000000000
),
-- A person waits as long for a second outside the app as for one within it.
judged AS (
    SELECT t.*, l.most, t.took > t.target * CASE t.measured WHEN 'outside the app' THEN 1 ELSE 10 END AS froze
    FROM timed AS t LEFT JOIN limits AS l ON l.place = t.at_place AND l.measure = replace(lower(t.measured), ' ', '-')
),
report (verdict, finding, place, turn_id, sync_id, measured, value, target, times_target, mostly, part_ms, detail, rank) AS (
    SELECT CASE WHEN NOT froze THEN 'look' WHEN took <= most * target THEN 'accepted' ELSE 'fails' END,
        CASE WHEN froze THEN 'freeze' ELSE 'miss' END, place, turn_id, sync_id, measured,
        ROUND(took / 1000000.0, 1) || ' ms', target / 1000000 || ' ms', ROUND(1.0 * took / target, 1), mostly, ROUND(part_ns / 1000000.0, 1),
        CASE WHEN froze AND took > most * target THEN 'over its limit of ' || most || ' times the target, ' ELSE '' END || replace(detail, char(9), ' '),
        CASE WHEN NOT froze THEN 3 WHEN took <= most * target THEN 2 ELSE 0 END
    FROM judged
    UNION ALL
    SELECT CASE f.kind WHEN 'per-node' THEN 'fails' ELSE 'look' END, 'work', COALESCE(n.place, 'sync ' || s.id), n.id, s.id,
        f.op, f.value, f.per_node, ROUND(1.0 * f.value / NULLIF(f.per_node, 0), 1), f.kind, NULL,
        s.changed || ' changed nodes, first '
            || replace(CASE WHEN instr(s.changed_paths, char(10)) > 0 THEN substr(s.changed_paths, 1, instr(s.changed_paths, char(10)) - 1) ELSE s.changed_paths END, char(9), ' '), 1
    FROM findings AS f JOIN syncs AS s ON s.id = f.sync_id
    LEFT JOIN updates AS u ON u.id = s.id LEFT JOIN named AS n ON n.nth = u.nth
    WHERE f.kind <> 'slow'
    UNION ALL
    -- Half a freeze leaves room for a faster Mac or a quiet moment.
    SELECT 'unneeded', 'limit', l.place, NULL, NULL, replace(l.measure, '-', ' '), NULL, NULL, NULL, NULL, NULL, 'no longer near a freeze, so remove its limit', 4
    FROM limits AS l WHERE NOT EXISTS (
        SELECT 1 FROM judged AS j WHERE j.at_place = l.place AND replace(lower(j.measured), ' ', '-') = l.measure AND (j.froze OR j.took > 5 * j.target))
)
SELECT e.evidence_status, e.evidence_reason, r.verdict, r.finding, r.place, r.turn_id, r.sync_id, r.measured, r.value, r.target,
    r.times_target, r.mostly, r.part_ms, r.detail
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.rank, r.times_target DESC, r.turn_id;
