; The page lets the quit go on only when its save has ended, and nobody asks twice.
(test "quit when the note is saved"
  (setup (local-storage "window-start" "draft") (hold-answers))
  (steps
    (fill (text-field "Note") "Tea")
    (quit)
    (click (within (alert "Save the note?") (button "Save")))
    (expect-text (text-field "Note") "Tea")
    (await-work)
    (expect-exit)))
