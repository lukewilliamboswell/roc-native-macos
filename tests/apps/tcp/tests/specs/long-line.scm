; A line of the largest size comes in small parts. It is searched once.
(test "long-line"
  (setup (worker-pool 1) (live-effects tcp))
  (steps
    (click (button "A long line"))
    (await-work)
    (expect-visible (text "1 lines of 1048575 bytes"))
    (expect-work (tcp-line-search-bytes = 1048576))))
