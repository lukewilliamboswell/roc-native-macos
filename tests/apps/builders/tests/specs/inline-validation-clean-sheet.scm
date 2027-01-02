(test "unchanged Return and Tab report their events without making a sheet dirty"
  (setup (local-storage "gallery-page" "inline-validation-sheet"))
  (steps
    (focus (editable-text "Ada"))
    (press "Enter")
    (expect-visible (text "Return 1 · Departure 0 · Cancel 0"))
    (focus (editable-text "Ada"))
    (press "Tab")
    (expect-focused (text-field "After"))
    (expect-visible (text "Return 1 · Departure 1 · Cancel 0"))
    (quit)
    (expect-exit)))
