; A result costs in proportion to its rows.
(test "database-rows"
  (setup
    (local-storage "bench-scenario" "database-rows")
    (worker-pool 1)
    (sizes "bench-size" 500 5000 50000))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0)))
