-- The first terminal transition writes the row. Later callbacks can arrive
-- but cannot fill any fields left NULL when the surface or capture closed.
WITH trace AS (
    SELECT seq, instance, kind, action, thread_id,
           CAST(substr(args, 1, instr(args, ' ') - 1) AS INTEGER) AS id,
           CAST(substr(args, instr(args, ' ') + 1) AS INTEGER) AS surface_id
      FROM transitions
     WHERE model = 'frame_records'
), arrivals AS (
    SELECT *,
           max(action IN ('presented', 'noDrawable')) OVER arrived AS presentation_resolved,
           max(action = 'presented') OVER arrived AS presentation_delivered,
           max(action = 'gpu') OVER arrived AS gpu_delivered
      FROM trace
    WINDOW arrived AS (PARTITION BY instance ORDER BY seq ROWS UNBOUNDED PRECEDING)
), terminal AS (
    SELECT *, row_number() OVER (PARTITION BY instance ORDER BY seq) AS ordinal
      FROM arrivals
     WHERE action IN ('skippedFrame', 'retire', 'stop') OR (presentation_resolved AND gpu_delivered)
), expected AS (
    SELECT * FROM terminal WHERE ordinal = 1
)
SELECT 'Missing or different frame row for transition ' || e.seq
  FROM expected e LEFT JOIN surface_frames f ON f.id = e.id
 WHERE f.id IS NULL OR f.surface_id <> e.surface_id OR f.renderer <> 'metal' OR f.skipped <> (e.action = 'skippedFrame')
    OR (f.presented_ns IS NOT NULL AND NOT e.presentation_delivered)
    OR (f.gpu_ns IS NOT NULL AND NOT e.gpu_delivered)
UNION ALL
SELECT 'Unexpected Metal frame row ' || f.id
  FROM surface_frames f LEFT JOIN expected e ON e.id = f.id
 WHERE f.renderer = 'metal' AND e.id IS NULL
UNION ALL
SELECT 'Unexpected frame identity at transition ' || r.seq
  FROM trace r
 WHERE r.kind = 'step' AND r.instance <> 'frame-' || r.id
UNION ALL
-- Metal posts on the actual callback thread. This can be the UI thread,
-- even for only some presentations in one capture. Delivery and all other
-- frame state changes must happen on the UI thread.
SELECT 'Unexpected thread for frame transition ' || r.seq
  FROM trace r LEFT JOIN threads h ON h.id = r.thread_id
 WHERE h.id IS NULL OR (r.action NOT IN ('presentedPosted', 'gpuPosted') AND h.role <> 'ui')
LIMIT 1;
