; Another folder begins again, and is compared with its own list. A list has no digest of
; itself, so it isn't missing when it names itself.
(test "two-folders"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (await-work)
    (expect-visible (text "2 match, 1 not in the list, 3 missing"))
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/newer")
    (await-work)
    (expect-visible (text "Comparing file names with SHA256SUMS."))
    (expect-visible (text "1 matches, 1 missing"))
    (expect-absent (text "docs/Gone.txt"))
    (expect-handles :folder 1)))
