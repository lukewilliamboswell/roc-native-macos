; A store that fails leaves the old file whole, and the next one works.
(test "disk-full"
  (setup (stored-file "note.txt" "tests/fixtures/one.txt"))
  (steps
    (files "tests/fixtures/two.txt")
    (fail-store "note.txt" disk-full)
    (click (button "Store"))
    (await-work)
    (expect-visible (text "DiskFull"))
    (expect-stored-file "note.txt" "tests/fixtures/one.txt")
    (click (button "Store in job"))
    (await-work)
    (expect-visible (text "Job: DiskFull"))
    (fail-store "note.txt" none)
    (click (button "Store"))
    (await-work)
    (expect-visible (text "Stored"))
    (expect-stored-file "note.txt" "tests/fixtures/two.txt")))
