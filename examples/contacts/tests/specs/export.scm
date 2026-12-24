; Each worker prepares a file, and the user saves it.
(test "export"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (fill (toolbar-search) "Alma Ruiz")
    (await-work)
    (expect-visible (text "1 of 200"))
    (menu "File" "Export vCard…")
    (await-work)
    (save-file-at "contacts.vcf")
    (await-work)
    (expect-visible (text "Exported contacts.vcf."))
    (menu "File" "Export CSV…")
    (await-work)
    (expect-workers :answered 5 :lost 0)
    (save-file-at "contacts.csv")
    (await-work)
    (expect-visible (text "Exported contacts.csv."))))
