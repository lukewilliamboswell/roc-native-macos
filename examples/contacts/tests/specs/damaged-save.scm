; No job can save an edit while the book is damaged. The card is the last window,
; so the directory opens again with it and says so.
(test "damaged-save"
  (setup (worker-pool 1) (database "book" "tests/fixtures/damaged.db"))
  (steps
    (await-work)
    (click (button "New Contact"))
    (close-window (window "Contacts"))
    (expect-absent (window "Contacts"))
    (fill (text-field "Name") "Ren Example")
    (click (button "Save"))
    (expect-visible (window "Contacts"))
    (expect-visible (text "The address book is damaged. 1 change waits to be saved, and would go into a new one. The damaged file stays where it is."))
    (click (button "Start a New Address Book"))
    (await-work)
    (expect-visible (text "1 of 1"))
    (expect-visible (list-row "Ren Example"))))
