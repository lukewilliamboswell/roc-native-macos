; Many jobs say at once how far they have come. The page has the newest of each, and all
; of them share a turn.
(test "reporters"
  (setup
    (local-storage "bench-scenario" "reporters")
    (worker-pool 4)
    (hold-answers)
    (sizes "bench-size" 8 32 128))
  (steps
    (click (button "Open"))
    (expect-growth linear)
    (advance-time 100)
    (expect-growth linear (main-wake <= 3 :times size))
    (expect-work (roc-turn = 1) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 1"))
    (advance-time 100)
    (expect-growth linear (main-wake <= 3 :times size))
    (expect-work (roc-turn = 1) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 2"))
    (advance-time 100)
    (expect-growth linear (main-wake <= 3 :times size))
    (expect-work (roc-turn = 1) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 3"))
    ; This is still the step above, so its counts are here again.
    (await-work)
    (expect-growth linear (main-wake <= 3 :times size))
    (expect-work (roc-turn = 2) (view-create = 0) (attr-apply <= 2))
    (expect-visible (text "Quarter 4"))
    (expect-visible (text "All answered"))))
