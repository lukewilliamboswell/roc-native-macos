; Somebody types in a card after they chose Quit Anyway for a failed edit, and saves the
; card. The disk is still full, so there is one more change than they gave up, and they are asked again.
(test "quit-saved-late"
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
    (quit)
    (expect-visible (alert "The disk is full. 1 change waits to be saved."))
    (fill (within (window "Ada Bell") (text-area)) "The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book. The note is longer than a page of the book.")
    (click (within (alert "The disk is full. 1 change waits to be saved.") (button "Quit Anyway")))
    (click (within (alert "Save the changes to “Ada Bell”?") (button "Save")))
    (await-work)
    (expect-visible (window "Contacts"))
    (quit)
    (expect-visible (alert "The disk is full. 2 changes wait to be saved."))
    (click (within (alert "The disk is full. 2 changes wait to be saved.") (button "Quit Anyway")))
    (expect-exit)))
