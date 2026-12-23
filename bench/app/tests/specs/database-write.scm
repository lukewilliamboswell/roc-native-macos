; Many rows cost their number, in one transaction.
(test "database-write"
  (setup
    (local-storage "bench-scenario" "database-write")
    (worker-pool 1)
    (sizes "bench-size" 500 5000 50000))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0 :rows 0)))
