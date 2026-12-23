-- Compare the public event stream to the private transition stream. One request
-- writes both in one order, whichever thread it is on, so compare them by its
-- ordinals. Two requests on two threads have no common order.
WITH arguments AS (
    SELECT seq, instance, action, thread_id, turn_id,
           CAST(substr(args, 1, instr(args, ' ') - 1) AS INTEGER) AS effect_id,
           substr(args, instr(args, ' ') + 1) AS rest
      FROM transitions
     WHERE model = 'effect_records' AND kind = 'step'
), trace AS (
    SELECT *, CAST(substr(rest, 1, instr(rest, ' ') - 1) AS INTEGER) AS kind,
           CAST(substr(rest, instr(rest, ' ') + 1) AS INTEGER) AS code,
           max(action IN ('complete', 'finishHttp', 'workerReplied', 'timedOut')) OVER (
               PARTITION BY instance ORDER BY seq ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
           ) AS answered
      FROM arguments
), public_events AS (
    SELECT *, CASE action
               WHEN 'wait' THEN 'waiting'
               WHEN 'effect' THEN 'requested'
               WHEN 'startWork' THEN 'queued'
               WHEN 'post' THEN 'started'
               WHEN 'progress' THEN 'progress'
               WHEN 'finishHttp' THEN 'completed'
               WHEN 'complete' THEN 'completed'
               WHEN 'workerReplied' THEN 'completed'
               WHEN 'timedOut' THEN 'timed-out'
               WHEN 'cancelEffect' THEN CASE WHEN coalesce(answered, 0) = 0 THEN 'cancelled' END
               WHEN 'teardownEffects' THEN CASE WHEN coalesce(answered, 0) = 0 THEN 'cancelled' END
               WHEN 'send' THEN 'delivered'
           END AS event
      FROM trace
), expected AS (
    SELECT row_number() OVER (PARTITION BY instance ORDER BY seq) AS ordinal,
           instance, seq, effect_id, kind, event, thread_id,
           CASE WHEN event IN ('waiting', 'requested', 'delivered') THEN turn_id ELSE 0 END AS turn_id,
           CASE WHEN event IN ('completed', 'timed-out', 'cancelled') THEN
               CASE code WHEN 0 THEN 'ok' WHEN 1 THEN 'cancelled' WHEN 2 THEN 'timeout'
                         WHEN 3 THEN 'failed' WHEN 4 THEN 'lost-crash' WHEN 5 THEN 'lost-memory' END
           END AS outcome
      FROM public_events WHERE event IS NOT NULL
), actual AS (
    SELECT row_number() OVER (PARTITION BY request ORDER BY id) AS ordinal, 'effect-' || request AS instance, * FROM effects
)
SELECT 'Missing or different effect row for transition ' || e.seq
  FROM expected e LEFT JOIN actual a USING (instance, ordinal)
 WHERE a.id IS NULL OR
       (a.effect_id, a.kind, a.event, a.thread_id, a.turn_id, a.outcome)
            IS NOT (e.effect_id, e.kind, e.event, e.thread_id, e.turn_id, e.outcome)
UNION ALL
SELECT 'Unexpected effect row ' || a.id
  FROM actual a LEFT JOIN expected e USING (instance, ordinal)
 WHERE e.seq IS NULL
UNION ALL
SELECT 'Unexpected thread for effect transition ' || r.seq
  FROM trace r LEFT JOIN threads h ON h.id = r.thread_id
 WHERE h.id IS NULL OR (r.action = 'resultPosted' OR (r.action = 'post' AND r.kind NOT IN (8, 184))) = (h.role = 'ui')
UNION ALL
SELECT 'Missing request turn for effect transition ' || r.seq
  FROM expected r LEFT JOIN turns t ON t.id = r.turn_id
 WHERE r.event IN ('waiting', 'requested') AND t.id IS NULL
UNION ALL
SELECT 'Missing or early answer turn for effect transition ' || r.seq
  FROM expected r
  JOIN expected prior ON prior.instance = r.instance AND prior.event IN ('completed', 'timed-out')
  JOIN actual terminal ON terminal.instance = prior.instance AND terminal.ordinal = prior.ordinal
  LEFT JOIN turns t ON t.id = r.turn_id
 WHERE r.event = 'delivered'
   AND (t.id IS NULL OR t.node <> 4294967295 OR t.kind <> 'effect-answer' OR t.handler <> t.effect_id
        OR (t.answers = 1 AND t.effect_id <> r.effect_id) OR t.answers < 1 OR t.start_ns < terminal.ts_ns)
UNION ALL
SELECT 'Missing effect request for worker job ' || w.id
  FROM worker_jobs w
  LEFT JOIN trace r ON r.instance = 'effect-' || w.id AND r.action = 'effect'
 WHERE r.seq IS NULL OR r.kind NOT IN (8, 184) OR r.effect_id <> w.effect_id
LIMIT 1;
