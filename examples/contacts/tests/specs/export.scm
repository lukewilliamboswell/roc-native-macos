; Each worker prepares a file, and the user saves it.
(test "export"
  (setup (worker-pool 1))
  (steps
    (fill (search-field "Search contacts") "Alma Ruiz")
    (expect-visible (text "1 of 200"))
    (click (button "Export vCard…"))
    (await-work)
    (save-file-at "contacts.vcf")
    (await-work)
    (expect-visible (text "Exported contacts.vcf."))
    (click (button "Export CSV…"))
    (await-work)
    (expect-workers :answered 2 :lost 0)
    (save-file-at "contacts.csv")
    (await-work)
    (expect-visible (text "Exported contacts.csv."))))
