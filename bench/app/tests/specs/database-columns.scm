; A result of 100 rows costs in proportion to its columns.
(test "database-columns"
  (setup
    (local-storage "bench-scenario" "database-columns")
    (worker-pool 1)
    (sizes "bench-size" 8 32 128))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0)))
