; An answered request leaves the row, so the next one is the first. The hold goes on for
; a search that is asked for later. In this order both lines are right.
(test "in order"
  (setup (worker-pool 2) (hold-answers))
  (steps
    (fill (text-field "Search") "a")
    (fill (text-field "Search") "ab")
    (await-work 1)
    (expect-visible (text "Came last: Results for a"))
    (expect-visible (text "For this text: Nothing yet"))
    (fill (text-field "Search") "abc")
    (await-work 1)
    (expect-visible (text "Came last: Results for ab"))
    (expect-visible (text "For this text: Nothing yet"))
    (await-work 1)
    (expect-visible (text "Came last: Results for abc"))
    (expect-visible (text "For this text: Results for abc"))
    (await-work)
    (expect-workers :answered 3)))
