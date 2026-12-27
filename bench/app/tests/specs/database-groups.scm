; A sidebar over a database, with three people in each company, so the companies grow
; with the people. The job counts them all and answers with a hundred. The page does the
; same at every size for a choice, and for a person who changes the company.
(test "database-groups"
  (setup
    (local-storage "bench-scenario" "database-book")
    (worker-pool 1)
    (sizes "bench-size" 1000 8000 64000))
  (steps
    (click (button "Fill"))
    (await-work)
    (expect-visible (text "Company 0000002: 3"))
    (mark-metrics)
    (click (button "Choose company"))
    (await-work)
    (expect-allocated-bytes-at-most :dev 400000)
    (expect-visible (text "Person 0000004"))
    (expect-absent (text "Person 0000007"))
    (expect-growth linear)
    (expect-work (roc-turn <= 3) (row-materialize <= 45) (view-create <= 140))
    (mark-metrics)
    (click (button "Change company"))
    (await-work)
    (expect-allocated-bytes-at-most :dev 400000)
    (expect-growth linear)
    (expect-work (roc-turn <= 3) (row-materialize <= 45) (view-create <= 140))
    (expect-visible (text "Company 0000002: 4"))))
