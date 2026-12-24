; While a notification about a missed reminder is still there, the next one takes its
; place and names both.
(test "reminder-more"
  (setup
    (initial-time 1843128000000)
    (database "todos" "tests/fixtures/more.db")
    (notifications allowed)
    (posted-notification "missed" "1 more reminder" "Task 65"))
  (steps
    (await-work)
    (expect-notification "missed" "2 more reminders" "Task 65 and Task 66")))
