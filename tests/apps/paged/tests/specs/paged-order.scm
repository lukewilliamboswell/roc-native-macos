; Gestures take effect in the order the user made them. The page has these rows,
; so each shows at once and none asks the worker.
(test "paged-order"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (select (list-row "Record 2"))
    (hold-answers)
    (select (list-row "Record 8") :shift)
    (expect-visible (text "7 selected"))
    (select (list-row "Record 5") :command)
    (expect-visible (text "6 selected"))
    (expect-selected (list-row "Record 5") false)
    (expect-selected (list-row "Record 8") true)
    ; A shorter range takes out the rows past its end.
    (select (list-row "Record 2"))
    (select (list-row "Record 9") :shift)
    (select (list-row "Record 4") :shift)
    (select (list-row "Record 7") :command)
    (expect-visible (text "4 selected"))
    (expect-selected (list-row "Record 6") false)
    (expect-selected (list-row "Record 7") true)
    ; Then one waits for the worker, and those behind it wait too.
    (at-once
      (select (list-row 701) :command)
      (select (list-row "Record 2") :command))
    (expect-visible (text "4 selected"))
    (expect-selected (list-row "Record 2") true)
    (await-work)
    (expect-visible (text "4 selected"))
    (expect-selected (list-row "Record 2") false)
    (expect-workers :answered 2)))
