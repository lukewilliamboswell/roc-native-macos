; The page of a clicked row can't be read. A click on it again asks for the
; same rows, so the app begins no load. A timer of the app that starts itself
; again isn't one, and holds nothing.
(test "a click waits only for its own load"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "clock" "yes"))
  (steps
    (await-work)
    (fill (search-field) "fail")
    (await-work)
    (expect-visible (text "The records could not be read."))
    (select (list-row 700))
    (await-work)
    (expect-work (input-ignored = 1))
    (select (list-row 700))
    (await-work)
    (fire-timer 1000)
    (press "ArrowDown")
    (await-work)
    (expect-pending-effects 1)
    (expect-visible (text "0 selected"))))
