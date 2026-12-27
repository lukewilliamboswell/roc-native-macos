; A saved report gives up its handle, and so do the files already checked.
(test "report-frees-its-file"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (expect-handles :file 0)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (await-work)
    (click (button "Save Report…"))
    (await-work)
    (save-file-at "Checksums.csv")
    (await-work)
    (expect-visible (text "Saved Checksums.csv."))
    (expect-handles :file 0)
    (drop "tests/fixtures/Guide.txt" :times 32)
    (await-work)
    (expect-visible (text "33 match"))
    (expect-handles :file 0)))
