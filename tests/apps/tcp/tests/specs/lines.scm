; Each question waits for the line that answers the one before it.
(test "lines"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "Lines"))
    (await-work)
    (expect-visible (text "one\n\nthree"))))
