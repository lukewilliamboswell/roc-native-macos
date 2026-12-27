; A job has at most four databases, and a closed one makes room.
(test "limits"
  (setup (worker-pool 1))
  (steps
    (click (button "Limits"))
    (await-work)
    (expect-visible (text "Err(TooManyDatabases({ limit: 4 }))\nOk({})\n3 still open"))
    (expect-handles :database 0)))
