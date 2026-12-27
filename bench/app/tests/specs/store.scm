; A file of 1.5, 3.75 and 15 MiB, in blocks of 64 KiB. The host works off the
; main thread, so storing it costs the page its answer and not its bytes. It
; clones a whole file and copies a part. The sizes take the same bytes in the
; job's input, so only the file grows.
(test "store"
  (setup
    (local-storage "bench-scenario" "store")
    (sizes "bench-size" 24 60 240))
  (steps
    (click (button "Build"))
    (await-work)
    (expect-growth constant)
    (expect-visible (text "Built"))
    (mark-metrics)
    (click (button "Store"))
    (await-work)
    (expect-growth constant)
    (expect-work (file-read-bytes = 0) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Stored"))
    (expect-metric-delta turns 2)
    (expect-metric-delta-at-most patches_emitted 1)
    (expect-metric-delta-at-most derived_calls_into_roc 8)
    (click (button "Store a part"))
    (await-work)
    (expect-growth linear)
    (expect-work (file-read-bytes >= 1572863) (roc-turn = 2) (command-bytes <= 128) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Stored"))))
