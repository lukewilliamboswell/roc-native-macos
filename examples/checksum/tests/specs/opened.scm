; Files that a person opens with the app join those that it has, also when they start it.
; A folder is refused with a word.
(test "opened"
  (setup (open-files "tests/fixtures/SHA256SUMS" "tests/fixtures/Archive.txt"))
  (steps
    (await-work)
    (expect-visible (text "1 matches"))
    (drop "tests/fixtures/Map.txt")
    (await-work)
    (open-files "tests/fixtures/Extra.txt" "tests/fixtures")
    (await-work)
    (expect-visible (text "2 match, 1 not in the list"))
    (expect-visible (text "One item did not arrive or could not be opened. Add at most 4,096 files at once. Drop a folder here, or use Choose Folder."))))
