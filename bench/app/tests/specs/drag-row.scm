; To drag one row draws no other row again. The table copies the list of its parts,
; half a byte for each row, so the bytes grow a little with the table.
(test "drag-row"
  (setup
    (local-storage "bench-scenario" "drag-row")
    (sizes "bench-size" 8000 32000 128000))
  (steps
    (expect-visible (within (list-row 5) (text "Item 4")))
    (mark-metrics)
    (drag-row (list-row 5) (before (list-row 2)))
    (expect-growth linear)
    (expect-visible (within (list-row 2) (text "Item 4")))
    (expect-metric-delta-at-most turns 3)
    (expect-metric-delta-at-most rows_created 2)
    (expect-metric-delta-at-most rows_removed 2)))
