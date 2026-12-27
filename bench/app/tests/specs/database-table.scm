; A page costs the same whatever the size of the table and its place in it.
(test "database-table"
  (setup
    (local-storage "bench-scenario" "database-table")
    (worker-pool 1)
    (sizes "bench-size" 1000 8000 64000))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-work (database-row = 300) (database-step <= 3000))
    (expect-growth constant)
    (expect-handles :database 0)))
