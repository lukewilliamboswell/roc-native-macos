; A contact that cannot be read is left out of the pages, and the window says so while
; the person can still cancel.
(test "print-unreadable"
  (setup (worker-pool 1) (database "book" "tests/fixtures/unreadable.db"))
  (steps
    (await-work)
    (menu "File" "Print…")
    (await-work)
    (expect-visible (text "The pages lack 1 contact that could not be read."))
    (print-to-pdf)
    (await-work)
    (expect-printed "Contacts")))
