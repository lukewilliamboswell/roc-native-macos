; macOS holds 64 reminders, so the next ones go first. Each that has passed makes room.
(test "reminder-limit"
  (setup
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/reminders.db")
    (notifications allowed))
  (steps
    (await-work)
    (expect-waiting-notification "task-1" "Task 1" "" (date 2028 2 28) (time 13 0))
    (expect-waiting-notification "task-64" "Task 64" "" (date 2028 5 1) (time 13 0))
    (expect-no-notification "task-65")
    (expect-visible (text "Reminders are set until May 1, 2028. Open To-Do before then for the later ones."))
    (advance-time 3601000)
    (await-work)
    (expect-notification "task-1" "Task 1" "")
    (expect-waiting-notification "task-65" "Task 65" "" (date 2028 5 1) (time 13 0))
    (expect-no-notification "task-66")
    (toggle (checkbox "Task 3"))
    (await-work)
    (expect-no-notification "task-3")
    (expect-waiting-notification "task-66" "Task 66" "" (date 2028 5 2) (time 13 0))
    (expect-absent (text "Reminders are set until May 1, 2028. Open To-Do before then for the later ones."))))
