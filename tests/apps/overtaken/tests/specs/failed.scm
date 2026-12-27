; A search that failed is an answer like any other. It is held, counts in the row and
; can come late.
(test "failed"
  (setup (worker-pool 2) (hold-answers))
  (expect-jobs :lost-crash 1)
  (steps
    (fill (text-field "Search") "bad")
    (fill (text-field "Search") "good")
    (await-work 2)
    (expect-visible (text "Came last: Results for good"))
    (await-work 1)
    (expect-visible (text "Came last: No results"))
    (expect-visible (text "For this text: Results for good"))))
