; A file that comes after the list is looked up in it by itself. The page
; holds the list's file, and lets it go with the list. Two digests for one name
; leave the other files their verdicts.
(test "later-files"
  (steps
    (drop "tests/fixtures/SHA256SUMS")
    (await-work)
    (expect-visible (text "Comparing file names with SHA256SUMS."))
    (expect-handles :file 1)
    (drop "tests/fixtures/Archive.txt")
    (await-work)
    (expect-visible (text "Matches"))
    (expect-visible (text "1 of 1 match"))
    (drop "tests/fixtures/Extra.txt" "tests/fixtures/Map.txt")
    (await-work)
    (expect-visible (text "Not in the list"))
    (expect-visible (text "2 of 3 match"))
    (expect-handles :file 1)
    (fill (text-field "Expected SHA-256") "db63d1790f91ee7b4a53c5ddbe554d5338f089c478f8a0a4432c0d2e03d9e55c")
    (expect-visible (text "0 of 3 match"))
    (expect-handles :file 0)
    (click (button "Clear"))
    (drop "tests/fixtures/conflict.sha256" "tests/fixtures/Archive.txt")
    (await-work)
    (expect-visible (text "1 of 1 match"))
    (drop "tests/fixtures/Guide.txt" "tests/fixtures/Map.txt")
    (await-work)
    (expect-visible (text "Listed with different digests"))
    (expect-visible (text "2 of 3 match"))))
