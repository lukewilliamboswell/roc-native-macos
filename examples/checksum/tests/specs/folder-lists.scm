; With several lists the person says which. A list that was given before counts for more
; than those of the folder.
(test "folder-lists"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/lists")
    (await-work)
    (expect-visible (text "This folder has 2 checksum lists. Drop the one to compare with."))
    (expect-visible (text "1 waits for a digest"))
    (drop "tests/fixtures/lists/one.sha256")
    (await-work)
    (expect-visible (text "1 matches"))
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/release")
    (await-work)
    (expect-visible (text "Comparing file names with one.sha256."))
    (expect-visible (text "1 matches, 2 not in the list"))))
