; The report includes a quoted formula-like name and the header once.
(test "report"
  (setup (worker-pool 1))
  (steps
    (drop "tests/fixtures/=report, one.txt" "tests/fixtures/Guide.txt")
    (await-work)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (expect-visible (text "2 of 2 match"))
    (mark-metrics)
    (click (button "Save Report…"))
    (await-work)
    (expect-visible (text "Prepared Checksums.csv."))
    (expect-workers :answered 1 :lost 0)
    (expect-metric-delta service_commands 1)))
