; A stop ends the program, and the next job runs.
(test "stop"
  (setup (worker-pool 1) (live-effects cmd))
  (expect-jobs :cancelled 1)
  (steps
    (click (button "Hold"))
    (click (button "Cancel"))
    (await-work)
    (expect-handles :process 0)
    (click (button "Say"))
    (await-work)
    (expect-visible (text "$HOME; \"it's\" *"))))
