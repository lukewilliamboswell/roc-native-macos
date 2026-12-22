; Selecting 300 rows sends one event and draws none of the rows beyond the
; window. rows-many-300, rows-many and rows-many-50000 differ only in the
; rows selected, so turns, rows or commands that grow with the selection
; fail. The last click replaces the selection and must not pay for the rows
; it lets go.
(test "shift selects 300 rows"
  (setup
    (local-storage "rows-n" "200000")
    (local-storage "rows-list" "many"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (select (list-row 1))
    (expect-visible (text "1 selected"))
    (mark-metrics)
    (select (list-row 300) :shift)
    (expect-work (row-materialize <= 150))
    (expect-visible (text "300 selected"))
    (expect-selected (list-row 300) true)
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    (expect-metric-delta-at-most patches_emitted 400)
    (mark-metrics)
    (select (list-row 299) :command)
    (expect-visible (text "299 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 20)
    (expect-allocations-at-most 116)
    (mark-metrics)
    (select (list-row 300))
    (expect-visible (text "1 selected"))
    (expect-metric-delta-at-most turns 2)
    (expect-metric-delta-at-most rows_created 150)
    (expect-metric-delta-at-most rows_removed 150)
    (expect-metric-delta-at-most patches_emitted 400)))
