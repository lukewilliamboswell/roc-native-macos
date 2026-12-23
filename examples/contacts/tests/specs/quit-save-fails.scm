; What a card saves during a quit can fail. The quit stops, and the directory says
; what waits.
(test "quit-save-fails"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db") (database-pages "book" 8))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (fill (within (window "Ada Bell") (text-area)) "The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book.")
    (close-window (window "Contacts"))
    (expect-absent (window "Contacts"))
    (quit)
    (click (within (alert "Save the changes to “Ada Bell”?") (button "Save")))
    (await-work)
    (expect-visible (window "Contacts"))
    (expect-visible (text "The disk is full. 1 change waits to be saved."))
    (quit)
    (click (within (alert "The disk is full. 1 change waits to be saved.") (button "Quit Anyway")))
    (expect-exit)))
