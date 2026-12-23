; Selecting 50000 rows sends one event and draws none of the rows beyond the
; window. The three range specs differ only in the rows selected, so turns, rows
; or commands that grow with the selection fail. The last click replaces the
; selection and must not pay for the rows it lets go.
(test "range-50000"
  (setup
    (local-storage "bench-scenario" "table")
    (local-storage "bench-size" "200000"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (select (list-row 50000) :shift)
    (expect-work (row-materialize <= 150))
    (expect-visible (text "50000 selected"))
    (expect-selected (list-row 50000) true)
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    (expect-metric-delta-at-most patches_emitted 600)
    (mark-metrics)
    (select (list-row 49999) :command)
    (expect-visible (text "49999 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 20)
    (expect-allocations-at-most :dev 126)
    (mark-metrics)
    (select (list-row 50000))
    (expect-visible (text "1 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    (expect-metric-delta-at-most patches_emitted 600)))
