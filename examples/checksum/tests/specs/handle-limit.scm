; The report file must not take one of the next selection's 64 slots.
(test "handle-limit"
  (setup (worker-pool 1))
  (limits
    (handles 3 :whole-turn 25 :fix "plans/foundation/16-open-and-close-a-panel.md"))
  (steps
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (click (button "Save Report…"))
    (await-work)
    (expect-visible (text "Prepared Checksums.csv."))
    ; Present 65 copies at once. One is refused.
    (drop
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt"
      "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt" "tests/fixtures/Guide.txt")
    (await-work)
    (expect-visible (text "Could not open one file because at most 64 files can be held at once."))
    (expect-visible (text "65 of 65 match"))))
