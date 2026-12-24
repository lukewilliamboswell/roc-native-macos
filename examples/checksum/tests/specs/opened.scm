; Files that a person opens with the app join those that it has, also when they start it.
; A folder is refused with a word.
(test "opened"
  (setup (open-files "tests/fixtures/SHA256SUMS" "tests/fixtures/Archive.txt"))
  (steps
    (await-work)
    (expect-visible (text "1 of 1 match"))
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (open-files "tests/fixtures/Extra.txt" "tests/fixtures")
    (await-work)
    (expect-visible (text "2 of 3 match"))
    (expect-visible (text "Could not open one item. Add files, not folders, and at most 4,096 files at once."))))
