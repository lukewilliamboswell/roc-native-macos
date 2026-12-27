; One job says how far it has come far more often than the page can show. The page has
; one report in each interval and the last one with the answer, at every size. Only
; the job's own work grows.
(test "reports"
  (setup
    (local-storage "bench-scenario" "reports")
    (worker-pool 1)
    (hold-answers)
    (sizes "bench-size" 1024 4096 16384))
  (steps
    (click (button "Open"))
    (expect-growth linear)
    (advance-time 100)
    (expect-growth linear)
    (expect-work (progress-given = 1) (roc-turn = 1) (main-wake <= 3) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 1"))
    (advance-time 100)
    (expect-growth linear)
    (expect-work (progress-given = 1) (roc-turn = 1) (main-wake <= 3) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 2"))
    (advance-time 100)
    (expect-growth linear)
    (expect-work (progress-given = 1) (roc-turn = 1) (main-wake <= 3) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 3"))
    ; This is still the step above, so its counts are here again.
    (await-work)
    (expect-growth linear)
    (expect-work (progress-given = 2) (roc-turn = 2) (main-wake <= 4) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 4"))
    (expect-visible (text "All answered"))))
