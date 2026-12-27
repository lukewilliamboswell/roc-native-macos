; Lines come one at a time. The last one has no end, and that is no failure.
(test "lines"
  (setup (worker-pool 1) (live-effects cmd))
  (steps
    (click (button "Lines"))
    (await-work)
    (expect-visible (text "one\n\nlast\nExited(0)"))
    (expect-handles :process 0)
    (click (button "Not text"))
    (await-work)
    (expect-visible (text "Failed(Line(BadUtf8))"))
    (expect-handles :process 0)))
