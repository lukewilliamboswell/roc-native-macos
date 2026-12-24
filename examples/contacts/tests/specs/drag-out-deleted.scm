; An export waits for the edits before it. Ada is dragged out and deleted while it
; waits, so nobody is left: there is no file, and the app says so.
(test "drag-out-deleted"
  (setup
    (database "book" "tests/fixtures/four.db"))
  (steps
    (await-work)
    (activate (list-row "Ada Bell"))
    (await-work)
    (select (list-row "Ben Hart"))
    (await-work)
    (click (toolbar-item "Delete"))
    (await-work)
    (hold-answers)
    (click (within (alert "Delete “Ben Hart”?") (button "Delete")))
    (drag-out (list-row "Ada Bell"))
    (click (within (window "Ada Bell") (button "Delete")))
    (await-work)
    (expect-visible (text "The selected contacts are no longer in the address book, so nothing was exported."))
    (expect-no-saved-file "Contacts.vcf")
    (expect-visible (text "2 of 2"))))
