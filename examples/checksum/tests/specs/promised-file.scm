; An attachment dragged out of Mail comes after the drop, and is checked like any other file.
(test "promised-file"
  (steps
    (drop (promise "tests/fixtures/Archive.txt") "tests/fixtures/SHA256SUMS")
    (expect-absent (text "Comparing file names with SHA256SUMS."))
    (deliver-promise "tests/fixtures/Archive.txt")
    (await-work)
    (expect-visible (text "1 matches"))
    (expect-visible (text "Comparing file names with SHA256SUMS."))
    ; Mail can't get the next one.
    (drop (promise "tests/fixtures/Archive.txt"))
    (fail-promise "tests/fixtures/Archive.txt")
    (await-work)
    (expect-visible (text "One item did not arrive or could not be opened. Add at most 4,096 files at once. Drop a folder here, or use Choose Folder."))))
