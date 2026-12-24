; The job that decides a click never ends. The window hears the person again
; after a while, and Delete, which came behind the click, deletes nothing. The list
; waits for that job only once, so the click and the key behind it don't wait again.
(test "a job that never ends leaves the window alone"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  ; The one worker never gets to the records of the search either, and each gesture
  ; puts a new job in the place of the last.
  (expect-jobs :cancelled 5)
  (steps
    (await-work)
    (select (list-row "Record 2"))
    ; The list keeps its page, because the answer to the search is held.
    (hold-answers)
    (fill (search-field) "stuck")
    (focus (list "Records"))
    (at-once
      (select (list-row 701))
      (select (list-row 702))
      (press "ArrowDown")
      (press "Backspace"))
    (advance-time 4999)
    (expect-absent (text "Nothing deleted"))
    (advance-time 1)
    (expect-visible (text "Nothing deleted"))
    (expect-visible (text "Waiting"))
    (expect-visible (text "1 selected"))
    (expect-work (gesture-overdue = 1) (input-ignored = 0))))
