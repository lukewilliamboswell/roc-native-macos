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
    (await-work)
    (expect-visible (text "1000000 selected"))
    (expect-metric-delta-at-most rows_created 0)
    (expect-metric-delta-at-most patches_emitted 100)
    (expect-allocations-at-most :dev 323)
    (expect-allocated-bytes-at-most :dev 225369)))
