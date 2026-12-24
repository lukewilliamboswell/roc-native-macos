(test "deleting a task closes its popover"
  (steps
    (await-work)
    (fill (text-field) "Old task")
    (submit (text-field))
    (click (button "Details for Old task"))
    (fill (within (popover "Details") (text-area)) "Unsaved")
    (click (button "Remove Old task"))
    (expect-absent (popover "Details"))
    (expect-absent (text-area))
    (expect-visible (text "Nothing to do"))
    (await-work)))
