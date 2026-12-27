; To-Do was closed while two reminders without a place came, and says so at its start.
(test "reminder-later"
  (setup
    (initial-time 1843128000000)
    (database "todos" "tests/fixtures/later.db")
    (notifications allowed))
  (steps
    (await-work)
    (expect-notification "missed" "2 more reminders" "Task 65 and Task 66")))
