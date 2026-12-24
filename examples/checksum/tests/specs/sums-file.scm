; Mix GNU and BSD entries and retain two downloads with the same basename.
(test "sums-file"
  (steps
    (drop "tests/fixtures/Archive.txt" "tests/fixtures/revised/Guide.txt" "tests/fixtures/Notes.txt" "tests/fixtures/Map.txt" "tests/fixtures/SHA256SUMS")
    (await-work)
    (expect-visible (text "3 of 4 match"))
    (expect-visible (text "Does not match"))
    (expect-visible (text "Matches" 3))
    (expect-visible (text "Comparing file names with SHA256SUMS."))
    (window-size 765 650)
    (screenshot "readme")
    (drop "tests/fixtures/Guide.txt")
    (await-work)
    (expect-work (list-reload = 0) (row-materialize = 1) (constraint-pass <= 20) (size-request <= 130))
    (expect-visible (text "4 of 5 match"))
    (expect-visible (text "Guide.txt" 2))
    (expect-visible (text "Does not match"))))
