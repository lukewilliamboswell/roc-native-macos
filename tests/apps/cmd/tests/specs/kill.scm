; A kill ends a program that would run on.
(test "kill"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Kill"))
    (await-work)
    (expect-visible (text "err\nSignalled(9)"))
    (expect-handles :process 0)))
