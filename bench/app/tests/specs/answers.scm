; Many jobs answer one watch while a spec holds them. Their answers share a turn
; and are drawn once.
(test "answers"
  (setup
    (local-storage "bench-scenario" "answers")
    (worker-pool 8)
    (hold-worker-replies)
    (sizes "bench-size" 32 128 512))
  (steps
    (expect-visible (text "Not all answered"))
    (click (button "Open"))
    (mark-metrics)
    (await-work)
    (expect-growth linear)
    (expect-metric-delta turns 1)
    (expect-work (layout-pass <= 2))
    (expect-visible (text "All answered"))))
