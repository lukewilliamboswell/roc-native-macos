; Rows far down a column table are made when they come into sight.
(test "far-table"
  (setup
    (local-storage "bench-scenario" "table")
    (local-storage "bench-size" "64000"))
  (steps
    (mark-metrics)
    (scroll (list 1) 63999)
    (expect-work (row-materialize >= 1) (row-materialize <= 150))
    (expect-metric-delta-at-most rows_created 150)
    (expect-visible (text "Item 63999"))
    (select (list-row 64000))
    (expect-selected (list-row 64000) true)
    (scroll (list 1) 32000)
    (expect-visible (text "Item 32000"))
    (expect-metric-delta-at-most rows_created 300)))
