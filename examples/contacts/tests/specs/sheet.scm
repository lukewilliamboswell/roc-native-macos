; A new contact is a sheet. Escape leaves nothing behind.
(test "sheet"
  (setup (database "book" "tests/fixtures/two.db"))
  (steps
    (await-work)
    (press "cmd+n" :heard true)
    (expect-focused (within (sheet "New Contact") (text-field "Name")))
    (fill (text-field "Name") "Ren Example")
    (press "Escape")
    (expect-absent (sheet "New Contact"))
    (menu "File" "New Contact")
    (expect-text (within (sheet "New Contact") (text-field "Name")) "")
    (fill (text-field "Name") "Ren Example")
    (press "Enter")
    (await-work)
    (expect-absent (sheet "New Contact"))
    (expect-visible (within (status-bar) (text "3 of 3")))
    (expect-selected (within (list "Contacts") (list-row "Ren Example")) true)))
