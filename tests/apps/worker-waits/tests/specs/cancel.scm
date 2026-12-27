; A cancelled job stops waiting, and the next one runs.
(test "cancel"
  (setup (worker-pool 1))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "One nap"))
    (click (button "Cancel"))
    (await-work)
    (expect-workers :running 0 :waiting 0 :answered 0)
    (click (button "Four naps"))
    (advance-time 99)
    (expect-visible (text "Naps: 0"))
    (advance-time 1)
    (await-work)
    (expect-visible (text "Naps: 4"))
    (expect-workers :answered 4 :lost 0)))
