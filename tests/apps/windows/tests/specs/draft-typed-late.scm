; The person types on while the note is saved. That is not what they were asked about, so the
; quit asks again. Don't Save is the answer in its own turn.
(test "type while the note is saved"
  (setup (local-storage "window-start" "draft") (hold-answers))
  (steps
    (fill (text-field "Note") "Tea")
    (quit)
    (click (within (alert "Save the note?") (button "Save")))
    (fill (text-field "Note") "Tea and milk")
    (await-work)
    (expect-visible (alert "Save the note?"))
    (expect-text (text-field "Note") "Tea and milk")
    (click (within (alert "Save the note?") (button "Don’t Save")))
    (expect-exit)))
