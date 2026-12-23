; The worker cannot read the rows that a click is about. Delete, right behind it,
; deletes nothing, because nobody knows which row the person means. The next
; click asks again, also for the first one, and a failure never asks by itself.
(test "a click that cannot be decided is kept"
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
    (expect-workers :answered 2)
    (focus (list "Records"))
    (at-once
      (select (list-row 701) :command)
      (press "Backspace"))
    (await-work)
    (expect-visible (text "Nothing deleted"))
    (expect-visible (text "Waiting"))
    (expect-visible (text "1 selected"))
    ; One job for the click, and one for the rows that the list went to.
    (expect-workers :answered 4)
    (select (list-row 801) :command)
    (await-work)
    (expect-visible (text "Waiting"))
    (expect-workers :answered 6)
    ; The records can be read again, and both clicks count.
    (clear (search-field))
    (await-work)
    (expect-visible (text "Settled"))
    (expect-visible (text "3 selected"))
    (focus (list "Records"))
    (press "Backspace")
    (expect-visible (text "Deleted 3 from 2"))
    (expect-work (input-ignored = 0))))
