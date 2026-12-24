; A reminder that was set before the answer is posted with it.
(test "reminder-allowed"
  (setup (initial-time 1835352000000))
  (steps
    (await-work)
    (fill (text-field "New to-do") "Pack tea")
    (submit (text-field "New to-do"))
    (click (button "Details for Pack tea"))
    (toggle (checkbox "Remind me"))
    (await-work)
    (expect-no-notification "task-1")
    (answer-notifications allowed)
    (await-work)
    (expect-absent (text "Notifications are not allowed yet."))
    (expect-waiting-notification "task-1" "Pack tea" "" (date 2028 2 29) (time 9 0))
    ; The time comes after To-Do looked and before macOS has the reminder, so it shows at once.
    (set-date (date-picker "Due date") (date 2028 2 28))
    (await-work)
    (hold-answers)
    (set-time (time-picker "Remind at") (time 12 1))
    (await-work 1)
    (advance-time 60000)
    (await-work)
    (expect-notification "task-1" "Pack tea" "")))
