; The time that a job waits counts towards its timeout.
(test "timeout"
  (setup (worker-pool 1))
  (expect-jobs :timeout 1)
  (steps
    (click (button "Nap past the timeout"))
    (advance-time 49)
    (expect-workers :timed-out 0 :waiting 1)
    (advance-time 1)
    (expect-visible (text "Timed out"))
    (expect-workers :timed-out 1 :stopped 1 :lost 0)))
