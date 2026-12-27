; One job streams its updates. The page has them in a few turns, and one more
; update costs the same however many came before it.
(test "stream"
  (setup
    (local-storage "bench-scenario" "stream")
    (worker-pool 1)
    (hold-answers)
    (sizes "bench-size" 1024 4096 16384))
  (steps
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "All came"))
    (advance-time 60000)
    (await-work)
    (expect-growth constant)
    (expect-visible (text "One more came of each"))
    ; A job's own work counts in the step in which the page takes its
    ; answer.
    (advance-time 60000)
    (await-work)
    (expect-growth linear)
    (expect-visible (text "One more came of each"))))
