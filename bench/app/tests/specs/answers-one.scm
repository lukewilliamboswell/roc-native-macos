; A spec gives one of many held answers out of its order. The page has the work of one
; answer, however many stay held, so its allocations have one bound for all sizes.
; `advance-time` waits until every job has ended.
; Jobs that end close together share a wake of the main thread.
(test "answers-one"
  (setup
    (local-storage "bench-scenario" "answers")
    (worker-pool 8)
    (hold-answers)
    (sizes "bench-size" 32 128 512))
  (steps
    (click (button "Open"))
    (advance-time 0)
    (mark-metrics)
    (await-work 32)
    (expect-allocations-at-most :dev 43)
    (expect-growth linear (main-wake <= 1 :times size))
    (expect-work (roc-turn = 1))
    (await-work)
    (expect-visible (text "All answered"))))
