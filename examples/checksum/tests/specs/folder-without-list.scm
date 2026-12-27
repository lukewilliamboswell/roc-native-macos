; A folder without a list says what to do, and one without files says so too.
(test "folder-without-list"
  (steps
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/revised")
    (await-work)
    (expect-visible (text "revised has no checksum list at its top. Drop the list, or paste a digest."))
    (expect-visible (text "1 waits for a digest"))
    (click (button "Choose Folder…"))
    (folder "tests/fixtures/nothing")
    (await-work)
    (expect-visible (text "No files to show. Choose files or a folder to see their SHA-256 digests."))
    (expect-visible (text "The checksum list is empty, so choose a list containing SHA-256 digests."))
    (expect-visible (text "No files"))))
