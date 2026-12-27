; A worker job stores, opens and removes the same files as the page.
(test "job"
  (steps
    (click (button "Open in job"))
    (await-work)
    (expect-visible (text "Job: Missing"))
    (files "tests/fixtures/one.txt")
    (click (button "Store in job"))
    (await-work)
    (expect-visible (text "Job stored"))
    (expect-stored-file "note.txt" "tests/fixtures/one.txt")
    (click (button "Open in job"))
    (await-work)
    (expect-visible (text "Job opened note.txt (text/plain): the first version\n"))
    (click (button "Remove in job"))
    (await-work)
    (expect-visible (text "Job removed"))
    (expect-no-stored-file "note.txt")))
