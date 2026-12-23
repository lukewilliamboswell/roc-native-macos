; A task sorts the list that the worker keeps for it. The next question gets the
; state as it was prepared, and so does one over an equal value, whose state a
; worker prepares afresh.
(test "sorted"
  (setup (worker-pool 1))
  (steps
    (click (button "Keep the numbers"))
    (await-work)
    (expect-visible (text "Sorted: [[3, 1]]"))
    (expect-handles :kept 1)
    (click (button "Sort the numbers again"))
    (await-work)
    (expect-visible (text "Sorted: [[3, 1], [3, 1]]"))
    (expect-workers :answered 2 :prepared 1)
    (click (button "Sort the numbers again"))
    (await-work)
    (expect-visible (text "Sorted: [[3, 1], [3, 1], [3, 1]]"))
    (expect-workers :answered 3 :prepared 2)
    (click (button "Drop the numbers"))
    (await-work)
    (expect-handles :kept 0)))
