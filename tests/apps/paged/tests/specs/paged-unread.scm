; The worker cannot read the rows that a click is about. The click has no
; meaning then. It leaves a trace, and what comes after it reaches the app.
(test "input goes on when a page cannot be read"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  (steps
    (await-work)
    (select (list-row "Record 2"))
    (fill (search-field) "fail")
    (await-work)
    (expect-visible (text "The records could not be read."))
    (focus (list "Records"))
    (at-once
      (select (list-row 701) :command)
      (press "Backspace"))
    (await-work)
    (expect-visible (text "Deleted 1"))
    (expect-visible (text "1 selected"))
    (expect-work (input-ignored = 1))))
