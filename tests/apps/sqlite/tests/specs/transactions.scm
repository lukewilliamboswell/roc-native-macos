; A transaction keeps all or nothing, and does not nest.
(test "transactions"
  (setup (worker-pool 1))
  (steps
    (click (button "Transactions"))
    (await-work)
    (expect-visible (text "Ok({})\nErr(User(Sql({ code: 1555, message: \"UNIQUE constraint failed: n.i\" })))\nOk(Err(\"Refused\"))\nErr(Sql({ code: 1555, message: \"UNIQUE constraint failed: n.i\" }))\n[[Int(1)]]"))
    (expect-handles :database 0)))
