; A job computes on the only worker while four others wait for a minute. Its
; answer is what stops them.
(test "beside"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 4)
  (steps
    (click (button "Count beside four naps"))
    (await-work)
    (expect-visible (text "Counted"))
    (expect-visible (text "Naps: 0"))
    (expect-workers :running 0 :waiting 0 :queued 0 :answered 1 :stopped 4 :lost 0)))
