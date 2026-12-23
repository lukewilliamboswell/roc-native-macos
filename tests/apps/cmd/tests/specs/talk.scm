; A program answers each line, ends when its input does, and then takes no more.
(test "talk"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Talk"))
    (await-work)
    (expect-visible (text "a\nb\nExited(0)\nErr(Closed)"))
    (expect-handles :process 0)))
