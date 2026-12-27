; The server ends in the middle of a line, which is no whole line.
(test "unended"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "A line without its end"))
    (await-work)
    (expect-visible (text "Failed(Line(Unended([46, 46, 46])))"))))
