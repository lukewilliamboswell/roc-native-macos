; The first record leaves while the mouse is held on a row. A click on a record that
; only moved selects it. A click on the one that left selects no other, and the app says so:
; the list holds only a page, so it can't tell itself that a record is gone.
(test "paged-press"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000"))
  (steps
    (await-work)
    (hold-answers)
    (click (button "Change Records"))
    (select (list-row "Record 2") :while (await-work))
    (await-work)
    (expect-absent (list-row "Record 0"))
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Record 2") true)
    (hold-answers)
    (click (button "Change Records"))
    (select (list-row "Record 1") :while (await-work))
    (await-work)
    (expect-absent (list-row "Record 1"))
    (expect-visible (text "0 selected"))
    (expect-visible (text "The records changed. Select the record again."))
    (select (list-row "Record 3"))
    (expect-visible (text "1 selected"))))
