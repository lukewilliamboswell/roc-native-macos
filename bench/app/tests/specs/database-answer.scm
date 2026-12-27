; What a window shows of a result goes to the page, in proportion to its rows.
(test "database-answer"
  (setup
    (local-storage "bench-scenario" "database-answer")
    (worker-pool 1)
    (sizes "bench-size" 25 50 100))
  (steps
    (click (button "Fill"))
    (await-work)
    (click (button "Ask"))
    (await-work)
    (expect-growth linear)
    (expect-handles :database 0)))
