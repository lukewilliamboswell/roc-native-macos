; One long text and one long blob cost their bytes, and nothing twice.
(test "database-bytes"
  (setup
    (local-storage "bench-scenario" "database-bytes")
    (worker-pool 1)
    (sizes "bench-size" 10000 100000 1000000))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0)))
