; The search only limits what is shown. Export takes a snapshot of the book.
(test "export"
  (setup (worker-pool 1))
  (steps
    (fill (search-field "Search contacts") "Lovelace")
    (click (button "Export CSV…"))
    (await-work)
    (expect-workers :answered 1 :lost 0)
    (expect-visible (text "Prepared contacts.csv."))))
