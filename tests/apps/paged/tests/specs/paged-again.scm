; The app asks for the same rows again while they load, and then the person
; clicks one of them. The click waits for the load that took over.
(test "a click waits for the load that replaces another"
  (setup
    (worker-pool 1)
    (local-storage "records" "1000")
    (local-storage "again" "yes"))
  ; The first load gives way to the second.
  (expect-jobs :cancelled 1)
  (steps
    (await-work)
    (focus (list "Records"))
    (hold-worker-replies)
    (scroll 500)
    (click (button "Read Again"))
    (select (list-row 506) :command)
    (await-work)
    (expect-visible (text "1 selected"))
    (expect-work (input-ignored = 0))))
