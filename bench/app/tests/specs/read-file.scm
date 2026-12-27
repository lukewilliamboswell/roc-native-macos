; Files of 256 KiB, 1 MiB and 4 MiB. A job reads one in chunks and then whole.
; Each reads it once. The page gets only two numbers, so one bound on its
; allocations holds at every size.
(test "read-file"
  (setup
    (local-storage "bench-scenario" "read-file")
    (sizes "bench-size" 4 16 64))
  (steps
    (click (button "Build"))
    (await-work)
    (expect-visible (text "Built"))
    (mark-metrics)
    (click (button "Read in chunks"))
    (await-work)
    (expect-growth linear)
    (expect-work (view-create = 0) (file-read-bytes <= 4194304))
    (expect-allocations-at-most :dev 130)
    (expect-visible (text "Every chunk arrived"))
    (expect-metric-delta turns 2)
    (mark-metrics)
    (click (button "Read whole"))
    (await-work)
    (expect-growth linear)
    (expect-work (view-create = 0) (file-read-bytes <= 4194304))
    (expect-allocations-at-most :dev 130)
    (expect-visible (text "Whole file arrived"))
    (expect-metric-delta turns 2)))
