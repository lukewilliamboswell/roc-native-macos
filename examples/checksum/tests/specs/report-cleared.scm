; Clear stops a report, so nobody is asked where to save one of another round.
(test "report-cleared"
  (setup (worker-pool 1) (hold-answers))
  (expect-jobs :cancelled 1)
  (steps
    (drop "tests/fixtures/SHA256SUMS" "tests/fixtures/Guide.txt")
    (await-work)
    (hold-answers)
    (click (button "Save Report…"))
    (expect-visible (text "Preparing Checksums.csv…"))
    (click (button "Clear"))
    (await-work)
    (expect-absent (text "Preparing Checksums.csv…"))
    (expect-pending-effects 0)
    (expect-handles :file 0)))
