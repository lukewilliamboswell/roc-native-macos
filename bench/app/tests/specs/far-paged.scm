; The last of a million rows that the page never holds, and a range over all.
(test "far-paged"
  (setup
    (local-storage "bench-scenario" "paged")
    (local-storage "bench-size" "1000000"))
  (steps
    (select (list-row 1))
    (mark-metrics)
    (scroll (list 1) 999999)
    (expect-visible (text "Item 999999"))
    (expect-metric-delta-at-most rows_created 150)
    (mark-metrics)
    (select (list-row 1000000) :shift)
    (expect-visible (text "1000000 selected"))
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 100)
    (expect-allocations-at-most 350 :dev 350)
    (expect-allocated-bytes-at-most 90000 :dev 90000)))
