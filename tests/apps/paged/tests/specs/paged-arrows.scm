; The rows in sight decide what an arrow means, so it shows at once while the
; worker is busy.
(test "arrows over loaded rows do not wait for the worker"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "delete" "yes"))
  ; The other order had not arrived when the spec ended.
  (expect-jobs :cancelled 1)
  (steps
    (await-work)
    (focus (list "Records"))
    (select (list-row "Record 2"))
    (hold-answers)
    (click (button "Reverse"))
    (press "ArrowDown")
    (expect-selected (list-row "Record 3") true)
    (expect-visible (text "1 selected"))
    (press "shift+ArrowDown")
    (press "shift+ArrowDown")
    (press "shift+ArrowDown")
    (expect-selected (list-row "Record 6") true)
    (expect-visible (text "4 selected"))
    (press "shift+ArrowUp")
    (expect-visible (text "3 selected"))
    (press "ArrowUp")
    (expect-selected (list-row "Record 4") true)
    (expect-visible (text "1 selected"))
    (expect-visible (text "Settled"))
    (expect-work (input-ignored = 0))))
