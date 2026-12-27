; The page names the rows, and a worker makes and keeps them. Neither the name nor a
; question costs the page more when there are more rows.
(test "kept"
  (setup
    (local-storage "bench-scenario" "kept")
    (worker-pool 1)
    (hold-answers)
    (sizes "bench-size" 1000 10000 100000))
  (steps
    (click (button "Keep"))
    (await-work)
    (expect-growth constant)
    (expect-visible (text "Kept"))
    (expect-handles :kept 1)
    (click (button "Ask"))
    (expect-work (request-bytes <= 128))
    ; The job makes the rows, so what it does grows with them.
    (await-work)
    (expect-growth linear)
    (expect-visible (text "Page 1 has 100 rows, the first Person 0"))
    (click (button "Ask"))
    (await-work)
    (expect-growth constant)
    (expect-work (request-bytes <= 128))
    (expect-visible (text "Page 2 has 100 rows, the first Person 100"))
    (expect-workers :answered 2 :prepared 1)
    (click (button "Drop"))
    (await-work)
    (expect-growth constant)
    (expect-handles :kept 0)
    (expect-workers :answered 2 :prepared 1)))
