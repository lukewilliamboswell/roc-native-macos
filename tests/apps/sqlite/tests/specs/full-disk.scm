; A full disk undoes the whole transaction, and nothing more runs in it. With
; more room the same job writes both rows.
(test "full-disk"
  (setup (worker-pool 1) (database-pages "visits" 8))
  (steps
    (click (button "Write a large note"))
    (await-work)
    (expect-visible (text "Err(User(\"Err(Sql({ code: 13, message: \\\"database or disk is full\\\" })) and then Err(Refused(RolledBack))\"))\n[[Int(0)]]"))
    (database-pages "visits" 1000)
    (click (button "Write a large note"))
    (await-work)
    (expect-visible (text "Ok({})\n[[Int(2)]]"))
    ; A reload keeps the database and the room that it has.
    (reload)
    (click (button "Write a large note"))
    (await-work)
    (expect-visible (text "Ok({})\n[[Int(4)]]"))
    (expect-handles :database 0)))
