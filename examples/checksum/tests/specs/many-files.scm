; A batch of 20 downloads after a saved report. Every one is accepted.
(test "many-files"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (await-work)
    (click (button "Save Report…"))
    (await-work)
    (save-file-at "Checksums.csv")
    (await-work)
    (expect-visible (text "Saved Checksums.csv."))
    (drop "tests/fixtures/Guide.txt" :times 20)
    (await-work)
    (expect-visible (text "21 match"))))
