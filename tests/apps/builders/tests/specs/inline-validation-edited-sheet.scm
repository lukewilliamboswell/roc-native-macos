(test "a changed inline draft keeps its sheet open on quit"
  (setup (local-storage "gallery-page" "inline-validation-sheet"))
  (steps
    (focus (editable-text "Ada"))
    (fill (editable-text "Ada") "/draft")
    (press "Tab")
    (expect-visible (text "Return 0 · Departure 1 · Cancel 0"))
    (quit)
    (expect-visible (within (sheet "Rename") (editable-text "/draft")))
    (dismiss (sheet "Rename"))
    (quit)
    (expect-exit)))
