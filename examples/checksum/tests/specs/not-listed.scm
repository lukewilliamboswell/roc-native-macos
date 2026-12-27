; An unlisted file has no digest to compare.
(test "not-listed"
  (steps
    (drop "tests/fixtures/SHA256SUMS")
    (await-work)
    (drop "tests/fixtures/Extra.txt")
    (await-work)
    (expect-visible (text "Not in the list"))
    (expect-visible (text "1 not in the list"))))
