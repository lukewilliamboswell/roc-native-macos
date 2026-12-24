; The main thread takes the pictures of a paste at once, and another writes them. The page
; hears of them in one turn.
(test "pictures"
  (setup
    (local-storage "bench-scenario" "files")
    (sizes "bench-size" 16 256 4000))
  (steps
    (copy-pictures "tests/fixtures/point.png" :times size)
    (mark-metrics)
    (press "cmd+v")
    (expect-growth linear)
    (expect-work (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "All held"))
    (expect-metric-delta turns 1)))
