; The directory closes with an edit that failed, while a card is open that nobody changed. Quit
; Anyway is the answer for the directory, so nothing asks again.
(test "close-asks-once"
  (setup (worker-pool 1) (database "book" "tests/fixtures/two.db") (database-pages "book" 8))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (click (toolbar-item "New Contact"))
    (fill (within (sheet "New Contact") (text-field "Name")) "Ren Example")
    (fill (within (sheet "New Contact") (text-area)) "The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book.")
    (click (within (sheet "New Contact") (button "Save")))
    (await-work)
    (close-window (window "Contacts"))
    (expect-visible (alert "The disk is full. 1 change waits to be saved."))
    (click (within (alert "The disk is full. 1 change waits to be saved.") (button "Quit Anyway")))
    (expect-exit)))
