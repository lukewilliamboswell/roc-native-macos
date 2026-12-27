; The book opens, and one of its pages is damaged. The window says so, and a new
; book leaves that file alone.
(test "broken-page"
  (setup (worker-pool 1) (database "book" "tests/fixtures/broken-page.db"))
  (steps
    (await-work)
    (expect-visible (text "The address book is damaged. A new one leaves the damaged file where it is."))
    (click (button "Start a New Address Book"))
    (await-work)
    (expect-visible (text "0 of 0"))
    (expect-absent (button "Start a New Address Book"))))
