; 70 reminders for one moment. The six without a place come in one notification.
(test "reminder-together"
  (setup
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/together.db")
    (notifications allowed))
  (steps
    (await-work)
    (expect-no-notification "task-65")
    (advance-time 3601000)
    (await-work)
    (expect-notification "task-64" "Task 64" "")
    (expect-no-notification "task-65")
    (expect-notification "missed" "6 more reminders" "Task 65, Task 66, Task 67 and 3 more")))
