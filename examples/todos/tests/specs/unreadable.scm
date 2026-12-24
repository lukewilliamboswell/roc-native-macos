; One of the saved tasks can't be read. To-Do shows none and changes none. A new
; title stays in the field, and a quit asks about the one that was added before.
(test "unreadable"
  (setup (hold-answers) (database "todos" "tests/fixtures/unreadable.db"))
  (steps
    (fill (text-field) "Buy milk")
    (submit (text-field))
    (await-work)
    (expect-visible (text "This version of To-Do can't read one of the tasks, so it changes none. Open them with the version that saved them."))
    (expect-absent (checkbox "Keep first"))
    (expect-absent (text "0 of 0 left"))
    (fill (text-field) "Buy bread")
    (submit (text-field))
    (expect-text (text-field) "Buy bread")
    (click (button "Try Again"))
    (await-work)
    (expect-visible (button "Try Again"))
    (quit)
    (click (within (alert "Do you want to quit To-Do?") (button "Quit Anyway")))
    (expect-exit)))
