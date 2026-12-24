; "Done" starts the app, and the tasks can't be read. A notification says so, and a quit
; asks, because the press would be lost.
(test "reminder-button-unreadable"
  (setup
    (initial-time 1835352000000)
    (database "todos" "tests/fixtures/unreadable.db")
    (notifications allowed)
    (click-notification "task-4" "done"))
  (steps
    (await-work)
    (expect-notification "unsaved" "To-Do can’t read your tasks" "This version of To-Do can't read one of the tasks, so it changes none. Open them with the version that saved them.")
    (quit)
    (click (within (alert "Do you want to quit To-Do?") (button "Quit Anyway")))
    (expect-exit)))
