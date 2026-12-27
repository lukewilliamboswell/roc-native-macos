; 66 reminders, a day apart, and the Mac sleeps past all of them. macOS had 64, and one
; notification names the others.
(test "reminder-missed"
  (setup
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/reminders.db")
    (notifications allowed))
  (steps
    (await-work)
    (expect-no-notification "missed")
    (advance-time 7776000000)
    (await-work)
    (expect-notification "task-64" "Task 64" "")
    (expect-no-notification "task-65")
    (expect-notification "missed" "2 more reminders" "Task 65 and Task 66")
    (reload)
    (await-work)
    (expect-notification "missed" "2 more reminders" "Task 65 and Task 66")
    (click-notification "missed")
    (await-work)
    (expect-no-notification "missed")
    (expect-absent (text "The task of this notification is no longer in the list."))
    ; It was told, so it doesn't come again.
    (reload)
    (await-work)
    (expect-no-notification "missed")))
