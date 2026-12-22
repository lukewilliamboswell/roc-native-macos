; The time that a job waits counts towards its timeout.
(test "timeout"
  (setup (worker-pool 1))
  (expect-jobs :timeout 1)
  (steps
    (click (button "Nap past the timeout"))
    (await-work)
    (expect-visible (text "Timed out"))
    (expect-workers :timed-out 1 :stopped 1 :lost 0)))
