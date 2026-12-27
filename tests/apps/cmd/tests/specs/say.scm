; No shell has a part in it, so the argument arrives as it was.
(test "say"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Say"))
    (await-work)
    (expect-visible (text "$HOME; \"it's\" *"))
    (expect-handles :process 0)))
