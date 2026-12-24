; A job writes 10,000 people to the book. The page gets the rows in sight.
(test "import"
  (setup (worker-pool 1))
  (steps
    (await-work)
    (mark-metrics)
    (drop "tests/fixtures/directory.vcf")
    (await-work)
    ; The bar comes, has one report and goes.
    (expect-allocated-bytes-at-most :dev 1700000)
    (expect-workers :answered 4 :lost 0)
    (expect-work (roc-turn <= 12) (view-create <= 140) (row-materialize <= 45))
    (expect-visible (text "Imported 10000 contacts."))
    (expect-visible (text "10200 of 10200"))
    (fill (search-field "Search contacts") "Directory Contact 10000")
    (await-work)
    (expect-visible (text "1 of 10200"))
    (select (list-row "Directory Contact 10000"))
    (await-work)
    (expect-visible (text "directory.10000@example.com" 2))))
