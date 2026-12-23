; The app's own database is there again for the next job, and closed in between.
(test "visit"
  (setup (worker-pool 1))
  (steps
    (click (button "Visit"))
    (await-work)
    (expect-visible (text "[Int(1), Text(\"A visit\")]"))
    ; The version, the table, its version, the visit and the list.
    (expect-work (database-prepare = 5) (database-row = 2))
    (expect-handles :database 0)
    (click (button "Visit"))
    (await-work)
    (expect-visible (text "[Int(2), Text(\"A visit\")]\n[Int(1), Text(\"A visit\")]"))
    (expect-work (database-prepare = 3) (database-row = 3) (database-step <= 100))
    (expect-handles :database 0)))
