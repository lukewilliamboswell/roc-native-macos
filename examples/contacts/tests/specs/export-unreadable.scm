; A contact that cannot be read is left out of the file, and the window says so.
(test "export-unreadable"
  (setup (worker-pool 1) (database "book" "tests/fixtures/unreadable.db"))
  (steps
    (await-work)
    (click (button "Export vCard…"))
    (await-work)
    (save-file-at "contacts.vcf")
    (await-work)
    (expect-visible (text "Exported contacts.vcf without 1 contact that could not be read."))))
