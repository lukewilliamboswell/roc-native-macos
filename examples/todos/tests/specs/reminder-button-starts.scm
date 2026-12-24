; Buttons of reminders start the app, and wait for the tasks. One task is still open. One is
; done and one is gone, so nothing changes for those. Each notification goes.
(test "reminder-button-starts"
  (setup
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/four.db")
    (notifications allowed)
    (posted-notification "task-2" "Keep last" "")
    (posted-notification "task-9" "Clear this" "")
    (posted-notification "task-98" "Old" "")
    (click-notification "task-2" "done")
    (click-notification "task-2" "done")
    (click-notification "task-2" "later")
    (click-notification "task-9" "later")
    (click-notification "task-98" "done"))
  (steps
    (await-work)
    (expect-checked (checkbox "Keep last") true)
    (expect-checked (checkbox "Clear this") true)
    (expect-visible (text "1 of 4 left"))
    (expect-visible (text "The task of this notification is no longer in the list."))
    (expect-no-notification "task-2")
    (expect-no-notification "task-9")
    (expect-no-notification "task-98")
    (reload)
    (await-work)
    (expect-checked (checkbox "Keep last") true)
    (expect-visible (text "1 of 4 left"))))
