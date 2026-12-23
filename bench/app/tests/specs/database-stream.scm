; A stream costs in proportion to its rows, also when a write moves the rest of it to a file.
(test "database-stream"
  (setup
    (local-storage "bench-scenario" "database-stream")
    (worker-pool 1)
    (sizes "bench-size" 500 5000 50000))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0 :rows 0)))
