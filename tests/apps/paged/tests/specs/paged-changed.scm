; The records change while their number stays the same. A click on a row that
; the page holds means the record that the person saw. Where a row had not
; loaded, nobody can tell which record that was. The app says so, and no record of
; before stays selected for the keys behind that click.
(test "paged-changed"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  ; The click on a row further on asks for other rows than the change did.
  (expect-jobs :cancelled 1)
  (steps
    (await-work)
    (select (list-row "Record 2"))
    ; The old rows stay on screen until the worker answers.
    (hold-answers)
    (click (button "Change Records"))
    (mark-metrics)
    (select (list-row "Record 6") :shift)
    (expect-allocations-at-most :dev 400)
    (expect-visible (text "5 selected"))
    (await-work)
    (expect-visible (text "5 selected"))
    (expect-selected (list-row "Record 2") true)
    (expect-selected (list-row "Record 6") true)
    (expect-selected (list-row "Record 7") false)
    (hold-answers)
    (click (button "Change Records"))
    (focus (list "Records"))
    (at-once
      (select (list-row 701))
      (press "Backspace"))
    (await-work)
    (expect-visible (text "The records changed. Select the record again."))
    (expect-visible (text "No record to delete"))
    (expect-visible (text "0 selected"))
    ; An arrow key has no row to start from either.
    (press "ArrowDown")
    (press "Backspace")
    (await-work)
    (expect-visible (text "The records changed. Select the record again."))
    (expect-visible (text "No record to delete"))
    (expect-visible (text "0 selected"))
    ; A range has no start after such a click. The next click gives it one.
    (select (list-row "Record 700") :shift)
    (await-work)
    (expect-visible (text "The records changed. Select the record again."))
    (expect-visible (text "0 selected"))
    (select (list-row "Record 702"))
    (expect-visible (text "1 selected"))
    (expect-absent (text "The records changed. Select the record again."))
    ; The range still starts at that record in the next version.
    (click (button "Change Records"))
    (await-work)
    (select (list-row "Record 704") :shift)
    (await-work)
    (expect-visible (text "3 selected"))
    (expect-selected (list-row "Record 703") true)))
