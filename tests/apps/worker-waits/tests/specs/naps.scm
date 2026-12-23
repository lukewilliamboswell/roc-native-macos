; One worker carries four jobs that wait at the same time.
(test "naps"
  (setup (worker-pool 1))
  (steps
    (click (button "Four naps"))
    (advance-time 99)
    (expect-visible (text "Naps: 0"))
    (advance-time 1)
    (await-work)
    (expect-visible (text "Naps: 4"))
    (expect-workers :limit 1 :running 0 :waiting 0 :answered 4 :lost 0 :stopped 0)))
