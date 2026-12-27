; A save that changes no reminder costs the same with 1600 tasks that have one as with
; the others of reminder-many: 65 rows to compare and one of the last with a place.
(test "reminder-many-1600"
  (setup
    (worker-pool 1)
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/many-1600.db")
    (notifications allowed))
  (steps
    (await-work)
    (expect-waiting-notification "task-65" "Task 65" "" (date 2028 5 5) (time 13 0))
    (expect-no-notification "task-66")
    (toggle (checkbox "No reminder"))
    (await-work)
    (expect-work (database-row <= 66) (database-step <= 1100))
    (expect-no-notification "task-66")))
