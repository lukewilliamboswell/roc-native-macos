; The disk is full. The window says so, and the changes are kept until there is
; room for all of them.
(test "full-disk"
  (setup (database "todos" "tests/fixtures/four.db") (database-pages "todos" 3))
  (steps
    (await-work)
    (fill (text-field) "A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database. A long title fills a page of the database.")
    (submit (text-field))
    (await-work)
    (expect-visible (text "The disk is full."))
    (toggle (checkbox "Keep first"))
    (await-work)
    (expect-visible (text "The disk is full."))
    ; A quit asks first, because the changes would be lost.
    (quit)
    (expect-visible (alert "Do you want to quit To-Do?"))
    (click (within (alert "Do you want to quit To-Do?") (button "Don’t Quit")))
    (expect-absent (alert "Do you want to quit To-Do?"))
    (database-pages "todos" 1000)
    (click (button "Try Again"))
    (await-work)
    (expect-absent (text "The disk is full."))
    (reload)
    (await-work)
    (expect-checked (checkbox "Keep first") true)
    (expect-visible (text "2 of 5 left"))))
