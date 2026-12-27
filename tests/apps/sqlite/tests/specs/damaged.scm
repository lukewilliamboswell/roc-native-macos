; A file that is no database does not open.
(test "damaged"
  (setup (worker-pool 1))
  (steps
    (files "tests/fixtures/damaged.db")
    (await-work)
    (expect-visible (text "Failed(Open(Sql({ code: 26, message: \"file is not a database\" })))"))))
