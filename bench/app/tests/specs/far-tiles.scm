; Tiles far down a collection are made when they come into sight.
(test "far-tiles"
  (setup
    (local-storage "bench-scenario" "tiles")
    (local-storage "bench-size" "64000"))
  (steps
    (mark-metrics)
    (scroll (tiles 1) 63999)
    (expect-work (row-materialize >= 1) (row-materialize <= 150))
    (expect-metric-delta-at-most rows_created 150)
    (expect-visible (tile "Item 63999"))
    (select (tile 64000))
    (expect-selected (tile 64000) true)
    (scroll (tiles 1) 32000)
    (expect-visible (tile "Item 32000"))
    (expect-metric-delta-at-most rows_created 300)))
