; The task that decides a click fails, and a timer of the app that starts itself
; again is open. The timer has nothing to do with the click, so it holds nothing.
(test "a click waits only for what can decide it"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "clock" "yes")
    (local-storage "delete" "yes"))
  (steps
    (await-work)
    (fill (search-field) "fail")
    (await-work)
    (expect-visible (text "The records could not be read."))
    (select (list-row 700))
    (await-work)
    (select (list-row 700))
    (await-work)
    (fire-timer 1000)
    (press "ArrowDown")
    (await-work)
    (expect-pending-effects 1)
    (expect-visible (text "0 selected"))
    (expect-visible (text "Waiting"))
    (expect-work (input-ignored = 0) (gesture-overdue = 0))))
