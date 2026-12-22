; A batch of 300 downloads after a saved report. Every one is accepted.
(test "many-files"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (click (button "Save Report…"))
    (await-work)
    (expect-visible (text "Prepared Checksums.csv."))
    (drop "tests/fixtures/Guide.txt" :times 300)
    (await-work)
    (expect-visible (text "301 of 301 match"))))
