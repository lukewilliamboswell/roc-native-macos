; A key means what it does where the keys before it left the focus. Tab waits
; behind a click whose row has not loaded, so the letters after it are for the
; field, and Backspace takes one out instead of deleting records.
(test "keys behind a click go where the focus then is"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  ; Each letter asks a new question, and the last one is answered.
  (expect-jobs :cancelled 2)
  (steps
    (await-work)
    (focus (list "Records"))
    (select (list-row "Record 2"))
    (hold-answers)
    (at-once
      (select (list-row 301) :command)
      (press "Tab")
      (press "9")
      (press "8")
      (press "Backspace"))
    (expect-text (search-field "Find records") "")
    (await-work)
    (expect-text (search-field "Find records") "9")
    (expect-visible (text "2 selected"))
    (expect-absent (text "Deleted 2 from 2"))
    (expect-visible (list-row "Record 9"))
    (expect-work (input-ignored = 0))))
