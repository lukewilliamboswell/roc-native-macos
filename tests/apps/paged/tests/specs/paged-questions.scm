; Positions belong to the question on screen. A range keeps its records when
; the order changes, and a range made while a search waits for its answer
; selects the rows the user saw.
(test "paged-questions"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    ; A gesture works out once which rows it reaches. Each row that the page
    ; holds then costs about one allocation, and the worker's request the rest.
    (mark-metrics)
    (select (list-row 2))
    (expect-allocations-at-most :dev 101)
    (mark-metrics)
    (hold-worker-replies)
    (select (list-row 4) :shift)
    (expect-allocations-at-most :dev 524)
    (await-work)
    (expect-visible (text "3 selected"))
    (click (button "Reverse"))
    (await-work)
    (expect-visible (list-row "Record 999"))
    (expect-selected (list-row 2) false)
    (click (button "Reverse"))
    (await-work)
    (expect-selected (list-row "Record 1") true)
    (expect-selected (list-row "Record 3") true)
    ; The click before the new order no longer anchors a range.
    (select (list-row 1))
    (scroll 900)
    (await-work)
    (click (button "Reverse"))
    (await-work)
    (select (list-row 905) :shift)
    (await-work)
    (expect-visible (text "1 selected"))
    (expect-selected (list-row 905) true)))
