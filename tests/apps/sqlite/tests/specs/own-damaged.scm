; The app's own database is damaged. It says so and stays as it is.
(test "own-damaged"
  (setup (worker-pool 1) (database "visits" "tests/fixtures/damaged.db"))
  (steps
    (click (button "Visit"))
    (await-work)
    (expect-visible (text "Failed(Open(Sql({ code: 26, message: \"file is not a database\" })))"))
    (expect-handles :database 0)))
