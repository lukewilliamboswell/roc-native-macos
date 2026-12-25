; An import writes on a connection of its own. Until it ends a search answers
; from the book as it was, and an edit waits, says so and is not lost.
(test "search and edit during an import"
  (setup (worker-pool 2))
  (steps
    (await-work)
    (hold-answers)
    (drop "tests/fixtures/directory.vcf")
    (fill (toolbar-search) "Alma Ruiz")
    (click (toolbar-item "New Contact"))
    (fill (text-field "Name") "Alma Ruiz Bell")
    (click (button "Save"))
    (expect-visible (text "1 change waits for the import to end."))
    (await-work)
    (expect-visible (text "Imported 10,000 contacts."))
    (expect-visible (text "2 of 10,201"))
    (expect-selected (list-row "Alma Ruiz Bell") true)
    (expect-absent (text "1 change waits for the import to end."))
    (reload)
    (await-work)
    (expect-visible (text "10,201 of 10,201"))))
