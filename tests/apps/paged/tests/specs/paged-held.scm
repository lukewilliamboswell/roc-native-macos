; The worker has the rows and does not answer yet. Input for the window waits
; in its order.
(test "input waits while the worker is busy"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  (steps
    (await-work)
    (focus (list "Records"))
    (select (list-row "Record 2"))
    (scroll 500)
    (await-work)
    (scroll 0)
    (await-work)
    (hold-answers)
    (at-once
      (select (list-row 701) :command)
      (press "Backspace")
      (select (list-row 901) :command)
      (press "Backspace"))
    (expect-visible (text "1 selected"))
    (expect-absent (text "Deleted 1 from 2"))
    (expect-absent (text "Deleted 2 from 2"))
    (await-work)
    (expect-visible (text "3 selected"))
    (expect-visible (text "Deleted 3 from 2"))
    (expect-work (input-ignored = 0))))
