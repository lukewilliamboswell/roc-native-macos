; A dropped or pasted folder is checked as one that was chosen. A list beside it counts for
; more than its own, and files beside it get rows too.
(test "folder-dropped"
  (steps
    (drop "tests/fixtures/Archive.txt")
    (await-work)
    (drop "tests/fixtures/release")
    (await-work)
    (expect-visible (text "Comparing file names with SHA256SUMS."))
    (expect-visible (text "2 match, 1 not in the list, 3 missing"))
    (drop "tests/fixtures/release" "tests/fixtures/lists/one.sha256" "tests/fixtures/Archive.txt")
    (await-work)
    (expect-visible (text "Comparing file names with one.sha256."))
    (expect-visible (text "1 matches, 3 not in the list"))
    ; What was there stays, and the file gets a row.
    (drop "tests/fixtures/release" "tests/fixtures/lists" "tests/fixtures/Notes.txt")
    (await-work)
    (expect-visible (text "Check one folder at a time."))
    (expect-visible (text "1 matches, 4 not in the list"))
    (expect-handles :file 1 :folder 1)
    ; Nobody knows which of two lists counts, and the one in the folder doesn't either.
    (drop "tests/fixtures/release" "tests/fixtures/lists/one.sha256" "tests/fixtures/lists/two.sha256")
    (await-work)
    (expect-visible (text "Choose one checksum list at a time."))
    (expect-absent (text "Missing"))
    (expect-visible (text "docs/Map.txt"))
    (click (button "Clear"))
    (await-work)
    (expect-handles :file 0 :folder 0)
    (copy-files "tests/fixtures/release")
    (press "cmd+v")
    (await-work)
    (expect-visible (text "2 match, 1 not in the list, 3 missing"))))
