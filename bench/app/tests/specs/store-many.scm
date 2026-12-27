; 5, 10 and 20 files of 64 KiB. The page stores them at once, and then a job
; one after another. Each costs the page its answer, and none is copied. The
; host opens each new file. The job wakes the main thread when it starts and when
; it answers, and not for each file.
(test "store-many"
  (setup
    (local-storage "bench-scenario" "store-many")
    (sizes "bench-size" 5 10 20))
  (steps
    (click (button "Build"))
    (await-work)
    (expect-visible (text "Built"))
    (click (button "Store all"))
    (await-work)
    (expect-growth linear)
    (expect-work (file-read-bytes = 0) (view-create = 0))
    (expect-visible (text "All stored"))
    (mark-metrics)
    (click (button "Store in a job"))
    (await-work)
    (expect-growth linear)
    (expect-work (file-read-bytes = 0) (view-create = 0) (main-wake = 2))
    (expect-visible (text "Stored in a job"))
    (expect-metric-delta turns 2)))
