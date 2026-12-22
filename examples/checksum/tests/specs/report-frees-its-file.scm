; A saved report gives up its handle, and so do the files already checked.
; The page can then take as many files as it holds at once.
(test "report-frees-its-file"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (click (button "Save Report…"))
    (await-work)
    (expect-visible (text "Prepared Checksums.csv."))
    (drop "tests/fixtures/Guide.txt" :times 4096)
    (await-work)
    (expect-visible (text "4097 of 4097 match"))
    (expect-absent (text "Could not open one file because at most 4,096 files can be held at once."))))
