; Each open database costs the same, up to the most that a job can hold.
(test "databases"
  (setup
    (local-storage "bench-scenario" "databases")
    (worker-pool 1)
    (sizes "bench-size" 1 2 4))
  (steps
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0)))
