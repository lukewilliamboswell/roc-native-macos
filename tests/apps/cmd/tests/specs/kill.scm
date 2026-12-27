; A kill ends a program that would run on, and it takes no more.
(test "kill"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Kill"))
    (await-work)
    (expect-visible (text "err\nSignalled(9)\nErr(Closed)"))
    (expect-handles :process 0)))
