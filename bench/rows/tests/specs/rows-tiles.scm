; A collection with 200,000 entries mounts one engine window.
(test "resize a windowed tile collection"
  (setup
    (local-storage "rows-n" "200000")
    (local-storage "rows-list" "tiles"))
  (steps
    (expect-metric-delta-at-most rows_created 150)
    (expect-work (row-materialize >= 1) (row-materialize <= 150))
    (expect-visible (within (tiles "Benchmark tiles") (tile "alpha alpha 0")))
    (mark-metrics)
    (window-size 1200 440)
    (expect-metric-delta-at-most turns 1)
    (expect-metric-delta-at-most rows_created 150)
    (scroll (tiles 1) 199999)
    (expect-visible (tile 200000))
    (select (tile 200000))
    (expect-selected (tile 200000) true)))
