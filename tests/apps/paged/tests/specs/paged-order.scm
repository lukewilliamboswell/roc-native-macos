; Gestures take effect in the order the user made them, although only a range
; waits for the worker. The list shows each one at once.
(test "paged-order"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  ; A gesture made while others wait asks again for all of them.
  (expect-jobs :cancelled 3)
  (steps
    (await-work)
    (select (list-row "Record 2"))
    (hold-worker-replies)
    (select (list-row "Record 8") :shift)
    (expect-selected (list-row "Record 5") true)
    (expect-visible (text "1 selected"))
    (select (list-row "Record 5") :command)
    (expect-selected (list-row "Record 5") false)
    (await-work)
    (expect-visible (text "6 selected"))
    (expect-selected (list-row "Record 5") false)
    (expect-selected (list-row "Record 8") true)
    ; A shorter range takes out the rows past its end.
    (select (list-row "Record 2"))
    (hold-worker-replies)
    (select (list-row "Record 9") :shift)
    (select (list-row "Record 4") :shift)
    (select (list-row "Record 7") :command)
    (await-work)
    (expect-visible (text "4 selected"))
    (expect-selected (list-row "Record 6") false)
    (expect-selected (list-row "Record 7") true)))
