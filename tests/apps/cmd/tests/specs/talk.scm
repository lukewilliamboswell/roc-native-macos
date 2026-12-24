; A program answers each line, and ends when its input does.
(test "talk"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Talk"))
    (await-work)
    (expect-visible (text "a\nb\nExited(0)"))
    (expect-handles :process 0)))
