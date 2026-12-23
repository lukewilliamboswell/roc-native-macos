; The person clicks a row that has not loaded and presses Delete at once. Delete
; means that row, and not the one that was selected before.
(test "delete waits for the click before it"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  (steps
    (await-work)
    (focus (list "Records"))
    (select (list-row "Record 2"))
    (hold-answers)
    (at-once
      (select (list-row 701))
      (press "Backspace")
      (select (list-row 801)))
    (expect-visible (text "Waiting"))
    (expect-absent (text "Deleted 1 from 2"))
    (expect-absent (text "Nothing deleted"))
    (await-work)
    (expect-visible (text "Settled"))
    (expect-visible (text "Deleted 1 from 700"))
    ; The click after Delete has its own turn.
    (expect-visible (text "1 selected"))
    (expect-selected (list-row "Record 800") true)
    (expect-work (input-ignored = 0))))
