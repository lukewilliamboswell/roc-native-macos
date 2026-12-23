; A person saves a card of an import into a new book, and then imports the file
; again. The import has the same ids, and it must not undo what the person saved.
(test "import-edited"
  (setup (worker-pool 1) (database "book" "tests/fixtures/edited-import.db"))
  (steps
    (await-work)
    (select (list-row "Kit Moss"))
    (await-work)
    (click (button "Edit"))
    (fill (text-field "Name") "Kit Changed")
    (click (button "Save"))
    (await-work)
    (expect-visible (list-row "Kit Changed"))
    (drop "tests/fixtures/kit.vcf")
    (await-work)
    (expect-visible (text "Imported 1 contact."))
    (expect-visible (text "3 of 3"))
    (expect-visible (list-row "Kit Changed"))))
