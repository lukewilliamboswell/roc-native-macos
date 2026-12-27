; The page opens a database once and keeps it. Each question is one job, and the
; last one costs what the first did.
(test "database-kept"
  (setup
    (local-storage "bench-scenario" "database-kept")
    (worker-pool 1)
    (sizes "bench-size" 16 64 256))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-visible (text "0 questions left"))
    (expect-handles :database 1)))
