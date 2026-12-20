-- Ported from roc-native-windows (Copyright © 2026 Luke Boswell, UPL 1.0).

-- slow_ticks.sql: which UI-thread ticks were slowest, where did their time
-- go, and which Roc turn ran longest in each?
--
--   sqlite3 -readonly -header -column cap.db < observatory/queries/slow_ticks.sql
--
-- On macOS, apply_ns already excludes sync_ns, and layout is inside sync.
-- Layout and arrangement are included in sync. Paint spans the whole
-- display tick, which may contain turns. The slowest turn names the
-- node and handler IDs the app assigned to the event.

WITH
wanted (family) AS (VALUES ('ticks'), ('turns')),
evidence AS (
    SELECT
        CASE
            WHEN SUM(m.status IS NULL OR m.status NOT IN ('complete', 'partial')) > 0 THEN 'not known'
            WHEN SUM(m.status = 'partial') > 0 THEN 'partial: ' || SUM(m.omitted_events) || ' omitted'
            ELSE 'complete'
        END AS evidence_status,
        group_concat(w.family || '=' || COALESCE(m.status || CASE WHEN m.reason <> '' THEN ' (' || m.reason || ')' ELSE '' END, 'no status row'), '; ')
            || CASE WHEN NOT EXISTS (
                SELECT 1 FROM measurement_status WHERE family = 'paint' AND status IN ('complete', 'partial')
            ) THEN '; paint timings were not recorded' ELSE '' END
            || CASE WHEN NOT EXISTS (
                SELECT 1 FROM measurement_status
                WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
            ) THEN '; allocation totals were not recorded' ELSE '' END
            || CASE WHEN (SELECT value FROM metadata WHERE key = 'pressure') = 'wait'
             THEN '; lossless recording: timings include producer waits' ELSE '' END AS evidence_reason
    FROM wanted AS w
    LEFT JOIN measurement_status AS m ON m.family = w.family
),
slow AS (
    SELECT * FROM ticks ORDER BY end_ns - start_ns DESC, id LIMIT 20
),
split AS (
    SELECT
        id,
        end_ns - start_ns AS dur,
        turn_ns AS turn,
        apply_ns AS apply,
        MAX(sync_ns - layout_ns, 0) AS sync,
        layout_ns AS layout,
        MAX(end_ns - start_ns - turn_ns - apply_ns - sync_ns, 0) AS host_other
    FROM slow
),
phases (id, phase, ns) AS (
    SELECT id, 'turn', turn FROM split
    UNION ALL SELECT id, 'apply', apply FROM split
    UNION ALL SELECT id, 'sync', sync FROM split
    UNION ALL SELECT id, 'layout', layout FROM split
    UNION ALL SELECT id, 'host other', host_other FROM split
),
dominant AS (
    SELECT id, phase, ns FROM (
        SELECT id, phase, ns, ROW_NUMBER() OVER (PARTITION BY id ORDER BY ns DESC) AS rn FROM phases
    ) WHERE rn = 1
),
slowest_turn AS (
    SELECT tick_id, kind, node, handler, dur FROM (
        SELECT
            tick_id, kind, node, handler, end_ns - start_ns AS dur,
            ROW_NUMBER() OVER (PARTITION BY tick_id ORDER BY end_ns - start_ns DESC, id) AS rn
        FROM turns
        WHERE tick_id IN (SELECT id FROM slow)
    ) WHERE rn = 1
),
report AS (
    SELECT
        t.id AS tick_id,
        t.kind,
        ROUND(t.start_ns / 1000000.0, 2) AS start_ms,
        ROUND(s.dur / 1000000.0, 2) AS duration_ms,
        d.phase AS dominant_phase,
        ROUND(d.ns / 1000000.0, 2) AS dominant_ms,
        ROUND(s.turn / 1000000.0, 2) AS turn_ms,
        ROUND(s.apply / 1000000.0, 2) AS apply_ms,
        ROUND(s.sync / 1000000.0, 2) AS sync_ms,
        ROUND(s.layout / 1000000.0, 2) AS layout_ms,
        CASE WHEN EXISTS (
            SELECT 1 FROM measurement_status WHERE family = 'syncs' AND status IN ('complete', 'partial')
        ) THEN ROUND(t.arrange_ns / 1000000.0, 2) END AS arrange_ms,
        CASE WHEN t.paint_ns > 0 AND EXISTS (
            SELECT 1 FROM measurement_status WHERE family = 'paint' AND status IN ('complete', 'partial')
        ) THEN ROUND(t.paint_ns / 1000000.0, 2) END AS paint_ms,
        ROUND(s.host_other / 1000000.0, 2) AS host_other_ms,
        t.turns,
        t.command_bytes,
        CASE WHEN EXISTS (
            SELECT 1 FROM measurement_status
            WHERE family = 'alloc_totals' AND status IN ('complete', 'partial')
        ) THEN t.alloc_bytes END AS alloc_bytes,
        CASE WHEN st.tick_id IS NULL THEN NULL ELSE st.kind || ' ' || st.node || '/' || st.handler END AS slowest_turn,
        ROUND(st.dur / 1000000.0, 2) AS slowest_turn_ms
    FROM slow AS t
    JOIN split AS s ON s.id = t.id
    JOIN dominant AS d ON d.id = t.id
    LEFT JOIN slowest_turn AS st ON st.tick_id = t.id
)
SELECT e.evidence_status, e.evidence_reason, r.*
FROM evidence AS e
LEFT JOIN report AS r ON 1
ORDER BY r.duration_ms DESC, r.tick_id;
