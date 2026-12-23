; Each statement costs the same, however many the job ran before.
(test "database-statements"
  (setup
    (local-storage "bench-scenario" "database-statements")
    (worker-pool 1)
    (sizes "bench-size" 16 128 1024))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0)))
