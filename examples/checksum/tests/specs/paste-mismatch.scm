; Mark the first differing digit in both displayed values.
(test "paste-mismatch"
  (steps
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5d0be554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (await-work)
    (expect-visible (text "Does not match"))
    (expect-visible (text "Received  db63d1790f91ee7b4a53c5d[d]be554d5338f089c478f8a0a4432c0d2e03d9e55c\nExpected  db63d1790f91ee7b4a53c5d[0]be554d5338f089c478f8a0a4432c0d2e03d9e55c"))
    (expect-visible (text "1 does not match"))))
