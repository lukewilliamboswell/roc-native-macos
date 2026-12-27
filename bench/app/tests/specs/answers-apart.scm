; Many jobs answer one watch, and each answer has a turn while the later jobs are
; still open. One worker ends them in the order in which they started.
(test "answers-apart"
  (setup
    (local-storage "bench-scenario" "answers")
    (worker-pool 1)
    (sizes "bench-size" 32 128 512))
  (steps
    (expect-visible (text "Not all answered"))
    (click (button "Open"))
    (await-work)
    (expect-growth linear)
    (expect-work (roc-turn >= 32))
    (expect-visible (text "All answered"))))
