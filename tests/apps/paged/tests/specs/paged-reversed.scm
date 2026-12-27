; The order changes while a click waits for the worker. The click still counts,
; for the row that was at that place.
(test "a click counts when the order changes before it is decided"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  ; The click moves the list on while the first rows of the new order load.
  (expect-jobs :cancelled 1)
  (steps
    (await-work)
    (hold-answers)
    (click (button "Reverse"))
    (select (list-row 701))
    (await-work)
    (expect-visible (text "1 selected"))
    (expect-work (input-ignored = 0))
    (scroll 299)
    (await-work)
    (expect-selected (list-row "Record 700") true)))
