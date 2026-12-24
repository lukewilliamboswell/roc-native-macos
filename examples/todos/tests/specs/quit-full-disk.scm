; A quit comes while a task is being saved, and that save fails. The app stays open
; then, and the task is still there to be saved. The next quit asks about it.
(test "quit-full-disk"
  (setup (database "todos" "tests/fixtures/four.db") (database-pages "todos" 3))
  (steps
    (await-work)
    (hold-answers)
    (fill (text-field) "A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database.")
    (submit (text-field))
    (quit)
    (expect-absent (alert "Do you want to quit To-Do?"))
    (await-work)
    (expect-visible (text "The disk is full."))
    (quit)
    (click (within (alert "Do you want to quit To-Do?") (button "Don’t Quit")))
    (expect-visible (text "The disk is full."))
    (database-pages "todos" 1000)
    (hold-answers)
    (click (button "Try Again"))
    (quit)
    (expect-visible (text "The disk is full."))
    (await-work)
    (expect-exit)))
