; No job can save an edit while the book is damaged. The window says so, and keeps
; the new contact for another book.
(test "damaged-save"
  (setup (worker-pool 1) (database "book" "tests/fixtures/damaged.db"))
  (steps
    (await-work)
    (click (toolbar-item "New Contact"))
    (fill (text-field "Name") "Ren Example")
    (click (button "Save"))
    (expect-absent (sheet "New Contact"))
    (expect-visible (text "The address book is damaged. 1 change waits to be saved, and would go into a new one. The damaged file stays where it is."))
    (click (button "Start a New Address Book"))
    (await-work)
    (expect-visible (text "1 of 1"))
    (expect-visible (list-row "Ren Example"))))
