; 200000 rows (rows-2000.scm and rows-200000.scm differ only in the rows): the
; windowed list draws one window of them, a tick writing three rows costs
; those rows alone. A selection change updates the old and new highlights
; and the summary, with the same allocation limit at 200,000 rows as at 2,000.
; Work or allocations that grow with the table fail.
(test "rows-200000"
  (setup
    (local-storage "rows-n" "200000"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (toggle (checkbox "Tick"))
    (expect-interval 100 1)
    (mark-metrics)
    (tick-interval 100)
    (tick-interval 100)
    (tick-interval 100)
    (tick-interval 100)
    (tick-interval 100)
    (expect-metric-delta turns 5)
    (expect-metric-delta rows_created 0)
    (expect-metric-delta-at-most rows_updated 15)
    (expect-metric-delta-at-most derived_calls_into_roc 80)
    (expect-metric-delta-at-most patches_emitted 15)
    (expect-allocations-at-most 81)
    (expect-allocated-bytes-at-most 25187)
    (toggle (checkbox "Tick"))
    (expect-interval 100 0)
    (select (list-row 1))
    (mark-metrics)
    (select (list-row 3))
    (expect-selected (list-row 1) false)
    (expect-selected (list-row 3) true)
    (expect-metric-delta turns 1)
    (expect-allocations-at-most 14)
    (expect-metric-delta-at-most derived_calls_into_roc 5)
    (expect-metric-delta-at-most patches_emitted 3)))
